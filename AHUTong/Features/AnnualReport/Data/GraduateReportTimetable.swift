import Foundation

extension AnnualReportRepository {
    func personalTimetable(year: Int, today: Date, force: Bool) async throws -> [Builder.TimetableSemester] {
        let current = Semester.current(date: today)
        let repository = ScheduleRepository(remote: RustScheduleRemoteDataSource(api: api), cache: scheduleCache)
        var result = [Builder.TimetableSemester]()
        var failure: Error?
        // January can still belong to the preceding autumn. Only count terms with a verified anchor.
        for term in [current, current.previous, current.previous.previous] {
            try Task.checkCancellation()
            let weeks = ScheduleWeekRepository(api: api, cache: scheduleCache, semester: term)
            var first = await weeks.storedSemesterStart()
            var courses = await repository.cachedCourses(for: term) ?? []
            if term == current, force || first == nil || courses.isEmpty {
                do {
                    if force || courses.isEmpty {
                        courses = try await ReportReads.retry { try await api.schedule() }
                    }
                    if force || first == nil {
                        let week = try await ReportReads.retry { try await api.currentWeek() }
                        guard (1...20).contains(week) else { throw GraduatePortalError.noTerm }
                        first = ScheduleCalendar.date(week: 1, weekday: 1, currentWeek: week, referenceDate: today)
                    }
                } catch {
                    try Task.checkCancellation()
                    failure = error
                }
            }
            guard let first, first <= today else { continue }
            if let table = Self.personalTerm(term, first: first, courses: courses, year: year, postgraduate: user.isPostgraduate) {
                result.append(table)
            }
        }
        guard !result.isEmpty else { throw failure ?? GraduatePortalError.noTerm }
        return result
    }

    static func personalTerm(_ term: Semester, first: Date, courses: [Course], year: Int, postgraduate: Bool) -> Builder.TimetableSemester? {
        let calendar = ScheduleCalendar.campus
        let activities = courses.compactMap { course -> Builder.TimetableActivity? in
            guard !course.isShared, course.courseID.hasPrefix("gmis|") == postgraduate, (1...20).contains(course.startPeriod),
                  (1...20).contains(course.duration), (1...7).contains(course.weekday),
                  let start = ScheduleCalendar.startTime(course: course, on: first) else { return nil }
            guard !course.weekIndexes.isEmpty || (1...53).contains(course.endWeek) else { return nil }
            let weeks = course.activeWeeks.filter { week in
                guard (1...53).contains(week),
                      let day = ScheduleCalendar.date(week: week, weekday: course.weekday,
                                                      currentWeek: 1, referenceDate: first) else { return false }
                return calendar.component(.year, from: day) == year
            }
            guard !weeks.isEmpty else { return nil }
            let time = String(format: "%02d:%02d", calendar.component(.hour, from: start), calendar.component(.minute, from: start))
            return .init(courseName: course.name, weekday: course.weekday, startTime: time,
                         startUnit: course.startPeriod, endUnit: course.endPeriod, weekIndexes: weeks, building: course.location)
        }
        guard !activities.isEmpty else { return nil }
        return .init(id: term.rawValue, week1Monday: first, activities: activities)
    }
}
