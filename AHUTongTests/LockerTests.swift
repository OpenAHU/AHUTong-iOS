import XCTest
@testable import AHUTong

final class LockerTests: XCTestCase {
    private actor MockLockerTransport: NetworkTransport {
        struct RecordedRequest: Sendable {
            let method: String
            let url: URL
            let headers: [String: String]
            let body: String
        }
        var recorded: [RecordedRequest] = []
        private var handler: @Sendable (URLRequest) throws -> (Data, HTTPURLResponse)

        init(_ handler: @escaping @Sendable (URLRequest) throws -> (Data, HTTPURLResponse)) {
            self.handler = handler
        }

        func setHandler(_ handler: @escaping @Sendable (URLRequest) throws -> (Data, HTTPURLResponse)) {
            self.handler = handler
        }

        func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            let body = request.httpBody.map { String(decoding: $0, as: UTF8.self) } ?? ""
            recorded.append(RecordedRequest(
                method: request.httpMethod ?? "GET",
                url: request.url!,
                headers: request.allHTTPHeaderFields ?? [:],
                body: body
            ))
            return try handler(request)
        }

        func requests() -> [RecordedRequest] { recorded }
        func reset() { recorded.removeAll() }
    }

    private static func makeResponse(_ url: URL, status: Int = 200, body: String) -> (Data, HTTPURLResponse) {
        (Data(body.utf8), HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }

    func testLockerSelfIdAndFeedbackQrValidation() {
        XCTAssertTrue(LockerProtocol.isValidSelfId("123456789012345"))
        XCTAssertTrue(LockerProtocol.isValidSelfId(" 123456789012345 "))
        XCTAssertFalse(LockerProtocol.isValidSelfId("12345678901234"))
        XCTAssertFalse(LockerProtocol.isValidSelfId("12345678901234a"))
        XCTAssertFalse(LockerProtocol.requiresUpgrade(minClientVersion: 305015))
        XCTAssertTrue(LockerProtocol.requiresUpgrade(minClientVersion: 305016))

        XCTAssertEqual(
            LockerProtocol.extractFeedbackSn("https://third.dhyct.com/wxapp/device/qucan/device?sn=852262464566"),
            "852262464566"
        )
        XCTAssertEqual(
            LockerProtocol.extractFeedbackSn("https://third.dhyct.com/wxapp/prod/device/?sn=AB_123456"),
            "AB_123456"
        )
        XCTAssertNil(LockerProtocol.extractFeedbackSn("http://third.dhyct.com/wxapp/prod/device?sn=852262464566"))
        XCTAssertNil(LockerProtocol.extractFeedbackSn("https://evil.example/wxapp/prod/device?sn=852262464566"))
        XCTAssertNil(LockerProtocol.extractFeedbackSn("https://third.dhyct.com:8443/wxapp/prod/device?sn=852262464566"))
        XCTAssertNil(LockerProtocol.extractFeedbackSn("https://user@third.dhyct.com/wxapp/prod/device?sn=852262464566"))
        XCTAssertNil(LockerProtocol.extractFeedbackSn("https://third.dhyct.com/wxapp/other?sn=852262464566"))
        XCTAssertNil(LockerProtocol.extractFeedbackSn("https://third.dhyct.com/wxapp/prod/device?sn=abcdef"))
    }

    func testLockerCampusTreeAndDefaultSelection() {
        let cabinets = [
            LockerCabinet(sn: "300001", deviceGroupSn: "300001", name: "北门", group: "北门", campus: "未知校区"),
            LockerCabinet(sn: "200001", deviceGroupSn: "200001", name: "龙河东门", group: "东门", campus: "龙河"),
            LockerCabinet(sn: "100002", deviceGroupSn: "100002", name: "榴园2号", group: "榴园", campus: "磬苑", cabinetNo: "2"),
            LockerCabinet(sn: "100010", deviceGroupSn: "100010", name: "榴园10号", group: "榴园", campus: "磬苑", cabinetNo: "10"),
            LockerCabinet(sn: "100001", deviceGroupSn: "100001", name: "榴园1号", group: "榴园", campus: "磬苑", cabinetNo: "1")
        ]
        let tree = LockerProtocol.buildCampusTree(cabinets: cabinets)
        XCTAssertEqual(tree.map(\.campus), ["磬苑", "龙河", "未知校区"])
        XCTAssertEqual(tree[0].sites[0].cabinets.map(\.sn), ["100001", "100002", "100010"])

        let multiCatalog = LockerCatalog(enabled: true, multiCabinetEnabled: true, cabinets: cabinets)
        let multiSel = LockerProtocol.defaultSelection(catalog: multiCatalog)
        XCTAssertEqual(multiSel, .group("磬苑\n榴园"))
        XCTAssertEqual(LockerProtocol.selectionLabel(selection: multiSel, catalog: multiCatalog), "榴园（3台柜机同查）")
        XCTAssertEqual(LockerProtocol.targetCabinets(selection: multiSel, catalog: multiCatalog).count, 3)

        let singleCatalog = LockerCatalog(enabled: true, multiCabinetEnabled: false, cabinets: cabinets)
        let singleSel = LockerProtocol.defaultSelection(catalog: singleCatalog)
        XCTAssertEqual(singleSel, .cabinet("100001"))
        XCTAssertEqual(LockerProtocol.selectionLabel(selection: singleSel, catalog: singleCatalog), "榴园1号")
    }

    func testLockerQueryAndBackupDecisions() {
        let cabA = LockerCabinet(sn: "111111", deviceGroupSn: "G1", name: "榴园1号", group: "榴园", setThreeDigit: 4, campus: "磬苑")
        let cabB = LockerCabinet(sn: "222222", deviceGroupSn: "G2", name: "榴园2号", group: "榴园", setThreeDigit: 5, campus: "磬苑")
        let mismatch = LockerOrder(
            cabinetSn: "111111", cabinetGroupSn: "WRONG", cabinetLabel: "榴园1号", backupDigits: 4,
            showCellSnType: 1, deviceBoxId: "1", deviceOrderId: "10", cellSn: "A1", deviceName: "D",
            boxCode: "B", userMobile: "1380000", mustBackup: false, needPay: false
        )
        let order1 = LockerOrder(
            cabinetSn: "111111", cabinetGroupSn: "G1", cabinetLabel: "榴园1号", backupDigits: 4,
            showCellSnType: 1, deviceBoxId: "11", deviceOrderId: "100", cellSn: "A12", deviceName: "柜",
            boxCode: "01", userMobile: "1380000", mustBackup: false, needPay: false
        )
        let order2 = LockerOrder(
            cabinetSn: "222222", cabinetGroupSn: "G2", cabinetLabel: "榴园2号", backupDigits: 5,
            showCellSnType: 0, deviceBoxId: "22", deviceOrderId: "200", cellSn: "A99", deviceName: "二号",
            boxCode: "08", userMobile: "1380000", mustBackup: false, needPay: false
        )
        let unpaid = LockerOrder(
            cabinetSn: "111111", cabinetGroupSn: "G1", cabinetLabel: "榴园1号", backupDigits: 4,
            showCellSnType: 1, deviceBoxId: "33", deviceOrderId: "300", cellSn: "C3", deviceName: "D",
            boxCode: "B", userMobile: "1390000", mustBackup: false, needPay: true
        )

        XCTAssertEqual(LockerProtocol.cellLabel(for: order1), "A12")
        XCTAssertEqual(LockerProtocol.cellLabel(for: order2), "二号08")
        XCTAssertEqual(
            LockerProtocol.decideQuery(results: [LockerCabinetQueryResult(cabinet: cabA, ok: true, orders: [mismatch])]),
            .empty(anyNetworkError: false, triedCount: 1, groupMode: false)
        )
        XCTAssertEqual(
            LockerProtocol.decideQuery(results: [LockerCabinetQueryResult(cabinet: cabA, ok: true, orders: [unpaid])]),
            .needPay
        )
        XCTAssertEqual(
            LockerProtocol.decideQuery(results: [LockerCabinetQueryResult(cabinet: cabA, ok: true, orders: [order1, order1])]),
            .confirm(order1)
        )
        XCTAssertEqual(
            LockerProtocol.decideQuery(results: [
                LockerCabinetQueryResult(cabinet: cabA, ok: true, orders: [order1]),
                LockerCabinetQueryResult(cabinet: cabB, ok: true, orders: [order2])
            ]),
            .needBackup(orders: [order1, order2], digits: 5)
        )
        XCTAssertEqual(LockerProtocol.decideBackup(orders: [order1, order2], backupCode: "9999"), .none)
        XCTAssertEqual(LockerProtocol.decideBackup(orders: [order1, order2], backupCode: "1380"), .choose([order1, order2]))
        let uniqueOrder = LockerOrder(
            cabinetSn: "222222", cabinetGroupSn: "G2", cabinetLabel: "榴园2号", backupDigits: 4,
            showCellSnType: 1, deviceBoxId: "23", deviceOrderId: "201", cellSn: "B2", deviceName: "D",
            boxCode: "B", userMobile: "1891234", mustBackup: false, needPay: false
        )
        XCTAssertEqual(LockerProtocol.decideBackup(orders: [order1, uniqueOrder], backupCode: "1891"), .confirm(uniqueOrder))
    }

    func testLockerServiceProtocolAndNoRetryOnCodeTake() async throws {
        let suite = "locker-test-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = InMemorySecureStore()
        let bigOrderId = "90071992547409931"
        let bigBoxId = "90071992547409925"
        let transport = MockLockerTransport { req in
            let url = req.url!
            switch url.path {
            case "/locker/v1/id":
                return Self.makeResponse(url, status: 503, body: #"{"ok":false,"error":"upgrade_required"}"#)
            case "/device/biz/api/v1/Device/PreCodeTake":
                let body = "{\"code\":200,\"data\":[{\"DeviceGroupSN\":\"G1\",\"FK_DeviceBoxId\":\(bigBoxId),\"PK_DeviceOrderId\":\(bigOrderId),\"CellSn\":\"A12\",\"DeviceName\":\"榴园1号\",\"DeviceBoxCode\":\"12\",\"UserMobile\":\"1380000\",\"MustBackupCode\":false,\"NeedPay\":false}]}"
                return Self.makeResponse(url, body: body)
            case "/device/biz/api/v1/Device/CodeTake":
                return Self.makeResponse(url, status: 500, body: "server error")
            default:
                return Self.makeResponse(url, body: "{}")
            }
        }
        let service = LockerService(transport: transport, defaults: defaults, secureStore: store)

        do {
            _ = try await service.fetchServiceId(mode: .cloud, studentId: "E123")
            XCTFail("Expected upgradeRequired")
        } catch let error as LockerError {
            XCTAssertEqual(error, .upgradeRequired)
        }
        let idReq = await transport.requests().first
        XCTAssertEqual(idReq?.headers["X-Client-Version"], String(LockerProtocol.protocolClientVersion))
        XCTAssertEqual(idReq?.headers["Cache-Control"], "no-store")

        let cab = LockerCabinet(sn: "852262464566", deviceGroupSn: "G1", name: "榴园1号", group: "榴园", campus: "磬苑")
        let results = await service.queryOnCabinets(cabinets: [cab], mealCode: "1234", serviceId: "123456789012345")
        let parsedOrder = try XCTUnwrap(results.first?.orders.first)
        XCTAssertEqual(parsedOrder.deviceBoxId, bigBoxId)
        XCTAssertEqual(parsedOrder.deviceOrderId, bigOrderId)

        await transport.reset()
        let outcome = try await service.codeTake(
            order: parsedOrder,
            mealCode: "1234",
            serviceId: "123456789012345",
            repeatOpen: true,
            mid: "90071992547409999"
        )
        XCTAssertFalse(outcome.isOpen)
        let codeTakeReqs = await transport.requests()
        XCTAssertEqual(codeTakeReqs.count, 1)
        XCTAssertTrue(codeTakeReqs[0].body.contains("\"DeviceOrderId\":\(bigOrderId)"))
        XCTAssertTrue(codeTakeReqs[0].body.contains("\"DeviceBoxId\":\(bigBoxId)"))
        XCTAssertTrue(codeTakeReqs[0].body.contains("\"RepeatOpen\":true"))
        XCTAssertTrue(codeTakeReqs[0].body.contains("\"Mid\":90071992547409999"))
    }

    @MainActor
    func testLockerOpenReportQueueAndPrivacyIsolation() async throws {
        let suite = "locker-queue-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = InMemorySecureStore()
        let transport = MockLockerTransport { req in
            Self.makeResponse(req.url!, status: 404, body: "{}")
        }
        let service = LockerService(transport: transport, defaults: defaults, secureStore: store)
        let order = LockerOrder(
            cabinetSn: "852262464566", cabinetGroupSn: "G1", cabinetLabel: "榴园1号", backupDigits: 4,
            showCellSnType: 1, deviceBoxId: "11", deviceOrderId: "22", cellSn: "A12", deviceName: "榴园1号",
            boxCode: "12", userMobile: "13800001234", mustBackup: false, needPay: false
        )
        let report = LockerProtocol.buildOpenReport(
            studentId: "E20260001", order: order, opened: true, orderId: "ORD1", mid: "MID1", timestampMs: 1_700_000_000_000
        )
        service.enqueueOpenReport(report)
        await service.flushOpenReports()
        let firstReqs = await transport.requests()
        XCTAssertEqual(firstReqs.count, 1)
        XCTAssertTrue(firstReqs[0].body.contains("E20260001"))
        XCTAssertFalse(firstReqs[0].body.contains("13800001234"))

        // 404 retains queue for retry; 200 clears it.
        await transport.reset()
        await transport.setHandler { req in
            Self.makeResponse(req.url!, status: 200, body: "{}")
        }
        await service.flushOpenReports()
        let retryReqs = await transport.requests()
        XCTAssertEqual(retryReqs.count, 1)
        await transport.reset()
        await service.flushOpenReports()
        let afterClearReqs = await transport.requests()
        XCTAssertEqual(afterClearReqs.count, 0)

        // Self ID stays isolated in SecureStore, not UserDefaults.
        try await service.saveSelfServiceId("123456789012345", studentId: "E20260001")
        let loaded = try await service.fetchServiceId(mode: .selfMode, studentId: "E20260001")
        XCTAssertEqual(loaded, "123456789012345")
        XCTAssertFalse(defaults.dictionaryRepresentation().values.contains { String(describing: $0).contains("123456789012345") })
        AppDataCleaner.clearPreferences(defaults, fullReset: true)
        XCTAssertNil(defaults.object(forKey: "locker.pending-reports.v1"))
    }

    @MainActor
    func testLockerViewModelIdentityAndConsentFlow() async throws {
        let suite = "locker-vm-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = InMemorySecureStore()
        let transport = MockLockerTransport { req in
            let url = req.url!
            switch url.path {
            case "/locker/v1/config":
                return Self.makeResponse(url, body: #"{"enabled":true,"multiCabinetEnabled":true,"minClientVersion":305015,"cabinets":[{"sn":"852262464566","deviceGroupSn":"852262464566","name":"榴园1号","campus":"磬苑","cabinetNo":"1","group":"榴园"}]}"#)
            case "/locker/v1/id":
                return Self.makeResponse(url, body: #"{"enabled":true,"thirdUserId":"999999999999999"}"#)
            case "/device/biz/api/v1/Device/PreCodeTake":
                return Self.makeResponse(url, body: #"{"code":200,"data":[{"DeviceGroupSN":"852262464566","FK_DeviceBoxId":"11","PK_DeviceOrderId":"22","CellSn":"A12","DeviceName":"榴园1号","DeviceBoxCode":"12","UserMobile":"1380000","MustBackupCode":false,"NeedPay":false}]}"#)
            case "/device/biz/api/v1/Device/CodeTake":
                return Self.makeResponse(url, body: #"{"code":200,"data":{"IsOpen":true,"Mid":"MID99","OrderId":"ORD99","msg":"ok"}}"#)
            default:
                return Self.makeResponse(url, body: "{}")
            }
        }
        let service = LockerService(transport: transport, defaults: defaults, secureStore: store)
        let vm = LockerViewModel(studentId: "E20260001", demo: false, service: service)

        // First use defaults to SELF until privacy consent is accepted.
        XCTAssertEqual(vm.identityMode, LockerIdentityMode.selfMode)
        XCTAssertFalse(vm.privacyAccepted)

        vm.selectIdentityMode(.cloud)
        XCTAssertTrue(vm.showPrivacyDialog)
        XCTAssertEqual(vm.identityMode, LockerIdentityMode.selfMode)

        vm.declinePrivacy()
        XCTAssertFalse(vm.showPrivacyDialog)
        XCTAssertEqual(vm.identityMode, LockerIdentityMode.selfMode)

        vm.selectIdentityMode(.cloud)
        vm.acceptPrivacy()
        XCTAssertTrue(vm.privacyAccepted)
        XCTAssertEqual(vm.identityMode, LockerIdentityMode.cloud)

        // Ensure cloud thirdUserId is never persisted to UserDefaults.
        await vm.startIfNeeded()
        vm.code = "1234"
        vm.startOpen()
        for _ in 0..<20 where vm.step == .none {
            try await Task.sleep(for: .milliseconds(20))
        }
        guard case .confirmOpen = vm.step else {
            return XCTFail("Expected confirmOpen step, got \(vm.step) / \(vm.statusText)")
        }
        vm.confirmOpenDoor()
        for _ in 0..<20 where vm.lastOpened == nil {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(vm.lastOpened?.mid, "MID99")
        XCTAssertFalse(defaults.dictionaryRepresentation().values.contains { String(describing: $0).contains("999999999999999") })
    }
}
