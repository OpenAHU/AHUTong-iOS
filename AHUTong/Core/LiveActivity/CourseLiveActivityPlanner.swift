import Foundation

struct CourseLiveActivityPlan: Equatable, Sendable {
    let courseID: String
    let courseName: String
    let location: String
    let startDate: Date
    let endDate: Date
}

struct CourseLiveActivityPlanner: Sendable {
    func nextCourse(
        courses: [Course],
        currentWeek: Int,
        now: Date,
        calendar: Calendar = ScheduleCalendar.campus
    ) -> CourseLiveActivityPlan? {
        guard currentWeek > 0 else { return nil }
        let weekday = (calendar.component(.weekday, from: now) + 5) % 7 + 1
        let today = courses.compactMap { course -> CourseLiveActivityPlan? in
            guard course.isStructurallyValid,
                  (1...20).contains(course.startPeriod),
                  course.duration <= 21 - course.startPeriod,
                  course.weekday == weekday,
                  course.occurs(inWeek: currentWeek),
                  let start = ScheduleCalendar.startTime(course: course, on: now, calendar: calendar),
                  let end = ScheduleCalendar.endTime(course: course, on: now, calendar: calendar),
                  end > now else { return nil }
            return CourseLiveActivityPlan(
                courseID: course.id,
                courseName: course.name,
                location: course.location,
                startDate: start,
                endDate: end
            )
        }
        guard !today.contains(where: { $0.startDate <= now }) else { return nil }
        return today.filter { CourseActivityTiming.isWithinPreclassWindow(startDate: $0.startDate, now: now) }.sorted {
            if $0.startDate != $1.startDate { return $0.startDate < $1.startDate }
            return $0.courseID < $1.courseID
        }
        .first
    }
}
