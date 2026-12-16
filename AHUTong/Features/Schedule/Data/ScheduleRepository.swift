import Combine
import Foundation

protocol ScheduleRemoteDataSource: Sendable {
    func fetchCourses(for semester: Semester) async throws -> [Course]
}

enum ScheduleLoadPolicy: Equatable, Sendable {
    case cacheFirst
    case refresh
}

enum ScheduleSnapshotSource: String, Equatable, Sendable {
    case cache
    case remote
    case staleCache
}

struct ScheduleSnapshot: Equatable, Sendable {
    let courses: [Course]
    let source: ScheduleSnapshotSource

    func needsWeekRefresh(known: Bool) -> Bool {
        source == .remote || (source == .cache && !known)
    }
}

enum ScheduleRepositoryError: LocalizedError, Equatable, Sendable {
    case noValidCourses, waitingToRetry

    var errorDescription: String? { "暂未获取到有效课表，请稍后手动刷新" }
}

// Each store represents one app session or isolated test fixture.
struct ScheduleKey: Hashable, Sendable {
    let scope: UserScopedStore.Scope
    let semester: Semester

    init(_ cache: UserScopedStore, _ semester: Semester) {
        scope = cache.scope
        self.semester = semester
    }
}

// Only keep requests in memory while they are running. A view going away must
// not cancel another view's read. Manual refresh can supersede a passive read.
@MainActor
final class ScheduleRequests<Value: Sendable> {
    private struct Request {
        let id: UUID
        let task: Task<Value, Error>
        let manual: Bool
        var saving = false
    }
    private var pending: [ScheduleKey: Request] = [:]
    let updates = PassthroughSubject<(key: ScheduleKey, value: Value, date: Date), Never>()

    // A sign-out or reset must drain writes already in progress, but never
    // wait for an unresponsive network read before clearing the account.
    func invalidate(store: any DataStore) async {
        let requests = pending.filter { $0.key.scope.store == ObjectIdentifier(store) }
        for (key, request) in requests {
            pending[key] = nil
            request.task.cancel()
        }
        for request in requests.values where request.saving { _ = await request.task.result }
    }

    func fetch(
        _ key: ScheduleKey, at date: Date, manual: Bool,
        read: @escaping @Sendable () async throws -> Value,
        save: @escaping @Sendable (Value) async throws -> Void
    ) async throws -> Value {
        try Task.checkCancellation()
        if let active = pending[key] {
            guard manual && !active.manual && !active.saving else { return try await active.task.value }
            active.task.cancel()
        }
        let id = UUID()
        let task = Task<Value, Error> {
            defer { if pending[key]?.id == id { pending[key] = nil } }
            try Task.checkCancellation()
            let value = try await read()
            try Task.checkCancellation()
            // Join this commit instead of starting a second writer while save awaits I/O.
            pending[key]?.saving = true
            try await save(value)
            try Task.checkCancellation()
            updates.send((key, value, date))
            return value
        }
        pending[key] = Request(id: id, task: task, manual: manual)
        return try await task.value
    }
}

// A daily deadline applies only when we have something usable to show.
// The first missing-data retry waits 15s, subsequent retries wait 60s.
struct ScheduleSync {
    static let interval: TimeInterval = 24 * 60 * 60
    @MainActor static let courses = ScheduleRequests<[Course]>()
    @MainActor static let weeks = ScheduleRequests<ScheduleWeekSnapshot>()
    private let lastAttempt: JSONStore<Date>
    private let retry: JSONStore<Date>

    init(cache: UserScopedStore, semester: Semester, week: Bool = false) {
        let prefix = week ? "schedule.week-sync" : "schedule.sync"
        lastAttempt = JSONStore(store: cache, key: "\(prefix).\(semester.rawValue)")
        retry = JSONStore(store: cache, key: "\(prefix).retry.\(semester.rawValue)")
    }

    func nextAttempt(hasCache: Bool = true) async -> Date? {
        if !hasCache { return try? await retry.load() }
        return try? await lastAttempt.load()?.addingTimeInterval(Self.interval)
    }

    func check(at date: Date, hasCache: Bool) async throws {
        guard SessionRefreshCoordinator.isPassive,
              let next = await nextAttempt(hasCache: hasCache),
              next > date, next <= date.addingTimeInterval(hasCache ? Self.interval : 60) else { return }
        throw ScheduleRepositoryError.waitingToRetry
    }

    func record(at date: Date, hasCache: Bool) async {
        if hasCache {
            try? await lastAttempt.save(date)
            try? await retry.remove()
        } else {
            let first = (try? await retry.load()) == nil
            try? await retry.save(date.addingTimeInterval(first ? 15 : 60))
        }
    }
}

struct ScheduleRepository: Sendable {
    private let remote: any ScheduleRemoteDataSource
    private let cache: UserScopedStore

    init(remote: any ScheduleRemoteDataSource, cache: UserScopedStore) {
        self.remote = remote
        self.cache = cache
    }

    func cachedCourses(for semester: Semester) async -> [Course]? {
        if let courses = await loadCacheRecoveringCorruption(from: courseStore(for: semester)),
           !courses.isEmpty, courses.allSatisfy(\.isStructurallyValid) { return courses }
        guard let backup = try? await ScheduleShortcutStore(cache: cache).load(),
              backup.semester == semester, !backup.courses.isEmpty,
              backup.courses.allSatisfy(\.isStructurallyValid) else { return nil }
        return backup.courses
    }

    private func courseStore(for semester: Semester) -> JSONStore<[Course]> {
        JSONStore(store: cache, key: "schedule.\(semester.rawValue)")
    }

    func load(
        semester: Semester,
        policy: ScheduleLoadPolicy = .cacheFirst,
        at date: Date = Date()
    ) async throws -> ScheduleSnapshot {
        let store = courseStore(for: semester)
        let cachedCourses = await cachedCourses(for: semester)

        if policy == .cacheFirst, let cachedCourses {
            return ScheduleSnapshot(courses: cachedCourses, source: .cache)
        }

        let sync = ScheduleSync(cache: cache, semester: semester)
        let key = ScheduleKey(cache, semester)
        let manual = policy == .refresh && !SessionRefreshCoordinator.isPassive
        do {
            let courses = try await ScheduleSync.courses.fetch(key, at: date, manual: manual) {
                try await sync.check(at: date, hasCache: cachedCourses != nil)
                do {
                    let fetched = try await remote.fetchCourses(for: semester)
                    try Task.checkCancellation()
                    let valid = fetched.filter(\.isStructurallyValid)
                    guard !valid.isEmpty else { throw ScheduleRepositoryError.noValidCourses }
                    return valid
                } catch {
                    try Task.checkCancellation()
                    if !(error is CancellationError) {
                        await sync.record(at: date, hasCache: cachedCourses != nil)
                    }
                    throw error
                }
            } save: { courses in
                try await store.save(courses)
                await sync.record(at: date, hasCache: true)
            }
            return ScheduleSnapshot(courses: courses, source: .remote)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if let cachedCourses {
                return ScheduleSnapshot(courses: cachedCourses, source: error as? ScheduleRepositoryError == .waitingToRetry ? .cache : .staleCache)
            }
            throw error
        }
    }

    private func loadCacheRecoveringCorruption(
        from store: JSONStore<[Course]>
    ) async -> [Course]? {
        do {
            return try await store.load()
        } catch is DecodingError {
            try? await store.remove()
            return nil
        } catch {
            // An unavailable local store is not evidence of a corrupt schedule.
            return nil
        }
    }
}
