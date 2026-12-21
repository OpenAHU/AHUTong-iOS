import Foundation

extension AnnualReportBuilder {
    enum CardKind: Sendable { case meal, otherExpense, income }
    enum AttendanceStatus: Sendable { case normal, late, absent, leave, other }

    struct CardRecord: Sendable {
        let time: Date
        let amountFen: Int64
        let kind: CardKind
        let balanceAfterFen: Int64?
        let terminal: String
        let canteen: String
        let location: String
        let name: String
    }

    struct TimetableSemester: Sendable {
        let id: String
        let week1Monday: Date
        let activities: [TimetableActivity]
    }

    struct TimetableActivity: Sendable {
        let courseName: String
        let weekday: Int
        let startTime: String
        let startUnit: Int
        let endUnit: Int
        let weekIndexes: [Int]
        let building: String
    }

    struct ExamRecord: Sendable {
        let courseName: String
        let start: Date?
        let end: Date?
        let location: String
        let seatNum: String?
    }

    struct StudentFacts: Sendable {
        let major: String?
        let department: String?
        let campus: String?
        let birthDate: Date?
        let admissionDate: Date?
        let highSchool: String?
    }

    struct AttendanceRecord: Sendable {
        let status: AttendanceStatus
        let courseName: String
        let punchTime: Date?
        let classStart: Date?
        let building: String
    }
}
