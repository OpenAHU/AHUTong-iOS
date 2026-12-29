import Foundation

/// Extracts and validates short-lived Leyaoyao JWTs pasted by the user from WeChat.
/// Tokens live strictly in Keychain and are never logged or sent to diagnostics.
enum LaundryToken {
    static func extract(from raw: String) -> String? {
        let urlTokenRegex = /[?&#]url_token=([^&#\s"']+)/
        let jwtRegex = /eyJ[A-Za-z0-9_-]{4,}\.[A-Za-z0-9_-]{4,}\.[A-Za-z0-9_-]{4,}/
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if let match = text.firstMatch(of: urlTokenRegex) {
            let candidate = String(match.1)
            let decoded = (candidate.removingPercentEncoding ?? candidate)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if isValidShape(decoded) { return decoded }
            if let nested = decoded.firstMatch(of: jwtRegex) {
                let value = String(nested.0)
                if isValidShape(value) { return value }
            }
        }
        if let match = text.firstMatch(of: jwtRegex) {
            let value = String(match.0)
            if isValidShape(value) { return value }
        }
        return nil
    }

    static func expiresAt(of token: String) -> Date? {
        let parts = token.split(separator: ".")
        guard parts.count == 3 else { return nil }
        var payload = String(parts[1])
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = payload.count % 4
        if remainder != 0 {
            payload += String(repeating: "=", count: 4 - remainder)
        }
        guard let data = Data(base64Encoded: payload),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rawExp = json["exp"] else {
            return nil
        }
        let numeric: Double? = if let num = rawExp as? NSNumber, CFGetTypeID(num) != CFBooleanGetTypeID() {
            num.doubleValue
        } else if let str = rawExp as? String {
            Double(str.trimmingCharacters(in: .whitespacesAndNewlines))
        } else {
            nil
        }
        guard let numeric, numeric > 0 else { return nil }
        let seconds = numeric > 100_000_000_000 ? numeric / 1000.0 : numeric
        return Date(timeIntervalSince1970: seconds)
    }

    static func isExpired(_ token: String, now: Date = .now, leeway: TimeInterval = 60) -> Bool {
        guard let expiry = expiresAt(of: token) else { return true }
        return expiry <= now.addingTimeInterval(leeway)
    }

    static func remainingDescription(for token: String, now: Date = .now) -> String? {
        guard let expiry = expiresAt(of: token) else { return nil }
        let seconds = Int(expiry.timeIntervalSince(now))
        if seconds <= 0 { return "已过期" }
        if seconds < 60 { return "即将过期" }
        let totalMinutes = seconds / 60
        let hours = totalMinutes / 60
        let minutes = totalMinutes % 60
        if hours > 0 {
            return minutes > 0 ? "剩余 \(hours) 小时 \(minutes) 分" : "剩余 \(hours) 小时"
        }
        return "剩余 \(minutes) 分"
    }

    private static func isValidShape(_ value: String) -> Bool {
        let jwtRegex = /eyJ[A-Za-z0-9_-]{4,}\.[A-Za-z0-9_-]{4,}\.[A-Za-z0-9_-]{4,}/
        guard value.utf8.count <= 4096,
              !value.contains(where: { $0.isWhitespace || $0.isNewline }) else { return false }
        return value.wholeMatch(of: jwtRegex) != nil
    }

    static func wechatRelayURL(deviceId: String) -> URL {
        URL(string: "https://m.leyaoyao.com/customer/message/t/\(deviceId)")!
    }
}

actor LaundryTokenStore {
    static let shared = LaundryTokenStore()
    static let account = "laundry.leyaoyao.token.v1"

    private let secureStore: any SecureStore

    init(secureStore: any SecureStore = KeychainSecureStore()) {
        self.secureStore = secureStore
    }

    func load() async -> String? {
        guard let data = try? await secureStore.data(forAccount: Self.account),
              let token = String(data: data, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines),
              !token.isEmpty else {
            return nil
        }
        return token
    }

    func save(_ token: String) async throws {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw CampusWebError.invalidResponse
        }
        try await secureStore.set(Data(trimmed.utf8), forAccount: Self.account)
    }

    func clear() async {
        try? await secureStore.removeValue(forAccount: Self.account)
    }
}
