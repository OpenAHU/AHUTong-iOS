import Foundation

enum LaundryAuthError: Error, Equatable, Sendable {
    case unauthorized
}

enum LaundryOccupancy: Equatable, Sendable {
    case idle
    case inUse(endAt: Date?, clockOffset: TimeInterval, serviceName: String?, price: String?)
    case error

    var isIdle: Bool {
        if case .idle = self { return true }
        return false
    }

    var statusText: String {
        switch self {
        case .idle: "空闲"
        case .inUse: "使用中"
        case .error: "查询失败"
        }
    }

    func remainingMinutes(now: Date = .now) -> Int? {
        guard case let .inUse(endAt, clockOffset, _, _) = self, let endAt else { return nil }
        let serverNow = now.addingTimeInterval(clockOffset)
        let remaining = endAt.timeIntervalSince(serverNow)
        guard remaining > 0 else { return nil }
        return max(1, Int(ceil(remaining / 60)))
    }

    func caption(now: Date = .now) -> String {
        switch self {
        case .idle: "空闲"
        case .inUse:
            remainingMinutes(now: now).map { "剩\($0)分" } ?? "使用中"
        case .error: "查询失败"
        }
    }

    func detail(now: Date = .now) -> String {
        switch self {
        case .idle:
            return "当前空闲"
        case let .inUse(_, _, serviceName, price):
            var parts: [String] = []
            if let minutes = remainingMinutes(now: now) {
                parts.append("剩余约 \(minutes) 分钟")
            }
            if let serviceName, !serviceName.isEmpty {
                parts.append(serviceName)
            }
            if let price, !price.isEmpty {
                parts.append("¥\(price)")
            }
            return parts.joined(separator: " · ")
        case .error:
            return "暂无法获取占用状态"
        }
    }
}

/// Queries live Qingyuan (Leyaoyao) machine occupancy.
/// Deliberately never models, stores, or logs `openid` or other user fields.
actor QingyuanLaundryClient {
    static let endpoint = URL(string: "https://m.leyaoyao.com/gw/washing/customer/order/get-order-list-home-page")!
    private static let mobileUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"
    private static let successCode = "0000000"

    private let transport: any NetworkTransport
    private let now: @Sendable () -> Date

    init(
        transport: (any NetworkTransport)? = nil,
        now: @escaping @Sendable () -> Date = { .now }
    ) {
        if let transport {
            self.transport = transport
        } else {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.httpCookieStorage = nil
            configuration.httpShouldSetCookies = false
            configuration.urlCache = nil
            configuration.timeoutIntervalForRequest = 8
            configuration.timeoutIntervalForResource = 12
            self.transport = LaundryURLSessionTransport(session: URLSession(configuration: configuration))
        }
        self.now = now
    }

    /// Validates a token against one device. Throws `LaundryAuthError.unauthorized` only on HTTP 401.
    func probe(token: String, deviceId: String) async throws -> Bool {
        let occupancy = try await queryOne(deviceId: deviceId, token: token)
        return occupancy != .error
    }

    func fetchBatch(deviceIds: [String], token: String, maxConcurrency: Int = 12) async throws -> [String: LaundryOccupancy] {
        let limit = max(1, maxConcurrency)
        var results: [String: LaundryOccupancy] = [:]
        var nextIndex = 0

        try await withThrowingTaskGroup(of: (String, LaundryOccupancy).self) { group in
            func enqueueNext() {
                guard nextIndex < deviceIds.count else { return }
                let id = deviceIds[nextIndex]
                nextIndex += 1
                group.addTask {
                    try Task.checkCancellation()
                    return (id, try await self.queryOne(deviceId: id, token: token))
                }
            }

            for _ in 0..<min(limit, deviceIds.count) {
                enqueueNext()
            }

            do {
                while let (id, occupancy) = try await group.next() {
                    results[id] = occupancy
                    enqueueNext()
                }
            } catch {
                group.cancelAll()
                throw error
            }
        }
        return results
    }

    func queryOne(deviceId: String, token: String) async throws -> LaundryOccupancy {
        var components = URLComponents(url: Self.endpoint, resolvingAgainstBaseURL: false)!
        components.queryItems = [URLQueryItem(name: "equipmentValue", value: deviceId)]
        guard let url = components.url else { return .error }

        var request = URLRequest(url: url, timeoutInterval: 8)
        request.httpMethod = "GET"
        request.httpShouldHandleCookies = false
        request.setValue(token, forHTTPHeaderField: "Authorization_Bar")
        request.setValue("https://m.leyaoyao.com", forHTTPHeaderField: "Origin")
        request.setValue("https://m.leyaoyao.com/pages/newWasher.html", forHTTPHeaderField: "Referer")
        request.setValue(Self.mobileUserAgent, forHTTPHeaderField: "User-Agent")

        let data: Data
        let response: HTTPURLResponse
        do {
            (data, response) = try await transport.data(for: request)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return .error
        }

        if response.statusCode == 401 {
            throw LaundryAuthError.unauthorized
        }
        guard (200..<300).contains(response.statusCode),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              Self.stringValue(root["code"]) == Self.successCode else {
            return .error
        }

        guard let body = root["body"] as? [String: Any] else {
            return .idle
        }
        return Self.parseOccupancy(body: body, localNow: now())
    }

    private static func parseOccupancy(body: [String: Any], localNow: Date) -> LaundryOccupancy {
        // Deliberately ignore `openid` and any other user-identifying field.
        let nowDate = parseDate(body["nowTime"])
        let endDate = parseDate(body["endTime"])
        let surplusSeconds = parseDouble(body["surplusTime"])

        let computedEnd: Date?
        if let endDate {
            computedEnd = endDate
        } else if let surplusSeconds, surplusSeconds > 0 {
            computedEnd = (nowDate ?? localNow).addingTimeInterval(surplusSeconds)
        } else {
            return .idle
        }

        let offset = nowDate.map { $0.timeIntervalSince(localNow) } ?? 0
        let serviceName = stringValue(body["serviceName"])
        let price = formatPrice(body["price"])
        return .inUse(endAt: computedEnd, clockOffset: offset, serviceName: serviceName, price: price)
    }

    private static func parseDate(_ value: Any?) -> Date? {
        if let numeric = parseDouble(value), numeric > 0 {
            let seconds = numeric > 100_000_000_000 ? numeric / 1000.0 : numeric
            return Date(timeIntervalSince1970: seconds)
        }
        if let str = stringValue(value) {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(secondsFromGMT: 8 * 3600)
            formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
            return formatter.date(from: str)
        }
        return nil
    }

    private static func parseDouble(_ value: Any?) -> Double? {
        guard let value, !(value is NSNull) else { return nil }
        if let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() {
            return number.doubleValue
        }
        if let string = value as? String {
            return Double(string.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return nil
    }

    private static func stringValue(_ value: Any?) -> String? {
        guard let value, !(value is NSNull) else { return nil }
        if let string = value as? String {
            let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        if let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() {
            return number.stringValue
        }
        return nil
    }

    private static func formatPrice(_ value: Any?) -> String? {
        guard let number = parseDouble(value) else { return stringValue(value) }
        if number == floor(number) {
            return String(format: "%.0f", number)
        }
        return String(format: "%.2f", number)
    }
}
