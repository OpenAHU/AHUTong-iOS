import Foundation

struct NoticeSubscriptions: Sendable {
    static var configured: Self? {
        guard let endpoint = Bundle.main.object(forInfoDictionaryKey: "AHUTongNoticeSubscriptions") as? String else { return nil }
        return Self(endpoint: endpoint)
    }

    let endpoint: URL
    let secure: any SecureStore
    let transport: any NetworkTransport

    init?(endpoint: String, secure: any SecureStore = KeychainSecureStore(service: "org.openahu.ahutong.notice-subscriptions"),
          transport: any NetworkTransport = AcademicHTTPTransport()) {
        guard let url = URL(string: endpoint), url.scheme == "https", let host = url.host?.lowercased(), !host.isEmpty, !host.hasSuffix("."),
              !["openahu.org", "www.openahu.org"].contains(host), url.path == "/v1/subscriptions",
              url.user == nil, url.password == nil, url.fragment == nil, url.query == nil,
              !endpoint.contains("$(") else { return nil }
        self.endpoint = url
        self.secure = secure
        self.transport = transport
    }

    private struct Registration: Encodable {
        let deviceToken: String
        let channels: [String]
    }

    // Keep the installation credential across idempotent retries. Tokens stay in memory.
    func sync(_ channels: Set<NoticeChannel>, token: Data?) async throws {
        let desired = channels.map(\.rawValue)
        let account = endpoint.absoluteString
        var credential = try await secure.data(forAccount: account)
        if credential == nil {
            guard !desired.isEmpty else { return }
            let value = Data((UUID().uuidString + UUID().uuidString).utf8)
            try await secure.set(value, forAccount: account)
            credential = value
        }
        guard let credential else { throw SecureStoreError.invalidItem }
        var request = URLRequest(url: endpoint, timeoutInterval: 12)
        request.httpShouldHandleCookies = false
        request.setValue("Bearer " + credential.base64EncodedString(), forHTTPHeaderField: "Authorization")
        if desired.isEmpty {
            request.httpMethod = "DELETE"
        } else {
            guard let token, !token.isEmpty else { throw CampusWebError.invalidResponse }
            request.httpMethod = "PUT"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            let payload = Registration(deviceToken: token.map { String(format: "%02x", $0) }.joined(),
                                       channels: desired.sorted())
            request.httpBody = try JSONEncoder().encode(payload)
        }
        let (_, response) = try await DiagnosticLog.$suppressNetworkCapture.withValue(true) {
            try await transport.data(for: request)
        }
        // An unconfigured host can return a placeholder page with HTTP 200.
        guard response.url == endpoint, response.statusCode == 204 else {
            throw NetworkError.unacceptableStatusCode(response.statusCode)
        }
        if desired.isEmpty { try await secure.removeValue(forAccount: account) }
    }
}
