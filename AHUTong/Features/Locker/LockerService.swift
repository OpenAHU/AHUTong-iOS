import Foundation

enum LockerError: LocalizedError, Equatable, Sendable {
    case disabled
    case upgradeRequired
    case selfIdMissing
    case invalidResponse(String)
    case server(String)

    var errorDescription: String? {
        switch self {
        case .disabled: "外卖取餐服务暂停使用"
        case .upgradeRequired: "请升级到最新版本后使用"
        case .selfIdMissing: "请先填写自己的微信取餐号"
        case let .invalidResponse(message): message
        case let .server(message): message
        }
    }
}

struct LockerCodeTakeOutcome: Equatable, Sendable {
    let isOpen: Bool
    let mid: String
    let orderId: String
    let message: String
}

protocol LockerServiceProtocol: Sendable {
    func cachedCatalog() -> LockerCatalog?
    func fetchCatalog() async throws -> LockerCatalog
    func submitCabinet(input: String) async -> Result<String, Error>
    func fetchServiceId(mode: LockerIdentityMode, studentId: String) async throws -> String
    func queryOnCabinets(cabinets: [LockerCabinet], mealCode: String, serviceId: String) async -> [LockerCabinetQueryResult]
    func codeTake(order: LockerOrder, mealCode: String, serviceId: String, repeatOpen: Bool, mid: String) async throws -> LockerCodeTakeOutcome
    func reportOpenResult(order: LockerOrder, mid: String, orderId: String, opened: Bool) async
    func loadSelection() -> LockerSelection?
    func saveSelection(_ selection: LockerSelection)
    func loadIdentityMode() -> LockerIdentityMode
    func saveIdentityMode(_ mode: LockerIdentityMode)
    func privacyConsentVersion() -> Int
    func acceptPrivacy(version: Int)
    func hasSelfServiceId(studentId: String) async -> Bool
    func saveSelfServiceId(_ raw: String, studentId: String) async throws
    func enqueueOpenReport(_ report: LockerOpenReport)
    func flushOpenReports() async
}

/// Isolated locker network & local store. Never carries campus cookies or
/// enters diagnostic network body capture. Cloud thirdUserId is strictly transient.
final class LockerService: LockerServiceProtocol, @unchecked Sendable {
    static let configBase = URL(string: "https://inchangejiang.cn/locker/v1")!
    static let vendorBase = URL(string: "https://api.dhyct.com/device/biz/api/v1")!

    private enum Keys {
        static let catalog = "locker.catalog.v1"
        static let selectionKind = "locker.selection.kind.v1"
        static let selectionValue = "locker.selection.value.v1"
        static let identityMode = "locker.identity-mode.v1"
        static let privacyConsentVersion = "locker.privacy-consent-version.v1"
        static let pendingReports = "locker.pending-reports.v1"
        static let selfIdPrefix = "locker.self-id."
    }

    private let transport: any NetworkTransport
    private let defaults: UserDefaults
    private let secureStore: any SecureStore
    private let clientVersion: Int
    private let lock = NSLock()

    init(
        transport: (any NetworkTransport)? = nil,
        defaults: UserDefaults = AppRuntime.sessionDefaults,
        secureStore: any SecureStore = KeychainSecureStore(),
        clientVersion: Int = LockerProtocol.protocolClientVersion
    ) {
        if let transport {
            self.transport = transport
        } else {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.httpCookieStorage = nil
            configuration.httpShouldSetCookies = false
            configuration.urlCredentialStorage = nil
            configuration.urlCache = nil
            configuration.timeoutIntervalForRequest = 12
            configuration.timeoutIntervalForResource = 18
            self.transport = SessionNetworkTransport(session: URLSession(configuration: configuration))
        }
        self.defaults = defaults
        self.secureStore = secureStore
        self.clientVersion = clientVersion
    }

    func cachedCatalog() -> LockerCatalog? {
        guard let data = defaults.data(forKey: Keys.catalog) else { return nil }
        return try? Self.parseCatalog(data)
    }

    func fetchCatalog() async throws -> LockerCatalog {
        var request = URLRequest(url: Self.configBase.appending(path: "config"))
        request.httpMethod = "GET"
        request.httpShouldHandleCookies = false
        request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        request.setValue(String(clientVersion), forHTTPHeaderField: "X-Client-Version")
        do {
            let (data, response) = try await transport.data(for: request)
            guard (200..<300).contains(response.statusCode) else {
                throw LockerError.server("HTTP \(response.statusCode)")
            }
            let parsed = try Self.parseCatalog(data)
            defaults.set(data, forKey: Keys.catalog)
            return parsed
        } catch {
            if let cached = cachedCatalog() { return cached }
            throw error
        }
    }

