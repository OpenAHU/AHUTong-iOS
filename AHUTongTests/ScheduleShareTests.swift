import XCTest
@testable import AHUTong

@MainActor
final class ScheduleShareTests: XCTestCase {
    // Produced by Android's ScheduleShareCodec.encode and Gson.
    private static let android = """
    {"schedule":{"v":1,"semester":"2026-2027-1","term":"2026-2027-1","startDate":"2026-09-07",
    "courses":[{"n":"数据结构","w":2,"s":13,"e":2,"ws":[1,3,5],"t":"测试","l":"A401","c":"20:40-22:15"}]},"expiresIn":1799}
    """
    private let semester = "2026-2027-1"
    private let start = ScheduleCalendar.campus.date(from: DateComponents(year: 2026, month: 9, day: 7))!
    private let course = Course(weekday: 2, startWeek: 1, endWeek: 5, extra: "私密备注", location: "A401",
                                name: "数据结构", teacher: "测试", duration: 2, startPeriod: 13, courseID: "internal",
                                weekIndexes: [1, 3, 5], startMinute: 1240, endMinute: 1335)

    private func client(_ status: Int = 200) -> ScheduleShareClient {
        let body = Data(Self.android.utf8)
        return ScheduleShareClient { request in
            XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"))
            XCTAssertFalse(request.httpShouldHandleCookies)
            return (body, HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
        }
    }

    func testRecognizesAndroidShareTextAndLastStandaloneCode() {
        XCTAssertEqual(ScheduleShareCode.extract("我在「安大通」给你分享了我的课表，快去粘贴查看吧：XMMB6CTI"), "XMMB6CTI")
        XCTAssertEqual(ScheduleShareCode.extract("旧码 ABCD1234 新码  ab12cd34  "), "AB12CD34")
        XCTAssertNil(ScheduleShareCode.extract("aABCD1234"))
        XCTAssertNil(ScheduleShareCode.extract("ABCD12345"))
        XCTAssertNil(ScheduleShareCode.extract("中文1234567"))
    }

    func testOutboundContractMatchesAndroidAndDoesNotReshareImportedOrPrivateData() async throws {
        let other = try await client().fetch("ABCD1234").imported(for: semester)
        let payload = try ScheduleSharePayload(semester: semester, start: start, courses: [course] + other)
        let token = UUID()
        let android = Data(Self.android.utf8)
        let remote = ScheduleShareClient { request in
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.url?.absoluteString, "https://inchangejiang.cn/api/schedule-share")
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Reporter-Token"), token.uuidString.lowercased())
            XCTAssertFalse(request.httpShouldHandleCookies)
            let envelope = try JSONSerialization.jsonObject(with: android) as? NSDictionary
            let body = try JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? NSDictionary
            XCTAssertEqual(body, envelope?["schedule"] as? NSDictionary)
            let response = HTTPURLResponse(url: request.url!, statusCode: 201, httpVersion: nil, headerFields: nil)!
            return (Data(#"{"code":"AB12cd34","expiresIn":90}"#.utf8), response)
        }
        let code = try await remote.create(payload, reporter: token)
        XCTAssertEqual(code.value, "AB12CD34")
        XCTAssertEqual(ScheduleShareCode.extract(code.text), "AB12CD34")
        XCTAssertLessThanOrEqual(code.expiresAt.timeIntervalSinceNow, 90)
    }

    func testInboundContractPreservesIrregularWeeksAndPostgraduateClocks() async throws {
        let body = Data(Self.android.utf8)
        let remote = ScheduleShareClient { request in
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.url?.absoluteString, "https://inchangejiang.cn/api/schedule-share/ABCD1234")
            XCTAssertNil(request.value(forHTTPHeaderField: "X-Reporter-Token"))
            return (body, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        let payload = try await remote.fetch("我在「安大通」给你分享了我的课表，快去粘贴查看吧：abcd1234")
        let imported = try XCTUnwrap(payload.imported(for: semester).first)
        XCTAssertTrue(imported.isShared)
        XCTAssertEqual(imported.activeWeeks, [1, 3, 5])
        XCTAssertEqual(imported.endPeriod, 14)
        XCTAssertEqual(imported.startMinute, 1240)
        XCTAssertEqual(imported.endMinute, 1335)
        XCTAssertEqual(imported.teacher, "测试")
        XCTAssertEqual(imported.location, "A401")
    }

    func testMalformedAndroidRowsDoNotDiscardValidClocksOrWeeks() throws {
        let json = """
        {"v":1,"semester":"2026-2027-1","courses":[null,{"n":"缺节次","ws":[1]},
         {"n":"研讨课","w":3,"s":1,"e":2,"ws":[7,3,1,3],"c":" 8：10 — 09：50 ","sd":"单","id":"private"}]}
        """
        let payload = try JSONDecoder().decode(ScheduleSharePayload.self, from: Data(json.utf8))
        let courses = try payload.imported(for: semester)
        XCTAssertEqual(courses.count, 1)
        XCTAssertEqual(courses.first?.startMinute, 490)
        XCTAssertEqual(courses.first?.endMinute, 590)
        XCTAssertEqual(courses.first?.activeWeeks, [1, 3, 7])
        XCTAssertFalse(try XCTUnwrap(courses.first).courseID.contains("private"))
    }

    func testRolloverRequiresAConfirmedUnexpiredPreviousTerm() throws {
        let previous = try XCTUnwrap(Semester.parse(semester))
        let first = try XCTUnwrap(ReportDates.day("2026-09-28"))
        let date = try XCTUnwrap(ReportDates.day("2027-02-01"))
        let expired = try XCTUnwrap(ReportDates.day("2027-02-15"))
        XCTAssertEqual(Semester.sharing(at: date, cached: previous, start: first), previous)
        XCTAssertEqual(Semester.sharing(at: expired, cached: previous, start: first), previous.next)
        XCTAssertEqual(Semester.sharing(at: date, cached: previous, start: nil), previous.next)
        let payload = try ScheduleSharePayload(semester: semester, start: first, courses: [course])
        let widget = try payload.widgetSnapshot(now: date) { .unavailable(.signedOut) }
        XCTAssertEqual(widget.resolved(at: date).currentWeek, 19)
        XCTAssertThrowsError(try payload.widgetSnapshot(now: expired) { .unavailable(.signedOut) })
        let wrong = try ScheduleSharePayload(semester: previous.next.rawValue, start: first, courses: [course])
        XCTAssertThrowsError(try wrong.widgetSnapshot(now: first) { .unavailable(.signedOut) })
    }

    func testUnsupportedVersionAndOversizedPayloadAreRejectedBeforeImport() {
        let rows = Array(repeating: "null", count: 501).joined(separator: ",")
        for (version, courses) in [(2, ""), (1, rows)] {
            let data = Data(#"{"v":\#(version),"semester":"2026-2027-1","courses":[\#(courses)]}"#.utf8)
            XCTAssertThrowsError(try JSONDecoder().decode(ScheduleSharePayload.self, from: data))
        }
    }

    func testUnconfirmedCreationDoesNotRepeatTheUpload() async throws {
        let payload = try ScheduleSharePayload(semester: semester, start: start, courses: [course])
        actor Requests {
            var count = 0
            func record() { count += 1 }
        }
        let sent = Requests()
        let client = ScheduleShareClient { request in
            XCTAssertEqual(request.httpMethod, "POST")
            await sent.record()
            throw URLError(.timedOut)
        }
        do {
            _ = try await client.create(payload, reporter: UUID())
            XCTFail("Unexpected success")
        } catch { XCTAssertEqual(error as? ScheduleShareError, .creationUnconfirmed) }
        let count = await sent.count
        XCTAssertEqual(count, 1)
    }

    func testWrongSemesterCannotBeImported() async throws {
        let payload = try await client().fetch("ABCD1234")
        XCTAssertThrowsError(try payload.imported(for: "2025-2026-2")) { error in
            XCTAssertEqual(error as? ScheduleShareError, .mismatch)
        }
    }

    func testFiltersInvalidEntriesAndNormalizesWeeks() throws {
        let data = Data(#"{"v":1,"semester":"2026-2027-1","courses":[{"n":"错","w":8,"s":1,"e":2,"ws":[1]},{"n":" 体\u0000育 ","w":2,"s":1,"e":2,"ws":[3,3,31,1]}]}"#.utf8)
        let courses = try JSONDecoder().decode(ScheduleSharePayload.self, from: data).imported(for: semester)
        XCTAssertEqual(courses.map(\.name), ["体育"])
        XCTAssertEqual(courses.first?.activeWeeks, [1, 3])
    }

    func testRateLimitDoesNotTriggerAnotherUpload() async throws {
        let payload = try ScheduleSharePayload(semester: semester, start: start, courses: [course])
        actor Counter {
            var count = 0
            func record() { count += 1 }
        }
        let calls = Counter()
        let remote = ScheduleShareClient { request in
            await calls.record()
            return (Data(), HTTPURLResponse(url: request.url!, statusCode: 429, httpVersion: nil, headerFields: nil)!)
        }
        do {
            _ = try await remote.create(payload, reporter: UUID())
            XCTFail("Expected rate limit")
        } catch { XCTAssertEqual(error as? ScheduleShareError, .limit) }
        let count = await calls.count
        XCTAssertEqual(count, 1)
    }

    func testImportedCopyAndModeAreIsolatedAndDeletable() async {
        let store = InMemoryDataStore()
        let owner = UserScopedStore(store: store, userID: "A")
        let model = SharedScheduleModel(store: owner, client: client(), isolated: false)
        await model.receive("abcd1234", semester: semester)
        XCTAssertEqual(model.mode, .together)
        await model.changeMode(.partner)
        let restored = SharedScheduleModel(store: owner)
        await restored.load()
        XCTAssertEqual(restored.mode, .partner)
        XCTAssertNotNil(restored.imported?.importedAt)
        let another = SharedScheduleModel(store: UserScopedStore(store: store, userID: "B"))
        await another.load()
        XCTAssertNil(another.imported)
        await model.clear()
        await restored.load()
        XCTAssertNil(restored.imported)
    }

    func testOverlappingCoursesShareAVisibleBlockWithOwnerFirst() async throws {
        let other = try await client().fetch("abcd1234").imported(for: semester)
        let mine = Course(weekday: 2, startWeek: 1, endWeek: 5, location: "A401", name: "微积分",
                          teacher: "", duration: 2, startPeriod: 12, courseID: "mine", weekIndexes: [1])
        let groups = ScheduleOverviewLayout.parallelGroups(for: other + [mine])
        XCTAssertEqual(groups.count, 1)
        XCTAssertEqual(groups.first?.duration, 3)
        XCTAssertEqual(groups.first?.courses.map(\.isShared), [false, true])
    }

    func testWidgetRestoresManualImportOfflineAfterCodeExpires() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let first = WidgetShareStore(folder: folder, client: client())
        let imported = await first.snapshot(for: "abCD1234", now: start) { .unavailable(.sharingUnavailable) }
        XCTAssertEqual(imported.courses.first?.endMinute, 1335)
        let next = WidgetShareStore(folder: folder, client: client(404))
        let later = start.addingTimeInterval(14 * 86400)
        let cached = await next.snapshot(for: "分享码 ABCD1234", now: later)
        XCTAssertEqual(cached.resolved(at: later).currentWeek, 3)
        XCTAssertEqual(cached.resolved(at: later).courses, imported.courses)
        let unknown = await next.snapshot(for: "ABCD5678", now: later) { imported }
        XCTAssertEqual(unknown.status, .invalidImport)
        let automatic = await next.snapshot(for: " ", now: later) { .unavailable(.signedOut) }
        XCTAssertEqual(automatic.status, .signedOut)
    }

    func testWidgetSeparatesNetworkFailureFromInvalidCode() async {
        let store = WidgetShareStore(folder: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString),
                                     client: client(503))
        let value = await store.snapshot(for: "ABCD1234", now: start)
        XCTAssertEqual(value.status, .importUnavailable)
    }
}
