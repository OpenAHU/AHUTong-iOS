import Foundation

struct ScheduleWeekSnapshot: Codable, Equatable, Sendable {
    let week: Int
    let referenceDate: Date
    var isFallback = false

    func resolved(at date: Date) -> Self {
        let resolvedWeek = week + ScheduleCalendar.weekOffset(from: referenceDate, to: date)
        return Self(
            week: ScheduleWeekNavigation.clamped(resolvedWeek),
            referenceDate: date,
            isFallback: isFallback || !ScheduleWeekNavigation.validWeeks.contains(resolvedWeek)
        )
    }
}

struct ScheduleWeekRepository: Sendable {
    private let api: any CampusCoreAPI
    private let store: JSONStore<ScheduleWeekSnapshot>
    private let cache: UserScopedStore
    private let semester: Semester
    private let now: @Sendable () -> Date

    init(
        api: any CampusCoreAPI, cache: UserScopedStore, semester: Semester,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.api = api
        self.cache = cache
        self.semester = semester
        self.now = now
        store = JSONStore(store: cache, key: "schedule.week.\(semester.rawValue)")
    }

    func cached() async -> ScheduleWeekSnapshot {
        if let snapshot = try? await store.load(), (1...20).contains(snapshot.week) {
            return snapshot.resolved(at: now())
        }
        if let backup = try? await ScheduleShortcutStore(cache: cache).load(),
           backup.semester == semester, !backup.courses.isEmpty {
            return ScheduleWeekSnapshot(week: 1, referenceDate: backup.semesterStart).resolved(at: now())
        }
        return ScheduleWeekSnapshot(week: 1, referenceDate: now(), isFallback: true)
    }

    // A completed term still has a valid first Monday even when its current week has expired.
    func storedSemesterStart() async -> Date? {
        if let saved = try? await store.load(), !saved.isFallback, (1...20).contains(saved.week) {
            return ScheduleCalendar.date(week: 1, weekday: 1, currentWeek: saved.week, referenceDate: saved.referenceDate)
        }
        guard let snapshot = try? await ScheduleShortcutStore(cache: cache).load(),
              snapshot.semester == semester else { return nil }
        return snapshot.semesterStart
    }

    func lastValidationDate() async -> Date? {
        try? await store.load()?.referenceDate
    }

    func refresh(courseSource: ScheduleSnapshotSource = .remote) async throws -> ScheduleWeekSnapshot {
        let date = now()
        let sync = ScheduleSync(cache: cache, semester: semester, week: true)
        let key = ScheduleKey(cache, semester)
        return try await ScheduleSync.weeks.fetch(key, at: date, manual: !SessionRefreshCoordinator.isPassive) {
            if courseSource == .cache { try await sync.check(at: date, hasCache: false) }
            do {
                let week = try await api.currentWeek()
                try Task.checkCancellation()
                guard (1...20).contains(week) else { throw CampusCoreError.invalidResponse }
                return ScheduleWeekSnapshot(week: week, referenceDate: date)
            } catch {
                try Task.checkCancellation()
                if !(error is CancellationError) { await sync.record(at: date, hasCache: false) }
                throw error
            }
        } save: { snapshot in
            try await store.save(snapshot)
            await sync.record(at: date, hasCache: true)
        }
    }
}
