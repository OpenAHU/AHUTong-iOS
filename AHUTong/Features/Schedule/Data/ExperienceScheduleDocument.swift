import Foundation

struct ExperienceScheduleDocumentV1: Codable, Equatable, Sendable {
    let version: Int
    let semester: Semester
    let currentWeek: Int
    let courses: [Course]
}
