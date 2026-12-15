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

    func lastValidationDate() async -> Date? {
        try? await store.load()?.referenceDate
    }

    func refresh(courseSource: ScheduleSnapshotSource = .remote) async throws -> ScheduleWeekSnapshot {
        // A remote course fetch already reserved this sync, including its week request.
        if courseSource == .cache, !(await ScheduleSync(cache: cache, semester: semester).begin(at: now())) {
            throw ScheduleRepositoryError.noValidCourses
        }
        let week = try await api.currentWeek()
        try Task.checkCancellation()
        guard (1...20).contains(week) else { throw CampusCoreError.invalidResponse }
        let snapshot = ScheduleWeekSnapshot(week: week, referenceDate: now())
        try await store.save(snapshot)
        return snapshot
    }
}
