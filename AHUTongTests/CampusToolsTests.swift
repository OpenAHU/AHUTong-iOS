import SwiftUI
import XCTest
@testable import AHUTong

final class CampusToolsTests: XCTestCase {
    private func residence(_ campus: String, _ building: String, _ floor: String) throws -> LaundryResidence {
        try XCTUnwrap(LaundryResidence(ElectricityRoomPreset(
            campus: .init(name: campus, value: "area"), building: .init(name: building, value: "block"),
            floor: .init(name: floor, value: "floor"), room: .init(name: "不可用于机位匹配", value: "room")
        )))
    }

    func testLaundryPresetMatchesOnlyUniqueDormitory() throws {
        let blocks = try LaundryDirectory.bundled().parks.map { LaundryRoom(orgId: $0.parkName, orgName: $0.parkName) }
        let qy = try residence("磬苑校区", "磬苑兰园Ｂ栋宿舍", "第３层")
        XCTAssertEqual(qy.candidates(in: blocks).map(\.orgName), ["兰园B栋"])
        XCTAssertEqual(qy.floor, 3)
        XCTAssertEqual(try residence("磬苑", "兰园2号楼", "3F").candidates(in: blocks).count, 4)
        XCTAssertTrue(try residence("磬苑", "未登记楼", "1").candidates(in: blocks).isEmpty)
        let lh = try residence("龙河校区", "402号楼", "十一楼")
        XCTAssertEqual(lh.floor, 11)
        XCTAssertEqual(lh.candidates(in: [.init(orgId: "x", orgName: "402幢洗衣房")]).first?.id, "x")
    }

    func testMachineNameDoesNotConfuseFloorWithBuildingOrSlot() {
        XCTAssertEqual(LaundryResidence.level(in: "602号1楼203栋"), 1)
        XCTAssertEqual(LaundryResidence.level(in: "300幢二楼536号"), 2)
        XCTAssertEqual(LaundryResidence.longheBuilding("602号1楼203栋"), "203栋")
        XCTAssertNil(LaundryResidence.level(in: "205幢084号"))
        XCTAssertNil(LaundryResidence.level(in: "402号楼"))
        XCTAssertNil(LaundryResidence.level(in: ""))
    }

    func testLaundryAvailabilityNeverIncludesOtherFloorsOrUnknownStatus() {
        let samples = ["空闲","使用中","不可用","未知","已登记","空闲"].enumerated().map { i, state in
            LaundryMachine(id: "\(i)", name: "设备", detail: "", status: state,
                           floor: [1,2,2,3,4,nil][i], slot: "\(i)")
        }
        let floors = LaundryFloor.groups(samples)
        XCTAssertEqual(floors.map(\.id), [4,3,2,1,0])
        XCTAssertEqual(floors.map(\.availability), ["空闲未知","空闲未知","暂无空闲","1 台空闲","1 台空闲"])
    }

