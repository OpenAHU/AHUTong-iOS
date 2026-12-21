import Foundation

enum CampusCardLoginError: LocalizedError, Equatable, Sendable {
    case invalidCaptcha
    case missingSchoolSession
    case invalidResponse
    case credentialsRejected
    case rejected(String)

    var errorDescription: String? {
        switch self {
        case .invalidCaptcha: "请输入四位图形验证码"
        case .missingSchoolSession: "校方验证码会话已失效，请刷新页面后重试"
        case .invalidResponse: "校方登录返回了无法识别的结果，请重试"
        case .credentialsRejected: "账号或密码错误，请检查登录信息"
        case let .rejected(message): message.isEmpty ? "校方未接受本次登录，请检查验证码后重试" : message
        }
    }
}

struct CampusCardLoginClient: Sendable {
    static let endpoint = URL(string: "https://adwmh.ahu.edu.cn/user/login")!

    // A transport only. Each renewal owns its cookies and no form is redirected.
    static let schoolSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        return URLSession(configuration: configuration, delegate: CampusRedirectBlockingDelegate(), delegateQueue: nil)
    }()
    private let session: URLSession

    init(session: URLSession = Self.schoolSession) {
        self.session = session
    }

    func login(
        credentials: LoginCredentials,
        captcha: String,
        cookies: [CampusCookie]
    ) async throws -> [CampusCookie] {
        let code = captcha.trimmingCharacters(in: .whitespacesAndNewlines)
        guard code.range(of: "^[A-Za-z0-9]{4}$", options: .regularExpression) != nil else {
            throw CampusCardLoginError.invalidCaptcha
        }
        var jar = CampusCookieJar.campusCard(cookies)
        var request = URLRequest(url: Self.endpoint, cachePolicy: .reloadIgnoringLocalCacheData)
        jar.attach(to: &request)
        guard request.value(forHTTPHeaderField: "Cookie") != nil else {
            throw CampusCardLoginError.missingSchoolSession
        }
        request.httpMethod = "POST"
        request.httpBody = try CampusFormEncoding.body([
            "username": credentials.studentID, "pwd": credentials.password, "flag": "0", "imgcode": code
        ])
        request.timeoutInterval = 20
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("XMLHttpRequest", forHTTPHeaderField: "X-Requested-With")
        let (data, response) = try await session.data(for: request)
        guard let response = response as? HTTPURLResponse, response.url == Self.endpoint,
              response.statusCode == 200, data.count <= 64_000,
              let result = try? JSONDecoder().decode(LoginResponse.self, from: data) else {
            throw CampusCardLoginError.invalidResponse
        }
        if result.code == 10_012 {
            // ADWMH also uses this code for a bad image code. An explicit password error always stops.
            let message = result.msg ?? ""
            if !message.contains("验证码") || message.contains("密码") || message.contains("账号") {
                throw CampusCardLoginError.credentialsRejected
            }
        }
        guard result.code == 10_000 else {
            throw CampusCardLoginError.rejected(
                String((result.msg ?? "").trimmingCharacters(in: .whitespacesAndNewlines).prefix(240))
            )
        }

        jar.receive(response, for: Self.endpoint)
        guard !jar.values.isEmpty else { throw CampusCardLoginError.missingSchoolSession }
        return jar.values
    }

    private struct LoginResponse: Decodable {
        let code: Int
        let msg: String?
    }
}
