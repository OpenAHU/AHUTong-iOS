import XCTest
@testable import AHUTong

final class AttendanceTests: XCTestCase {
    func testAbsenceUsesActualAccountDateAndSectionsRatherThanSemesterTemplate() throws {
        let page = try AttendanceContract.parsePage(Data(#"{"code":200,"data":{"totalCount":1,"list":[{"subjectBean":{"sName":"高等数学","sCode":"M001"},"accountBean":{"checkdate":"2026-10-23","startJc":3,"endJc":4},"accountDetailEntity":{"timingdate_startdate":"2026-01-01"},"classWaterBean":{"status":3,"operdate":""},"buildBean":{"name":"博学楼"},"isSupportAppeal":"1"}]}}"#.utf8))
        let record = try XCTUnwrap(page.records.first)
        XCTAssertEqual(record.classDate, "2026-10-23")
        XCTAssertEqual(record.section, "第3-4节")
        XCTAssertEqual(record.room, "博学楼")
        XCTAssertEqual(record.statusText, "缺勤")
        XCTAssertTrue(record.canAppeal)
        XCTAssertEqual(record.punchTime, "")
    }

    func testAppealQueryAcceptsNumericClassNumbersAndKeepsLeadingZeros() throws {
        let raw = Data(#"""
        {"code":200,"data":{"list":[
            {"accountBean":{"jtNo":"3-5","checkdate":"2026-10-26"},"stuClassBean":{"classNo":9123456789}},
            {"accountBean":{"jtNo":2},"classWaterBean":{"operdate":"2026-10-27 08:15:00"},"stuClassBean":{"classNo":"0012"}}
        ]}}
        """#.utf8)
        let records = try AttendanceContract.parsePage(raw).records
        let queries = try records.map { record in
            try JSONDecoder().decode([String: String].self, from: AttendanceContract.appealRequest(for: record))
        }
        XCTAssertEqual(queries, [
            ["classNo": "9123456789", "jc": "3-5", "sDate": "2026-10-26"],
            ["classNo": "0012", "jc": "2", "sDate": "2026-10-27"]
        ])
    }

    func testAppealQueryRejectsIncompleteCoordinatesAndSemesterTemplate() throws {
        let raw = Data(#"""
        {"code":200,"data":{"list":[
            {"accountBean":{"jtNo":"1-2"},"accountDetailEntity":{"timingdate_startdate":"2026-01-01"},"stuClassBean":{"classNo":12}},
            {"accountBean":{"jtNo":"1-2","checkdate":"2026-10-26"},"stuClassBean":{"classNo":false}},
            {"accountBean":{"jtNo":null,"checkdate":"2026-10-26"},"stuClassBean":{"classNo":"0012"}}
        ]}}
        """#.utf8)
        let records = try AttendanceContract.parsePage(raw).records
        XCTAssertEqual(records.count, 3)
        for record in records {
            XCTAssertFalse(record.hasAppealCoordinates)
            XCTAssertThrowsError(try AttendanceContract.appealRequest(for: record))
        }
    }

    func testPortalRejectsExternalRedirectBeforeSendingSchoolCookies() throws {
        let base = URL(string: "https://adwmh.ahu.edu.cn/commapp/myapp")!
        for raw in ["https://one.ahu.edu.cn.attacker.test/cas", "https://one.ahu.edu.cn:8443/cas", "https://user@one.ahu.edu.cn/cas", "file:///tmp/private"] {
            XCTAssertThrowsError(try AttendanceContract.portalURL(raw, relativeTo: base))
        }
        XCTAssertNil(AttendanceContract.token(in: URL(string: "https://attacker.test/?token=must-not-use")!))
    }

    func testSchoolSSOParsesScriptCallbackAndRenewsRejectedAttendanceTokenOnce() async throws {
        for rejection in [401, 403, 200] {
            AttendanceFixtureProtocol.reset(rejection: rejection)
            let configuration = URLSessionConfiguration.ephemeral
            configuration.protocolClasses = [AttendanceFixtureProtocol.self]
            let api = AttendanceAPIStub()
            let remote = OfficialAttendanceRemote(api: api, session: URLSession(configuration: configuration))
            let page = try await remote.page(status: 3, page: 2)
            XCTAssertEqual(page.totalCount, 0)
            let calls = await api.appsCount()
            XCTAssertEqual(calls, 4)
            XCTAssertEqual(AttendanceFixtureProtocol.pageRequests, 2)
            XCTAssertTrue(AttendanceFixtureProtocol.validRequest)
        }
    }

    func testAttendanceAppealSubmitAndRevokeContracts() throws {
        let page = try AttendanceContract.parsePage(Data(#"{"code":200,"data":{"totalCount":1,"list":[{"subjectBean":{"sName":"大学英语"},"accountBean":{"bh":"REC-1","jtNo":"3-4","checkdate":"2026-10-23"},"stuClassBean":{"classNo":"C1"},"classWaterBean":{"status":3},"isSupportAppeal":"1","notSupportAppealReason":"请于7日内申诉"}]}}"#.utf8))
        let record = try XCTUnwrap(page.records.first)
        XCTAssertEqual(record.recordId, "REC-1")
        XCTAssertEqual(record.appealDeadline, "请于7日内申诉")

        let submitData = try AttendanceContract.submitAppealPayload(for: record, targetStatus: 1, remark: "  已到课  ")
        let submitJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: submitData) as? [String: Any])
        XCTAssertEqual(submitJSON["jc"] as? String, "3-4")
        XCTAssertEqual(submitJSON["classNo"] as? String, "C1")
        XCTAssertEqual(submitJSON["sDate"] as? String, "2026-10-23")
        XCTAssertEqual(submitJSON["status"] as? Int, 3)
        XCTAssertEqual(submitJSON["aStatus"] as? Int, 1)
        XCTAssertEqual(submitJSON["remark"] as? String, "已到课")

        XCTAssertThrowsError(try AttendanceContract.submitAppealPayload(for: record, targetStatus: 9, remark: "ok"))
        XCTAssertThrowsError(try AttendanceContract.submitAppealPayload(for: record, targetStatus: 1, remark: "   "))
        XCTAssertThrowsError(try AttendanceContract.submitAppealPayload(for: record, targetStatus: 1, remark: String(repeating: "a", count: 101)))

        let revokeData = try AttendanceContract.revokeAppealPayload(bh: " BH-100 ")
        let revokeJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: revokeData) as? [String: String])
        XCTAssertEqual(revokeJSON["bh"], "BH-100")
        XCTAssertThrowsError(try AttendanceContract.revokeAppealPayload(bh: "  "))

        XCTAssertNoThrow(try AttendanceContract.validateMutationResponse(Data(#"{"code":200}"#.utf8), fallbackMessage: "fail"))
        XCTAssertNoThrow(try AttendanceContract.validateMutationResponse(Data(#"{"code":302}"#.utf8), fallbackMessage: "fail"))
        XCTAssertThrowsError(try AttendanceContract.validateMutationResponse(Data(#"{"code":500,"msg":"已过申诉期"}"#.utf8), fallbackMessage: "fail")) { error in
            XCTAssertEqual(error.localizedDescription, "已过申诉期")
        }

        let appeals = try AttendanceContract.appeals(Data(#"{"code":200,"data":[{"bh":"BH-1","flag":"0","aStatus":"1","status":"3","remark":"补签","auditUser":"王老师","applyDate":"2026-10-26"}]}"#.utf8))
        let appeal = try XCTUnwrap(appeals.first)
        XCTAssertEqual(appeal.bh, "BH-1")
        XCTAssertTrue(appeal.pending)
        XCTAssertEqual(appeal.result, "未审核")
        XCTAssertEqual(appeal.auditUser, "王老师")
    }

    func testAttendanceWriteOperationsNeverAutoReplay() async throws {
        AttendanceFixtureProtocol.reset(rejection: 401)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [AttendanceFixtureProtocol.self]
        let api = AttendanceAPIStub()
        let remote = OfficialAttendanceRemote(api: api, session: URLSession(configuration: configuration))
        let record = AttendanceRecord(
            courseName: "大学英语", courseCode: "DEMO002", teacher: "教师", room: "B202", building: "博学楼",
            section: "第3-4节", classDate: "2026-10-23", startTime: "10:15", endTime: "11:50", punchTime: "",
            status: 3, canAppeal: true, periodCode: "3-4", classNo: "DEMO002"
        )
        do {
            try await remote.submitAppeal(for: record, targetStatus: 1, remark: "已到课")
            XCTFail("Expected expired session error")
        } catch {
            XCTAssertEqual(error.localizedDescription, "考勤登录已过期，请重新提交")
        }
        XCTAssertEqual(AttendanceFixtureProtocol.writeRequests, 1)

        AttendanceFixtureProtocol.reset(rejection: 401)
        do {
            try await remote.revokeAppeal(bh: "BH-1")
            XCTFail("Expected expired session error")
        } catch {
            XCTAssertEqual(error.localizedDescription, "考勤登录已过期，请重新提交")
        }
        XCTAssertEqual(AttendanceFixtureProtocol.writeRequests, 1)
    }

    @MainActor
    func testAttendanceViewModelSubmitAndRevokeDemoFlow() async throws {
        let vm = AttendanceViewModel(remote: AttendanceRemoteStub())
        let record = try XCTUnwrap(AttendanceViewModel.demo.last)
        let initial = try await vm.appeals(for: record, demo: true)
        XCTAssertEqual(initial.count, 1)

        try await vm.submitAppeal(for: record, targetStatus: 1, remark: "已签到但系统漏记", demo: true)
        let afterSubmit = try await vm.appeals(for: record, demo: true)
        XCTAssertEqual(afterSubmit.count, 2)
        let created = try XCTUnwrap(afterSubmit.first)
        XCTAssertTrue(created.pending)
        XCTAssertEqual(created.reason, "已签到但系统漏记")

        try await vm.revokeAppeal(created, for: record, demo: true)
        let afterRevoke = try await vm.appeals(for: record, demo: true)
        XCTAssertEqual(afterRevoke.count, 1)
        XCTAssertEqual(afterRevoke.first?.bh, AttendanceAppeal.example.bh)
    }
}

private struct AttendanceRemoteStub: AttendanceRemote {
    func page(status: Int, page: Int) async throws -> AttendancePage {
        AttendancePage(totalCount: 0, records: [])
    }
}

private actor AttendanceAPIStub: CampusCoreAPI {
    private var count = 0
    func initialize(cookiesJSON: String) {}
    func dumpCookies() -> String { "[]" }
    func cookiesFlat() -> String { count += 1; return "[]" }
    func appsCount() -> Int { count }
    func persistSessionCookies() {}
    func schedule() -> [Course] { [] }
    func currentWeek() -> Int { 1 }
    func exams() -> [CampusExam] { [] }
    func grades() -> CampusGradeReport { .init(grades: [], gradePointAverage: nil, rank: nil, studentProfiles: []) }
    func cardBalance() -> Double { 0 }
    func cardQRCode() -> String { "" }
}

private final class AttendanceFixtureProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var count = 0
    nonisolated(unsafe) private static var writes = 0
    nonisolated(unsafe) private static var valid = true
    nonisolated(unsafe) private static var rejectionStatus = 401
    static func reset(rejection: Int) {
        lock.withLock { count = 0; writes = 0; valid = true; rejectionStatus = rejection }
    }
    static var pageRequests: Int { lock.withLock { count } }
    static var writeRequests: Int { lock.withLock { writes } }
    static var validRequest: Bool { lock.withLock { valid } }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let url = request.url!
        var status = 200
        let body: String
        if url.path == "/commapp/myapp" {
            body = #"{"code":10000,"object":[{"items":[{"id":2035,"lk":"http://one.ahu.edu.cn/oauth"}]}]}"#
        } else if url.path == "/oauth" {
            body = #"<script>location.href='https://kqcard.ahu.edu.cn/#/login?token=fixture-jwt';</script>"#
        } else if url.path.hasSuffix("/classWaterDissent") || url.path.hasSuffix("/deleteByBh") {
            Self.lock.withLock { Self.writes += 1 }
            status = Self.lock.withLock { Self.rejectionStatus }
            body = #"{"code":"401"}"#
        } else {
            let index = Self.lock.withLock { () -> Int in
                Self.count += 1
                let payload = request.httpBody ?? Self.body(request)
                let object = (try? JSONSerialization.jsonObject(with: payload)) as? [String: Any]
                Self.valid = Self.valid && request.httpMethod == "POST"
                    && request.value(forHTTPHeaderField: "synjones-auth") == "bearer fixture-jwt"
                    && object?["current"] as? Int == 2
                    && (object?["classWaterBean"] as? [String: Int])?["status"] == 3
                return Self.count
            }
            status = index == 1 ? Self.lock.withLock { Self.rejectionStatus } : 200
            body = index == 1 ? #"{"code":"401"}"# : #"{"code":200,"data":{"totalCount":0,"list":[]}}"#
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: [:])!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8)); client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
    private static func body(_ request: URLRequest) -> Data {
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open(); defer { stream.close() }
        var data = Data(), buffer = [UInt8](repeating: 0, count: 4096)
        while true { let n = stream.read(&buffer, maxLength: buffer.count); if n <= 0 { return data }; data.append(contentsOf: buffer[..<n]) }
    }
}
