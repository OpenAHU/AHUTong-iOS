#if DEBUG || AHUTONG_ALPHA || AHUTONG_TESTFLIGHT
import Foundation

/// The preview owns no credentials and never calls the campus SDK.
struct GraduateSample: CampusCoreAPI, AttendanceRemote {
    static let user = User(name: "林知远", studentID: "MOCK-G2026", isPostgraduate: true)
    static let monday = ScheduleCalendar.campus.date(from: DateComponents(year: 2026, month: 9, day: 7))!
    static let morning = monday.addingTimeInterval(8 * 3600)
    let week: Int
    var clock = morning
    var online = false
    var clockMinutes: Int { Int(clock.timeIntervalSince(ScheduleCalendar.campus.startOfDay(for: clock))) / 60 }
    var date: Date {
        ScheduleCalendar.date(week: week, weekday: 1, currentWeek: 1, referenceDate: Self.monday)!
            .addingTimeInterval(Double(clockMinutes * 60))
    }
    static let courses: [Course] = {
        func course(_ id: String, _ name: String, _ day: Int, _ section: Int, _ start: Int,
                    _ room: String, _ weeks: [Int] = Array(1...16)) -> Course {
            Course(weekday: day, startWeek: 1, endWeek: 16, location: room, name: name,
                   teacher: "示例教师", duration: 2, startPeriod: section, courseID: "gmis|" + id,
                   weekIndexes: weeks, startMinute: start, endMinute: start + 100,
                   periodTimes: [start..<(start + 45), (start + 55)..<(start + 100)])
        }
        return [
            course("research", "研究方法与论文写作", 1, 1, 490, "笃行楼 A301"),
            course("seminar", "学术研讨", 1, 6, 840, "理工楼 B205", Array(stride(from: 2, through: 16, by: 2))),
            course("matrix", "矩阵分析", 2, 3, 605, "博学楼 302"),
            course("english", "研究生英语", 3, 1, 490, "文典阁 205"),
            course("model", "机器学习专题", 4, 6, 840, "理工楼 B205"),
            course("practice", "工程实践", 5, 3, 605, "实验中心 503", [1, 3, 5, 8, 9, 12, 15]),
            course("group", "课题组讨论", 5, 11, 1140, "理工楼 A402"),
            Course(weekday: 7, startWeek: 8, endWeek: 14, location: "文东401（多媒体）",
                   name: "26级MPA公共管理学", teacher: "示例教师", duration: 5, startPeriod: 1,
                   courseID: "gmis|weekend", weekIndexes: [8, 14])
        ]
    }()

    let records: [AttendanceRecord] = [
        .init(courseName: "研究方法与论文写作", courseCode: "G101", teacher: "示例教师", room: "A301", building: "笃行楼",
              section: "第1-2节", classDate: "2026-10-19", startTime: "08:10", endTime: "09:50",
              punchTime: "2026-10-19 08:06:35", status: 1, canAppeal: false),
        .init(courseName: "矩阵分析", courseCode: "G102", teacher: "示例教师", room: "302", building: "博学楼",
              section: "第3-4节", classDate: "2026-10-13", startTime: "10:05", endTime: "11:45",
              punchTime: "2026-10-13 10:06:00", status: 2, canAppeal: false)
    ]

    func page(status: Int, page: Int) -> AttendancePage {
        let filtered = records.filter { status == 0 || status == $0.status }
        return AttendancePage(totalCount: filtered.count, records: page == 1 ? filtered : [])
    }

    func submitAppeal(for record: AttendanceRecord, targetStatus: Int, remark: String) async throws {
        throw CampusWebError.server("模拟预览不支持提交真实申诉")
    }

    func revokeAppeal(bh: String) async throws {
        throw CampusWebError.server("模拟预览不支持撤销真实申诉")
    }

    func grades() throws -> CampusGradeReport {
        try GraduateAcademicParser.grades(in: Data("""
        {"xwklist":[{"kcmc":"矩阵分析","kcbh":"G102","kcxf":3,"cj":93,"xxxq":2},
         {"kcmc":"研究生英语","kcbh":"G103","kcxf":2,"cj":89,"xxxq":1}],
         "fxwklist":[{"kcmc":"研究方法与论文写作","kcbh":"G101","kcxf":2,"cj":"优秀","xxxq":2},
         {"kcmc":"工程实践","kcbh":"G104","kcxf":1,"cj":"通过","xxxq":1}]}
        """.utf8))
    }

    func report() -> AnnualReportPayload {
        var builder = AnnualReportBuilder(year: 2026, postgraduate: true)
        builder.markCardAvailable()
        for index in 0..<40 {
            let time = Self.monday.addingTimeInterval(Double(index * 86400 + (index.isMultiple(of: 3) ? 27_000 : 43_200)))
            let place = index.isMultiple(of: 2) ? "榴园食堂" : "桂园食堂"
            builder.addCardRecord(.init(time: time, amountFen: index.isMultiple(of: 3) ? 450 : 1250,
                                        kind: .meal, balanceAfterFen: 8650, terminal: "sample", canteen: place,
                                        location: place + "一楼", name: place))
        }
        if let semester = AnnualReportRepository.personalTerm(.current(date: Self.monday), first: Self.monday,
                                                               courses: Self.courses, year: 2026, postgraduate: true) {
            builder.setTimetable([semester])
        }
        builder.setAttendance(records.map {
            .init(status: $0.status == 1 ? .normal : .late, courseName: $0.courseName,
                  punchTime: ReportDates.timestamp($0.punchTime),
                  classStart: ReportDates.timestamp("\($0.classDate) \($0.startTime)"), building: $0.building)
        })
        return builder.build()
    }

    func schedule() -> [Course] { Self.courses }
    func currentWeek() -> Int { week }
    func exams() throws -> [CampusExam] { throw CampusCoreError.invalidResponse }
    func initialize(cookiesJSON: String) {}
    func dumpCookies() -> String { "[]" }
    func cookiesFlat() -> String { "[]" }
    func cardBalance() -> Double { 86.5 }
    func cardQRCode() -> String { "AHUTONG-SAMPLE-NOT-FOR-PAYMENT" }
}
#endif
