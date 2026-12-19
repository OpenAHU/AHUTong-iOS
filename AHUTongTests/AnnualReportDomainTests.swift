import XCTest
@testable import AHUTong

final class AnnualReportDomainTests: XCTestCase {
    private typealias Builder = AnnualReportBuilder

    private func at(_ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0, _ second: Int = 0,
                    year: Int = 2026) -> Date {
        ScheduleCalendar.campus.date(from: .init(year: year, month: month, day: day, hour: hour, minute: minute, second: second))!
    }

    private func transaction(_ date: Date, _ fen: Int64 = 500, _ kind: Builder.CardKind = .meal,
                             terminal: String = "A", balance: Int64? = nil) -> Builder.CardRecord {
        .init(time: date, amountFen: fen, kind: kind, balanceAfterFen: balance,
              terminal: terminal, canteen: "榴园", location: "榴园二楼", name: "食堂")
    }

    private func course(_ name: String = "高数", _ weekday: Int = 1, _ start: String = "08:00",
                        _ weeks: [Int] = [1], units: Int = 2) -> Builder.TimetableActivity {
        .init(courseName: name, weekday: weekday, startTime: start,
              startUnit: 1, endUnit: units, weekIndexes: weeks, building: "博学楼")
    }

    private func spring(_ courses: [Builder.TimetableActivity]) -> Builder.TimetableSemester {
        .init(id: "2025-2026-2", week1Monday: at(2, 23), activities: courses)
    }

    private func exam(_ course: String, _ date: Date?, _ seat: String = "12") -> Builder.ExamRecord {
        .init(courseName: course, start: date, end: date?.addingTimeInterval(3600),
              location: "磬苑校区-博学楼-A101", seatNum: seat)
    }

    private func attendance(_ start: Date, _ lead: Int?, _ status: Builder.AttendanceStatus = .normal) -> Builder.AttendanceRecord {
        .init(status: status, courseName: "高数", punchTime: lead.map { start.addingTimeInterval(-Double($0)) },
              classStart: start, building: "文典阁")
    }

    func testMissingSourcesEncodeEveryV2KeyIncludingNestedNulls() throws {
        let payload = Builder(year: 2026).build()
        XCTAssertEqual(payload.scenes, [.cover, .finale])
        XCTAssertEqual(payload.missingSources.map(\.id), ["card", "attendance", "exam", "timetable"])
        let data = try JSONEncoder().encode(payload)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(Set(json.keys), ["schemaVersion", "year", "timezone", "scenes", "coverage", "missingSources",
                                       "persona", "bill", "meals", "breakfast", "breakfastEarly", "extremes", "window",
                                       "exam", "attendance", "punch", "timetable", "activity", "fullestDay", "wallet",
                                       "dinner", "classDays", "personaCode"])
        XCTAssertEqual(json["schemaVersion"] as? Int, 2)
        XCTAssertEqual(json["timezone"] as? String, "Asia/Shanghai")
        XCTAssertTrue(json["personaCode"] is NSNull)
        let coverage = try XCTUnwrap(json["coverage"] as? [String: Any])
        XCTAssertTrue(coverage["dataStartAt"] is NSNull)
        XCTAssertTrue((coverage["card"] as? [String: Any])?["from"] is NSNull)
        XCTAssertEqual(try JSONDecoder().decode(AnnualReportPayload.self, from: data), payload)
    }

    func testBoundUnusedCardIsZeroAndStillIncludesTwelveMonths() {
        var builder = Builder(year: 2026)
        builder.markCardAvailable()
        let report = builder.build()
        XCTAssertEqual(report.scenes, [.cover, .bill, .breakfast, .wallet, .finale])
        XCTAssertEqual(report.bill?.totalExpenseFen, 0)
        XCTAssertEqual(report.bill?.monthly.count, 12)
        XCTAssertEqual(report.coverage.dataStartAt, "2026-01-01")
        XCTAssertEqual(report.breakfast?.rate, 0)
    }

    func testInterruptedCardPaginationDoesNotExposePartialData() {
        var builder = Builder(year: 2026)
        builder.addCardRecord(transaction(at(2, 23, 12)))
        builder.setWindowMap(["A": "面馆"])
        builder.setTimetable([spring([course()])])
        let report = builder.build()
        XCTAssertEqual(report.coverage.card, .init(available: false, from: nil, to: nil, recordCount: 0))
        XCTAssertEqual(report.scenes, [.cover, .timetable, .earlyWeekend, .classDays, .finale])
        XCTAssertNil(report.meals)
        XCTAssertNil(report.window)
        XCTAssertNil(report.activity)
        XCTAssertNil(report.extremes)
    }

