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
    case noValidCourses

    var errorDescription: String? { "暂未获取到有效课表，请稍后手动刷新" }
}

// Per account and semester. A cache read never extends the deadline.
struct ScheduleSync {
    static let interval: TimeInterval = 24 * 60 * 60
    private let lastAttempt: JSONStore<Date>

    init(cache: UserScopedStore, semester: Semester) {
        lastAttempt = JSONStore(store: cache, key: "schedule.sync.\(semester.rawValue)")
    }

    func nextAttempt() async -> Date? {
        try? await lastAttempt.load()?.addingTimeInterval(Self.interval)
    }

    func begin(at date: Date) async -> Bool {
        if SessionRefreshCoordinator.isPassive, let next = await nextAttempt(),
           next > date, next <= date.addingTimeInterval(Self.interval) { return false }
        try? await lastAttempt.save(date)
        return true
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

        guard await ScheduleSync(cache: cache, semester: semester).begin(at: date) else {
            guard let cachedCourses else { throw ScheduleRepositoryError.noValidCourses }
            return ScheduleSnapshot(courses: cachedCourses, source: .cache)
        }
        do {
            let fetchedCourses = try await remote.fetchCourses(for: semester)
            let validCourses = fetchedCourses.filter(\.isStructurallyValid)
            if validCourses.isEmpty {
                throw ScheduleRepositoryError.noValidCourses
            }
            try await store.save(validCourses)
            return ScheduleSnapshot(courses: validCourses, source: .remote)
        } catch {
            if let cachedCourses {
                return ScheduleSnapshot(courses: cachedCourses, source: .staleCache)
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