    func submitCabinet(input: String) async -> Result<String, Error> {
        do {
            var request = URLRequest(url: Self.configBase.appending(path: "submit"))
            request.httpMethod = "POST"
            request.httpShouldHandleCookies = false
            request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
            request.setValue(String(clientVersion), forHTTPHeaderField: "X-Client-Version")
            request.httpBody = try JSONSerialization.data(withJSONObject: ["input": input.trimmingCharacters(in: .whitespacesAndNewlines)])
            let (data, response) = try await transport.data(for: request)
            guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return .failure(LockerError.invalidResponse("响应异常 HTTP \(response.statusCode)"))
            }
            guard (200..<300).contains(response.statusCode), (json["ok"] as? Bool) == true else {
                let message = Self.nonEmptyString(json["message"]) ?? "提交失败，请稍后重试"
                return .failure(LockerError.server(message))
            }
            let message = switch Self.nonEmptyString(json["status"]) {
            case "exists": "该柜机已在列表中"
            case "pending": "反馈已提交，审核通过后将自动加入柜机列表"
            case "rejected": "该柜机未通过审核"
            default: "已收到"
            }
            return .success(message)
        } catch {
            return .failure(error)
        }
    }

    func fetchServiceId(mode: LockerIdentityMode, studentId: String) async throws -> String {
        if mode == .selfMode {
            guard let stored = try await loadSelfServiceId(studentId: studentId),
                  LockerProtocol.isValidSelfId(stored) else {
                throw LockerError.selfIdMissing
            }
            return stored
        }
        var request = URLRequest(url: Self.configBase.appending(path: "id"))
        request.httpMethod = "GET"
        request.httpShouldHandleCookies = false
        request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        request.setValue("no-cache", forHTTPHeaderField: "Pragma")
        request.setValue(String(clientVersion), forHTTPHeaderField: "X-Client-Version")
        let (data, response) = try await transport.data(for: request)
        if response.statusCode == 503 {
            let text = String(decoding: data, as: UTF8.self)
            if text.contains("upgrade_required") { throw LockerError.upgradeRequired }
            throw LockerError.disabled
        }
        guard (200..<300).contains(response.statusCode) else {
            throw LockerError.server("取号失败 HTTP \(response.statusCode)")
        }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw LockerError.invalidResponse("取号响应异常")
        }
        let enabled = (json["enabled"] as? Bool) ?? false
        let thirdUserId = Self.stringValue(json["thirdUserId"])
        guard enabled, !thirdUserId.isEmpty else {
            throw LockerError.disabled
        }
        return thirdUserId
    }

    func queryOnCabinets(cabinets: [LockerCabinet], mealCode: String, serviceId: String) async -> [LockerCabinetQueryResult] {
        await withTaskGroup(of: (Int, LockerCabinetQueryResult).self) { group in
            for (index, cabinet) in cabinets.enumerated() {
                group.addTask { [self] in
                    (index, await self.queryOne(cabinet: cabinet, mealCode: mealCode, serviceId: serviceId))
                }
            }
            var ordered = Array<LockerCabinetQueryResult?>(repeating: nil, count: cabinets.count)
            for await (index, result) in group {
                ordered[index] = result
            }
            return ordered.compactMap { $0 }
        }
    }

    private func queryOne(cabinet: LockerCabinet, mealCode: String, serviceId: String) async -> LockerCabinetQueryResult {
        do {
            let body = Self.jsonObjectString([
                ("DeviceSN", .string(cabinet.sn)),
                ("MealCode", .string(mealCode)),
                ("ThirdUserId", .string(serviceId))
            ])
            let (code, json) = await postVendor(path: "Device/PreCodeTake", body: body)
            guard (json["code"] as? Int) == 200 || Self.stringValue(json["code"]) == "200" else {
                _ = code
                return LockerCabinetQueryResult(cabinet: cabinet, ok: false)
            }
            let rawItems = json["data"] as? [[String: Any]] ?? []
            let orders: [LockerOrder] = rawItems.compactMap { item in
                let boxId = Self.exactString(item["FK_DeviceBoxId"])
                let orderId = Self.exactString(item["PK_DeviceOrderId"])
                guard !boxId.isEmpty, !orderId.isEmpty else { return nil }
                return LockerOrder(
                    cabinetSn: cabinet.sn,
                    cabinetGroupSn: Self.stringValue(item["DeviceGroupSN"]),
                    cabinetLabel: cabinet.name,
                    backupDigits: cabinet.setThreeDigit,
                    showCellSnType: cabinet.showCellSnType,
                    deviceBoxId: boxId,
                    deviceOrderId: orderId,
                    cellSn: Self.stringValue(item["CellSn"]),
                    deviceName: Self.stringValue(item["DeviceName"]),
                    boxCode: Self.stringValue(item["DeviceBoxCode"]),
                    userMobile: Self.stringValue(item["UserMobile"]),
                    mustBackup: Self.boolValue(item["MustBackupCode"]),
                    needPay: Self.boolValue(item["NeedPay"])
                )
            }
            return LockerCabinetQueryResult(cabinet: cabinet, ok: true, orders: orders)
        }
    }

    /// Write operation: NEVER auto-retry.
    func codeTake(
        order: LockerOrder,
        mealCode: String,
        serviceId: String,
        repeatOpen: Bool = false,
        mid: String = ""
    ) async throws -> LockerCodeTakeOutcome {
        var fields: [(String, RawJSONValue)] = [
            ("ThirdUserId", .string(serviceId)),
            ("RepeatOpen", .bool(repeatOpen)),
            ("DeviceBoxId", .exactNumberOrString(order.deviceBoxId)),
            ("MealCode", .string(mealCode)),
            ("SourceType", .int(2)),
            ("DeviceSN", .string(order.cabinetGroupSn.isEmpty ? order.cabinetSn : order.cabinetGroupSn)),
            ("DeviceOrderId", .exactNumberOrString(order.deviceOrderId))
        ]
        if repeatOpen && !mid.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            fields.append(("Mid", .exactNumberOrString(mid.trimmingCharacters(in: .whitespacesAndNewlines))))
        }
        let body = Self.jsonObjectString(fields)
        let (httpCode, root) = await postVendor(path: "Device/CodeTake", body: body)
        let dataObj = root["data"] as? [String: Any]
        let codeOK = (root["code"] as? Int) == 200 || Self.stringValue(root["code"]) == "200"
        let isOpen = codeOK && dataObj != nil && Self.boolValue(dataObj?["IsOpen"])
        let rawMsg = Self.nonEmptyString(dataObj?["msg"]) ?? Self.nonEmptyString(root["msg"])
        let fallback = dataObj == nil ? "开门失败 HTTP \(httpCode)" : "开门未成功"
        return LockerCodeTakeOutcome(
            isOpen: isOpen,
            mid: Self.exactString(dataObj?["Mid"]),
            orderId: Self.exactString(dataObj?["OrderId"]),
            message: rawMsg ?? fallback
        )
    }

    func reportOpenResult(order: LockerOrder, mid: String, orderId: String, opened: Bool) async {
        let body = Self.jsonObjectString([
            ("Mid", .string(mid)),
            ("SourceType", .int(2)),
            ("DeviceSN", .string(order.cabinetGroupSn.isEmpty ? order.cabinetSn : order.cabinetGroupSn)),
            ("Sta", .string(opened ? "1" : "0")),
            ("OrderId", .string(orderId))
        ])
        _ = await postVendor(path: "Device/OpenCellResult", body: body)
    }

    private func postVendor(path: String, body: Data) async -> (Int, [String: Any]) {
        var request = URLRequest(url: Self.vendorBase.appending(path: path))
        request.httpMethod = "POST"
        request.httpShouldHandleCookies = false
        request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = body
        do {
            let (data, response) = try await transport.data(for: request)
            if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                return (response.statusCode, json)
            }
            return (response.statusCode, ["code": -1, "msg": "响应异常 HTTP \(response.statusCode)"])
        } catch {
            return (-1, ["code": -1, "msg": error.localizedDescription])
        }
    }

    // MARK: - Selection & Preferences

    func loadSelection() -> LockerSelection? {
        guard let kind = defaults.string(forKey: Keys.selectionKind),
              let value = defaults.string(forKey: Keys.selectionValue),
              !value.isEmpty else { return nil }
        return switch kind {
        case "group": .group(value)
        case "sn": .cabinet(value)
        default: nil
        }
    }

    func saveSelection(_ selection: LockerSelection) {
        switch selection {
        case let .group(key):
            defaults.set("group", forKey: Keys.selectionKind)
            defaults.set(key, forKey: Keys.selectionValue)
        case let .cabinet(sn):
            defaults.set("sn", forKey: Keys.selectionKind)
            defaults.set(sn, forKey: Keys.selectionValue)
        }
    }

    func loadIdentityMode() -> LockerIdentityMode {
        defaults.string(forKey: Keys.identityMode) == "self" ? .selfMode : .cloud
    }

    func saveIdentityMode(_ mode: LockerIdentityMode) {
        defaults.set(mode.rawValue, forKey: Keys.identityMode)
    }

    func privacyConsentVersion() -> Int {
        defaults.integer(forKey: Keys.privacyConsentVersion)
    }

    func acceptPrivacy(version: Int) {
        defaults.set(version, forKey: Keys.privacyConsentVersion)
    }

    // MARK: - Self ID (Keychain, scoped per studentId)

    func loadSelfServiceId(studentId: String) async throws -> String? {
        guard !studentId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        guard let data = try await secureStore.data(forAccount: Keys.selfIdPrefix + studentId) else { return nil }
        return String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func hasSelfServiceId(studentId: String) async -> Bool {
        guard let value = try? await loadSelfServiceId(studentId: studentId) else { return false }
        return !value.isEmpty
    }

    func saveSelfServiceId(_ raw: String, studentId: String) async throws {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !studentId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw LockerError.server("请先登录安大通账号")
        }
        guard LockerProtocol.isValidSelfId(trimmed) else {
            throw LockerError.server("取餐号应为 15 位数字")
        }
        try await secureStore.set(Data(trimmed.utf8), forAccount: Keys.selfIdPrefix + studentId)
    }

    func clearSelfServiceId(studentId: String) async throws {
        guard !studentId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        try await secureStore.removeValue(forAccount: Keys.selfIdPrefix + studentId)
    }

    // MARK: - Open Report Audit Queue

    func enqueueOpenReport(_ report: LockerOpenReport) {
        lock.withLock {
            var items = readPendingReports()
            items.append(report)
            if items.count > LockerProtocol.maxPendingReports {
                items.removeFirst(items.count - LockerProtocol.maxPendingReports)
            }
            writePendingReports(items)
        }
    }

    func flushOpenReports() async {
        let snapshot = lock.withLock { readPendingReports() }
        guard !snapshot.isEmpty else { return }
        var remaining: [LockerOpenReport] = []
        var blocked = false
        for item in snapshot {
            if blocked {
                remaining.append(item)
                continue
            }
            switch await postOpenReport(item) {
            case .delivered, .drop:
                continue
            case .retryLater:
                remaining.append(item)
                blocked = true
            }
        }
        lock.withLock {
            // Preserve any reports enqueued while flush was in flight.
            let current = readPendingReports()
            let extra = current.count > snapshot.count ? Array(current.dropFirst(snapshot.count)) : []
            var merged = remaining + extra
            if merged.count > LockerProtocol.maxPendingReports {
                merged.removeFirst(merged.count - LockerProtocol.maxPendingReports)
            }
            writePendingReports(merged)
        }
    }

    private enum ReportDelivery { case delivered, retryLater, drop }

    private func postOpenReport(_ report: LockerOpenReport) async -> ReportDelivery {
        do {
            var request = URLRequest(url: Self.configBase.appending(path: "open-report"))
            request.httpMethod = "POST"
            request.httpShouldHandleCookies = false
            request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
            request.setValue(String(clientVersion), forHTTPHeaderField: "X-Client-Version")
            request.httpBody = try JSONEncoder().encode(report)
            let (_, response) = try await transport.data(for: request)
            if (200..<300).contains(response.statusCode) { return .delivered }
            if response.statusCode == 404 { return .retryLater }
            if (400..<500).contains(response.statusCode) { return .drop }
            return .retryLater
        } catch {
            return .retryLater
        }
    }

    private func readPendingReports() -> [LockerOpenReport] {
        guard let data = defaults.data(forKey: Keys.pendingReports) else { return [] }
        return (try? JSONDecoder().decode([LockerOpenReport].self, from: data)) ?? []
    }

    private func writePendingReports(_ items: [LockerOpenReport]) {
        guard let data = try? JSONEncoder().encode(items) else { return }
        defaults.set(data, forKey: Keys.pendingReports)
    }

    // MARK: - JSON Parsing Helpers (Exact Integer Handling)

    static func parseCatalog(_ data: Data) throws -> LockerCatalog {
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw LockerError.invalidResponse("柜机配置格式异常")
        }
        let rawCabinets = json["cabinets"] as? [[String: Any]] ?? []
        let cabinets: [LockerCabinet] = rawCabinets.compactMap { item in
            let sn = stringValue(item["sn"])
            guard !sn.isEmpty else { return nil }
            let name = nonEmptyString(item["name"]) ?? sn
            let group = nonEmptyString(item["group"]) ?? name
            let groupSn = nonEmptyString(item["deviceGroupSn"]) ?? sn
            return LockerCabinet(
                sn: sn,
                deviceGroupSn: groupSn,
                name: name,
                group: group,
                setThreeDigit: intValue(item["setThreeDigit"], default: 4),
                isFourCode: item["isFourCode"] as? Bool ?? true,
                showCellSnType: intValue(item["showCellSnType"], default: 1),
                campus: stringValue(item["campus"]),
                cabinetNo: stringValue(item["cabinetNo"])
            )
        }
        return LockerCatalog(
            enabled: json["enabled"] as? Bool ?? false,
            multiCabinetEnabled: json["multiCabinetEnabled"] as? Bool ?? true,
            cabinets: cabinets,
            minClientVersion: intValue(json["minClientVersion"], default: 0)
        )
    }

    private enum RawJSONValue {
        case string(String)
        case bool(Bool)
        case int(Int)
        case exactNumberOrString(String)

        var encoded: String {
            switch self {
            case let .string(value):
                let escaped = (try? JSONSerialization.data(withJSONObject: [value])).flatMap {
                    String(data: $0, encoding: .utf8)
                } ?? "\"\""
                return String(escaped.dropFirst().dropLast())
            case let .bool(value):
                return value ? "true" : "false"
            case let .int(value):
                return String(value)
            case let .exactNumberOrString(raw):
                let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty, trimmed.wholeMatch(of: /^-?\d+$/) != nil {
                    return trimmed
                }
                return RawJSONValue.string(raw).encoded
            }
        }
    }

    private static func jsonObjectString(_ fields: [(String, RawJSONValue)]) -> Data {
        let pairs = fields.map { "\"\($0.0)\":\($0.1.encoded)" }
        return Data(("{" + pairs.joined(separator: ",") + "}").utf8)
    }

    private static func exactString(_ value: Any?) -> String {
        guard let value, !(value is NSNull) else { return "" }
        if let string = value as? String {
            let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed == "null" ? "" : trimmed
        }
        if let number = value as? NSNumber {
            if CFGetTypeID(number) == CFBooleanGetTypeID() { return number.boolValue ? "true" : "false" }
            if CFNumberIsFloatType(number) {
                let decimal = NSDecimalNumber(decimal: number.decimalValue)
                return decimal.stringValue
            }
            return String(number.int64Value)
        }
        let text = String(describing: value).trimmingCharacters(in: .whitespacesAndNewlines)
        return text == "null" ? "" : text
    }

    private static func stringValue(_ value: Any?) -> String {
        exactString(value)
    }

    private static func nonEmptyString(_ value: Any?) -> String? {
        let text = exactString(value)
        return text.isEmpty ? nil : text
    }

    private static func boolValue(_ value: Any?) -> Bool {
        if let flag = value as? Bool { return flag }
        if let number = value as? NSNumber { return number.intValue != 0 }
        if let string = value as? String {
            return ["true", "1"].contains(string.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
        }
        return false
    }

    private static func intValue(_ value: Any?, default fallback: Int) -> Int {
        if let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() {
            return number.intValue
        }
        if let string = value as? String, let parsed = Int(string.trimmingCharacters(in: .whitespacesAndNewlines)) {
            return parsed
        }
        return fallback
    }
}

private final class SessionNetworkTransport: NetworkTransport, @unchecked Sendable {
    private let session: URLSession

    init(session: URLSession) {
        self.session = session
    }

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw LockerError.invalidResponse("无效的网络响应")
        }
        return (data, http)
    }
}