    func testCorruptAmountCannotOverflowTotalsOrProducePartialBill() {
        var builder = Builder(year: 2026)
        builder.addCardRecord(transaction(at(3, 1, 12), .max))
        builder.addCardRecord(transaction(at(3, 1, 18), 1))
        builder.markCardAvailable()
        XCTAssertFalse(builder.build().coverage.card.available)
        XCTAssertNil(builder.build().bill)
    }

    func testSpendingDayBoundaryAtFourAmAlsoAppliesAcrossYears() {
        var builder = Builder(year: 2026)
        builder.markCardAvailable()
        for day in [at(1, 1, 3, 59), at(1, 1, 3, 59, year: 2027), at(1, 1, 4, year: 2027)] {
            builder.addCardRecord(transaction(day))
        }
        let report = builder.build()
        XCTAssertEqual(report.coverage.card.recordCount, 1)
        XCTAssertEqual(report.bill?.monthly.last?.expenseFen, 500)
        XCTAssertEqual(report.extremes?.earliestMeal, .init(date: "2026-12-31", time: "03:59", amountFen: 500))
        XCTAssertNil(report.extremes?.latestNight)
    }

    func testMealPeriodsIncludeBreakfastLunchDinnerAndLateSnacks() {
        var builder = Builder(year: 2026)
        builder.markCardAvailable()
        let times = [(5, 59), (6, 0), (9, 59), (10, 0), (14, 59), (15, 0), (16, 0), (21, 59), (22, 0)]
        for (index, time) in times.enumerated() {
            builder.addCardRecord(transaction(at(3, 1, time.0, time.1), Int64(index + 1) * 100))
        }
        let report = builder.build()
        XCTAssertEqual(report.meals?.counts, .init(breakfast: 2, lunch: 2, dinner: 2, night: 3))
        XCTAssertEqual(report.meals?.amountsFen, .init(breakfast: 500, lunch: 900, dinner: 1500, night: 1600))
        XCTAssertEqual(report.extremes?.latestNight?.time, "22:00")
    }

    func testMealShareRoundingAwardsEqualRemaindersInDisplayOrder() {
        var builder = Builder(year: 2026)
        builder.markCardAvailable()
        for h in [7, 12, 18] { builder.addCardRecord(transaction(at(1, 1, h), 1)) }
        let report = builder.build()
        XCTAssertEqual(report.meals?.amountShare, .init(breakfast: 0.334, lunch: 0.333, dinner: 0.333, night: 0))
        XCTAssertEqual(report.meals?.countShare, report.meals?.amountShare)
    }

    func testNonCanteenChargesCountAsSpendingAndRechargeOnlyChangesBalance() {
        var builder = Builder(year: 2026)
        builder.markCardAvailable()
        builder.addCardRecord(transaction(at(1, 2, 12), 500, balance: 1200))
        builder.addCardRecord(transaction(at(1, 3, 11), 200, .otherExpense, balance: 1000))
        builder.addCardRecord(transaction(at(1, 4, 11), 800, .income, balance: 1800))
        let report = builder.build()
        XCTAssertEqual(report.bill?.totalExpenseFen, 700)
        XCTAssertEqual(report.bill?.canteenFen, 500)
        XCTAssertEqual(report.bill?.nonCanteenCount, 1)
        XCTAssertEqual(report.bill?.activeDays, 2)
        XCTAssertEqual(report.meals?.counts.lunch, 1)
        XCTAssertEqual(report.wallet?.balanceMinFen, 1000)
        XCTAssertEqual(report.wallet?.balanceMaxFen, 1800)
    }

    func testMostExpensiveMealDayTiesFavorMoreMealsThenEarlierDay() {
        var builder = Builder(year: 2026)
        builder.markCardAvailable()
        builder.addCardRecord(transaction(at(4, 1, 12), 1000))
        for day in [4, 3] {
            builder.addCardRecord(transaction(at(4, day, 18)))
            builder.addCardRecord(transaction(at(4, day, 12)))
        }
        let bill = builder.build().bill
        XCTAssertEqual(bill?.maxDay, .init(date: "2026-04-03", expenseFen: 1000, count: 2))
        XCTAssertEqual(bill?.maxDayMeals.map(\.time), ["12:00", "18:00"])
    }