    func testAppealsHaveSeparateRequestedAndAuditedStates() throws {
        let data = Data(#"{"code":200,"data":[{"status":3,"aStatus":1,"flag":"10","remark":"已到课","auditRemark":"已核实"},{"flag":2},{"flag":"0"}]}"#.utf8)
        let result = try AttendanceContract.appeals(data)
        XCTAssertEqual(result.map(\.result), ["通过", "不通过", "未审核"])
        XCTAssertEqual(result[0].reason, "已到课")
        XCTAssertEqual(result[0].response, "已核实")
        XCTAssertEqual(result[0].requested, 1)
        XCTAssertEqual(result[0].original, 3)
        XCTAssertThrowsError(try AttendanceContract.appeals(Data(#"{"code":401}"#.utf8)))
    }

    func testAppealHistoryUsesOnlyClassCoordinates() throws {
        let data = Data(#"{"code":200,"data":{"list":[{"accountBean":{"jtNo":"3-5","checkdate":"2026-10-26"},"stuClassBean":{"classNo":"A1"}}]}}"#.utf8)
        let record = try XCTUnwrap(AttendanceContract.parsePage(data).records.first)
        let params = try JSONDecoder().decode([String:String].self, from: AttendanceContract.appealRequest(for: record))
        XCTAssertEqual(params, ["classNo":"A1","jc":"3-5","sDate":"2026-10-26"])
        XCTAssertEqual(AttendanceContract.appealHistoryURL.path, "/attendance-student/apply/selectList")
    }

    func testFitnessTablesHaveDecreasingScoresAndCorrectDirection() {
        for male in [true,false] {
            for senior in [true,false] {
                let standard = FitnessScore(male: male, senior: senior)
                let rows = FitnessTables.rows[(male ? 0 : 2) + (senior ? 1 : 0)]
                XCTAssertEqual(rows.count, 6)
                for item in FitnessScore.Item.allCases.dropFirst() {
                    let row = rows[item.rawValue - 1]
                    XCTAssertEqual(row.map { standard.points(item, value: $0).score },
                                   male && item == .strength ? FitnessTables.shortScale : FitnessTables.scale)
                }
            }
        }
        XCTAssertEqual(FitnessScore.Item.allCases.reduce(0) { $0 + $1.weight }, 100)
    }

    func testFitnessIncludesCappedBonusesAndBMI() {
        let f = FitnessScore(male: true, senior: false)
        XCTAssertEqual(f.points(.bmi, value: 17.8).score, 80)
        XCTAssertEqual(f.points(.bmi, value: 17.9).score, 100)
        XCTAssertEqual(f.points(.run, value: 162).bonus, 10)
        XCTAssertEqual(f.points(.strength, value: 30).bonus, 10)
        let g = FitnessScore(male: false, senior: true)
        XCTAssertEqual(g.points(.bmi, value: 17.2).score, 100)
        XCTAssertEqual(g.points(.strength, value: FitnessTables.rows[3][4][0]+2).bonus, 1)
        XCTAssertEqual(FitnessScore.seconds("3：17"), 197)
        XCTAssertNil(FitnessScore.seconds("2:67"))
        XCTAssertNil(FitnessScore.seconds("-12"))
    }

    func testBusOrderAndWeekendRules() throws {
        let feed = Data(#"{"code":10000,"object":[{"departureCampus":"甲","departureTime":"08:20:00","remark":"环线 1：途经乙、丙（周末停开）","detils":[{"campusName":"丁"}]}]}"#.utf8)
        let line = try XCTUnwrap(BusLine.parse(feed).first)
        XCTAssertEqual(line.stops, ["甲","乙","丙","丁"])
        XCTAssertEqual(line.minutes, 500)
        XCTAssertTrue(line.serves("乙", "丁"))
        XCTAssertFalse(line.serves("丙", "甲"))
        let sunday = try XCTUnwrap(ScheduleCalendar.campus.date(from: DateComponents(year: 2026, month: 10, day: 25, hour: 7)))
        XCTAssertEqual(line.status(at: sunday), "周末停开")
        XCTAssertNil(line.status(at: sunday.addingTimeInterval(86400)))
        XCTAssertThrowsError(try BusLine.parse(Data(#"{"code":10012}"#.utf8)))
    }

    func testLaundryDirectoryDoesNotReportLiveAvailability() throws {
        let directory = try LaundryDirectory.bundled()
        XCTAssertTrue(directory.parks.contains { $0.parkName == "蕙园" })
        XCTAssertGreaterThan(directory.parks.flatMap(\.devices).count, 1000)
        let devices = directory.machines(park: "蕙园", kind: .dryer)
        XCTAssertFalse(devices.isEmpty)
        XCTAssertFalse(devices.contains(where: \.idle))
        let rooms = try JSONDecoder().decode([LaundryRoom].self, from: Data(#"[{"orgId":42,"orgName":"A"},{"orgId":"12","orgName":"B"}]"#.utf8))
        XCTAssertEqual(rooms.map(\.id), ["42","12"])
    }

    func testIdentityRoutesKeepProviderAndPageTogether() {
        for provider in [ParcelIdentity.taobao, .pinduoduo] {
            let url = URLComponents(url: provider.appURL, resolvingAgainstBaseURL: false)
            XCTAssertEqual(url?.scheme, provider == .taobao ? "tbopen" : "pddopen")
            XCTAssertEqual(url?.queryItems?.first { $0.name == "h5Url" }?.value, provider.page.absoluteString)
        }
        XCTAssertEqual(ToolItem.identityCode.homeID, "identity_code")
        XCTAssertTrue(ToolItem.pddIdentityCode.isAvailable(postgraduate: true))
        XCTAssertFalse(ToolItem.evaluation.isAvailable(postgraduate: true))
    }

    func testTimelineAndClassCardsUseTheSameScaleDuringLunchAndShortBreaks() throws {
        let rows = ScheduleClock.periods(13, courses: [])
        let axis = ScheduleClock.Layout(rows: rows, timeline: .continuous)
        XCTAssertNil(axis.marker(at: 479))
        XCTAssertEqual(axis.marker(at: 480), axis.top(1))
        XCTAssertEqual(axis.marker(at: 525), axis.top(1) + axis.height(1))
        XCTAssertEqual(axis.marker(at: 530), axis.top(2))
        let lunch = try XCTUnwrap(axis.marker(at: 13 * 60 + 10))
        XCTAssertEqual(axis.top(6) - lunch, 50 * 48.0 / 45.0, accuracy: 0.001)
        XCTAssertEqual(lunch - axis.top(5), 100 * 48.0 / 45.0, accuracy: 0.001)
        XCTAssertEqual(axis.marker(at: 840), axis.top(6))
        XCTAssertNil(axis.marker(at: 1285))
    }

    func testCompactLayoutKeepsOriginalSpacingWhenTimelineIsOff() {
        let compact = ScheduleClock.Layout(rows: ScheduleClock.periods(13, courses: []), timeline: .off)
        XCTAssertEqual(compact.top(6), 264)
        XCTAssertEqual(compact.height(6, duration: 2), 100)
        XCTAssertNil(compact.marker(at: 790))
    }

    func testGraduateTimelineDoesNotReserveLunchOrEveningWhitespace() throws {
        let rows = ScheduleClock.periods(13, courses: [])
        let clock = ScheduleClock.Layout(rows: rows, timeline: .compact)
        let off = ScheduleClock.Layout(rows: rows, timeline: .off)
        XCTAssertEqual(clock.height, off.height)
        for period in 1...13 {
            XCTAssertEqual(clock.top(period), off.top(period))
            XCTAssertEqual(clock.marker(at: rows[period - 1].lowerBound), clock.top(period))
        }
        let morningEnd = clock.top(1) + clock.height(1, duration: 5)
        XCTAssertEqual(clock.top(6) - morningEnd, 4)
        XCTAssertEqual(clock.top(11) - clock.top(10) - clock.height(10), 4)
        let lunch = try XCTUnwrap(clock.marker(at: 13 * 60 + 10))
        XCTAssertEqual(lunch, morningEnd + 4 * 55.0 / 105.0, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(clock.marker(at: 14 * 60 + 15)), clock.top(6) + 16, accuracy: 0.001)
        XCTAssertNil(clock.marker(at: 479))
        XCTAssertNil(clock.marker(at: 1285))
    }

    func testGraduatePeriodAndSharedTimeIsolation() {
        let c = Course(weekday: 3, startWeek: 1, endWeek: 12, location: "教室", name: "研讨",
                       teacher: "", duration: 2, startPeriod: 1, courseID: "gmis|1", weekIndexes: [],
                       startMinute: 490, endMinute: 585)
        let rows = ScheduleClock.periods(13, courses: [c])
        XCTAssertEqual(rows[0], 490..<535)
        XCTAssertEqual(rows[1], 540..<585)
        let axis = ScheduleClock.Layout(rows: rows, timeline: .continuous)
        XCTAssertEqual(axis.marker(at: 540), axis.top(2))
    }

    @MainActor
    func testHomeReflowsInPlaceOnWindowResize() async throws {
        final class Positions {
            var top = CGRect.zero
            var bottom = CGRect.zero
        }
        let positions = Positions()
        let content = AdaptiveHomeContent(editing: false) {
            Color.blue.frame(height: 100).onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { positions.top = $0 }
        } cards: {
            Color.orange.frame(height: 100).onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { positions.bottom = $0 }
        }.environment(\.horizontalSizeClass, .regular).environment(\.dynamicTypeSize, .large)
        let host = UIHostingController(rootView: content)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let container = UIViewController()
        window.rootViewController = container
        window.isHidden = false
        defer { window.isHidden = true; window.rootViewController = nil }
        host.safeAreaRegions = []
        container.addChild(host)
        let view = try XCTUnwrap(host.view)
        container.view.addSubview(view)
        host.didMove(toParent: container)
        for width: CGFloat in [350, 720, 380] {
            view.frame = CGRect(x: 0, y: 0, width: width, height: 520)
            for _ in 0..<30 {
                view.setNeedsLayout()
                view.layoutIfNeeded()
                try await Task.sleep(for: .milliseconds(15))
                if positions.bottom.maxX == width && (positions.bottom.minX > 0) == (width == 720) { break }
            }
            XCTAssertGreaterThan(positions.top.width, 0)
            XCTAssertEqual(positions.bottom.maxX, width, accuracy: 1)
            if width == 720 {
                XCTAssertEqual(positions.top.minY, positions.bottom.minY, accuracy: 1)
                XCTAssertGreaterThanOrEqual(positions.bottom.minX, positions.top.maxX)
            } else {
                XCTAssertGreaterThan(positions.bottom.minY, positions.top.maxY)
            }
        }
    }

    func testLayoutFollowsWindowAndTypeSizeChanges() {
        for width in [320.0, 355.0, 402.0, 520.0, 670.0, 760.0, 840.0] {
            let wide = AdaptiveHomeContentLayout.sideBySide(width: .regular, type: .large, editing: false, available: width)
            XCTAssertEqual(wide, width >= 640)
            XCTAssertLessThanOrEqual(ScheduleToolbarLayout.width(in: width, regular: true) + 184, width)
        }
        XCTAssertFalse(AdaptiveHomeContentLayout.sideBySide(width: .regular, type: .accessibility1, editing: false, available: 780))
    }

    func testEvaluationOnlyAcceptsSchoolRedirectAndSupportedQuestions() throws {
        XCTAssertEqual(try EvaluationService.entryToken("https://jw.ahu.edu.cn/evaluation-student-frontend/#/login?token=demo%2B1"), "demo+1")
        XCTAssertThrowsError(try EvaluationService.entryToken("https://example.com/#/login?token=demo"))
        XCTAssertThrowsError(try EvaluationForm(["id":1, "questions":#"[{"attribute":{"id":1,"typeId":8}}]"#]))
    }

    func testEvaluationRequiresChoiceAndBindsCorrectTeacher() throws {
        let task = TeachingTask(id: "T", formID: "42", course: "示例", teacher: "教师", open: true)
        let questionnaire = try EvaluationForm(["id":42, "nameZh":"课程评价",
            "questions":#"[{"attribute":{"id":1,"typeId":1,"required":true,"name":"授课","enableScore":true},"options":[{"optionId":2,"optionScore":5,"value":"好"}]},{"attribute":{"id":3,"typeId":4,"name":"建议"}}]"#])
        XCTAssertThrowsError(try questionnaire.submission(for: task, answers: [:], anonymous: true))
        XCTAssertThrowsError(try questionnaire.submission(for: task, answers: ["1":"99"], anonymous: true))
        let body = try questionnaire.submission(for: task, answers: ["1":"2", "3":"建议"], anonymous: true)
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? EvaluationJSON)
        let form = try XCTUnwrap(root["evaluationQuestionnaireRes"] as? EvaluationJSON)
        let items = try XCTUnwrap(form["questionAnsSaveList"] as? [EvaluationJSON])
        XCTAssertEqual(root["stdSumTaskId"] as? String, "T")
        XCTAssertEqual(root["anonymous"] as? Bool, true)
        XCTAssertEqual(items.first?["score"] as? Double, 5)
        XCTAssertEqual(items.last?["answer"] as? String, "建议")
    }
}