    func testFavoriteWindowSkipsUnmappedTerminalsAndBreakfast() {
        var builder = Builder(year: 2026)
        builder.markCardAvailable()
        for day in 1...3 {
            builder.addCardRecord(transaction(at(5, day, 7), terminal: "B"))
            builder.addCardRecord(transaction(at(5, day, 12)))
        }
        builder.addCardRecord(transaction(at(5, 1, 17), 501, terminal: "C"))
        builder.addCardRecord(transaction(at(5, 2, 17), terminal: "C"))
        XCTAssertFalse(builder.build().scenes.contains(.window))
        builder.setWindowMap(["B": "早餐", "C": "面馆"])
        let window = builder.build().window
        XCTAssertEqual(window?.top?.windowName, "面馆")
        XCTAssertEqual(window?.top?.mealCount, 2)
        XCTAssertEqual(window?.top?.avgFen, 501)
    }

    func testBreakfastUsesUnionOfSpendingAndClassDaysAndSeparatesEarlyClasses() {
        var builder = Builder(year: 2026)
        builder.markCardAvailable()
        builder.setTimetable([spring([course("高数", 1, "08:00", [1, 2, 3])])])
        for day in [at(2, 23, 7), at(3, 2, 7), at(3, 4, 12)] { builder.addCardRecord(transaction(day)) }
        let report = builder.build()
        XCTAssertEqual(report.breakfast?.eligibleDays, 4)
        XCTAssertEqual(report.breakfast?.rate, 0.5)
        XCTAssertEqual(report.breakfastEarly?.earlyEightRate, 0.667)
        XCTAssertEqual(report.breakfastEarly?.otherDays, 1)
        XCTAssertEqual(report.breakfastEarly?.otherRate, 0)
    }

    func testEveningMealsClassifyByFirstAndLastClassTime() {
        var builder = Builder(year: 2026)
        builder.markCardAvailable()
        builder.setTimetable([spring([course("晚课", 5, "19:00", [1, 2, 3])])])
        builder.addCardRecord(transaction(at(2, 27, 18)))
        builder.addCardRecord(transaction(at(3, 6, 20, 30)))
        XCTAssertEqual(builder.build().dinner, .init(eveningClassDays: 3, beforeClass: 1, afterClass: 1, skipped: 1))
    }

    func testClassTimesDeduplicateWeeksAcrossTwoTermsAndRespectCalendarYear() {
        var builder = Builder(year: 2026)
        builder.setTimetable([
            spring([course("高数", 1, "8:00:00", [1, 2, 2]), course("体育", 6, "08:05", [1, 53], units: 3)]),
            .init(id: "2026-2027-1", week1Monday: at(9, 7), activities: [course()])
        ])
        let report = builder.build()
        XCTAssertEqual(report.timetable?.semesterCount, 2)
        XCTAssertEqual(report.timetable?.courseCount, 2)
        XCTAssertEqual(report.timetable?.sessionCount, 4)
        XCTAssertEqual(report.timetable?.totalMinutes, 405)
        XCTAssertEqual(report.timetable?.earlyEightCount, 3)
        XCTAssertEqual(report.classDays?.weekendClassDays, 1)
        XCTAssertEqual(report.classDays?.fullest?.date, "2026-02-28")
        XCTAssertEqual(report.coverage.timetable.to, "2026-09-07")
    }

    func testBusiestCampusDayMergesPurchasesClassesAndPunches() {
        var builder = Builder(year: 2026)
        builder.markCardAvailable()
        builder.setTimetable([spring([course()])])
        builder.setAttendance([attendance(at(2, 23, 8), 600)])
        for day in [23, 24, 25, 27] { builder.addCardRecord(transaction(at(2, day, 12))) }
        let report = builder.build()
        XCTAssertEqual(report.activity?.longestStreak, 3)
        XCTAssertEqual(report.activity?.streakEnd, "2026-02-25")
        XCTAssertEqual(report.fullestDay, .init(date: "2026-02-23", events: 3, startTime: "07:50", endTime: "12:00",
                                              spanMinutes: 250, places: ["榴园", "榴园二楼", "博学楼", "文典阁"]))
    }

    func testAvailableButEmptyExamsKeepTheHardestDayScene() {
        var builder = Builder(year: 2026)
        builder.setExams([exam("未定", nil), exam("上年", at(12, 30, year: 2025))])
        let report = builder.build()
        XCTAssertEqual(report.scenes, [.cover, .hardestDay, .finale])
        XCTAssertEqual(report.exam?.count, 0)
        XCTAssertNil(report.exam?.hardestDay)
    }

    func testExamWeeksTermsAndConsecutiveExamBoundaries() {
        var builder = Builder(year: 2026)
        builder.setExams([exam("高数", at(1, 5, 8)), exam("英语", at(1, 5, 11)),
                          exam("体育", at(5, 4, 9), "2号"), exam("物理", at(11, 13, 14), "1")])
        let report = builder.build()
        XCTAssertEqual(report.coverage.exam.semesterCount, 3)
        XCTAssertEqual(report.exam?.weekCount, 3)
        XCTAssertEqual(report.exam?.mainRoom, "磬苑校区 A101")
        XCTAssertEqual(report.exam?.luckySeat, .init(seatNum: "12", count: 2))
        XCTAssertEqual(report.exam?.backToBackCount, 1)
        XCTAssertEqual(report.exam?.hardestDay?.courses, ["高数", "英语"])
    }

    func testAttendanceExcludesLeaveAndUsesClassDateWhenPunchIsMissing() {
        var builder = Builder(year: 2026)
        builder.setAttendance([attendance(at(3, 1, 8), 19), attendance(at(3, 3, 8), -60, .late),
                               attendance(at(3, 5, 8), nil, .absent), attendance(at(3, 6, 8), nil, .leave),
                               attendance(at(3, 7, 8, year: 2025), nil, .absent)])
        let report = builder.build()
        XCTAssertEqual(report.coverage.attendance.recordCount, 4)
        XCTAssertEqual(report.coverage.attendance.to, "2026-03-06")
        XCTAssertEqual(report.attendance?.rate, 0.333)
        XCTAssertEqual(report.attendance?.leave, 1)
    }

    func testOnlyNormalPunchCanBeTightestAndSparseAttendanceUsesTimetableBuilding() {
        var builder = Builder(year: 2026)
        builder.setTimetable([spring([course(), course("英语"), course("体育")])])
        builder.setAttendance([attendance(at(3, 1, 8), 7200, .late), attendance(at(3, 2, 8), 19),
                               attendance(at(3, 3, 8), 10, .absent), attendance(at(3, 4, 8), -60)])
        let punch = builder.build().punch
        XCTAssertEqual(punch?.earliest?.leadMinutes, 120)
        XCTAssertEqual(punch?.tightest?.leadSeconds, 19)
        XCTAssertEqual(punch?.topBuilding, .init(name: "博学楼", count: 3, source: "timetable"))
        XCTAssertEqual(punch?.lastMinuteCount, 2)
        XCTAssertEqual(punch?.leadMeanSeconds, 2410)
    }

    func testPersonaRequiresEnoughMealsAndUsesSortedPunchMedian() {
        var builder = Builder(year: 2026)
        builder.markCardAvailable()
        for day in 1...19 { builder.addCardRecord(transaction(at(3, day, 12))) }
        builder.setAttendance([10, 30, 201, 120, 400].enumerated().map { attendance(at(3, $0.offset + 1, 8), $0.element) })
        XCTAssertNil(builder.build().personaCode)
        builder.addCardRecord(transaction(at(3, 20, 12)))
        let report = builder.build()
        XCTAssertEqual(report.punch?.leadMedianSeconds, 201)
        XCTAssertEqual(report.personaCode, .init(earlyBird: false, loyal: true, lastMinute: true))
    }

    func testStudentFactsUseReportGenerationDayAndRoundLifeShare() {
        var builder = Builder(year: 2026, today: at(12, 20, 17))
        builder.setPersona(.init(major: " 统计学 ", department: " ", campus: "磬苑校区",
                                 birthDate: at(3, 4, year: 2007), admissionDate: at(9, 10, year: 2025), highSchool: "测试中学"))
        let persona = builder.build().persona
        XCTAssertEqual(persona?.major, "统计学")
        XCTAssertNil(persona?.department)
        XCTAssertEqual(persona?.daysSinceBirth, 7231)
        XCTAssertEqual(persona?.daysSinceAdmission, 466)
        XCTAssertEqual(persona?.lifeShareAtAHU, 0.064)
    }
}
