import Foundation
import UIKit

private struct RustServerDescriptor: Decodable {
    let ok: Bool
    let port: UInt16?
    let token: String?
}

private struct CampusCardTokenResponse: Decodable {
    let accessToken: String

    enum CodingKeys: String, CodingKey {
        case accessToken = "access_token"
    }
}

enum RustCampusServiceErrorMapper {
    static func code(from data: Data) -> String? {
        guard let value = try? JSONSerialization.jsonObject(with: data)
                as? [String: Any] else {
            return nil
        }
        return value["error"] as? String
    }

    static func message(from data: Data) -> String? {
        switch code(from: data) {
        case "campus_service_error":
            "校园服务暂不可用，请稍后重试"
        case "campus_service_unavailable":
            "学校服务当前不可用，请稍后重试"
        default:
            nil
        }
    }
}

actor RustLocalServer {
    static let shared = RustLocalServer()

    private var descriptor: RustServerDescriptor?

    func start() throws -> (baseURL: URL, token: String) {
        if let descriptor,
           let port = descriptor.port,
           let token = descriptor.token,
           let url = URL(string: "http://127.0.0.1:\(port)") {
            return (url, token)
        }

        guard let pointer = ahutong_start_server(0) else {
            throw CampusCoreError.serverStartup("Rust FFI 未返回服务信息")
        }
        defer { ahutong_free_string(pointer) }

        let data = Data(String(cString: pointer).utf8)
        let decoded = try JSONDecoder().decode(RustServerDescriptor.self, from: data)
        guard decoded.ok,
              let port = decoded.port,
              let token = decoded.token,
              let url = URL(string: "http://127.0.0.1:\(port)") else {
            throw CampusCoreError.serverStartup("本地校园服务未能安全启动")
        }
        descriptor = decoded
        return (url, token)
    }
}

protocol CampusCoreAPI: Sendable {
    func initialize(cookiesJSON: String) async throws
    func dumpCookies() async throws -> String
    func cookiesFlat() async throws -> String
    func schedule() async throws -> [Course]
    func nextSchedule() async throws -> [Course]
    func currentWeek() async throws -> Int
    func exams() async throws -> [CampusExam]
    func grades() async throws -> CampusGradeReport
    func grades(studentID: String) async throws -> CampusGradeReport
    func gradeProfiles() async throws -> [CampusGradeStudentProfile]
    func gradeRank(studentID: String) async throws -> CampusGradeRankInfo?
    func cardBalance() async throws -> Double
    func cardBalance(allowsInteractiveLogin: Bool) async throws -> Double
    func cardQRCode() async throws -> String
    func cardAccessToken() async throws -> String
    func refreshSession(scope: CampusSessionScope) async throws
    func refreshSession(scope: CampusSessionScope, allowsInteractiveLogin: Bool) async throws
    func validateSession(scope: CampusSessionScope) async throws
    func invalidateStoredSession() async
    func persistSessionCookies() async throws
}

extension CampusCoreAPI {
    func nextSchedule() async throws -> [Course] { try await schedule() }
    func grades(studentID: String) async throws -> CampusGradeReport { try await grades() }
    func gradeProfiles() async throws -> [CampusGradeStudentProfile] { [] }
    func gradeRank(studentID: String) async throws -> CampusGradeRankInfo? { nil }
    func cardAccessToken() async throws -> String { throw CampusCoreError.credentialsUnavailable }
    func cardBalance(allowsInteractiveLogin: Bool) async throws -> Double {
        try await cardBalance()
    }
    func refreshSession(scope: CampusSessionScope) async throws {
        throw CampusCoreError.credentialsUnavailable
    }
    func refreshSession(scope: CampusSessionScope, allowsInteractiveLogin: Bool) async throws {
        guard allowsInteractiveLogin else { throw CampusCoreError.credentialsUnavailable }
        try await refreshSession(scope: scope)
    }
    func validateSession(scope: CampusSessionScope) async throws {
        switch scope {
        case .academic:
            _ = try await currentWeek()
        case .campusCard:
            _ = try await cardBalance()
        }
    }
    func invalidateStoredSession() async {}
    func persistSessionCookies() async throws { throw CampusCoreError.invalidResponse }
}

actor RustCampusCoreAPI: CampusCoreAPI {
    private let server: RustLocalServer
    private let session: URLSession
    private let sessionStore: CampusSessionStore
    private let credentialStore: CredentialStore
    private let refreshCoordinator: SessionRefreshCoordinator
    private let authenticate: @MainActor @Sendable (
        CampusSessionScope, LoginCredentials
    ) async throws -> CampusWebAuthenticationResult
    private let gradeParser = CampusGradeParser()
    private let cardParser = CampusCardResponseParser()
    private let qrClient: CampusCardQRCodeClient

    init(
        server: RustLocalServer = .shared,
        qrClient: CampusCardQRCodeClient = CampusCardQRCodeClient(),
        session: URLSession = .shared,
        sessionStore: CampusSessionStore = CampusSessionStore(),
        credentialStore: CredentialStore = CredentialStore(),
        refreshCoordinator: SessionRefreshCoordinator = .shared,
        authenticate: @escaping @MainActor @Sendable (
            CampusSessionScope, LoginCredentials
        ) async throws -> CampusWebAuthenticationResult = { scope, credentials in
            switch scope {
            case .academic:
                try await CampusWebAuthenticationService.shared.refreshAcademic(credentials: credentials)
            case .campusCard:
                try await CampusWebAuthenticationService.shared.refreshCampusCard(credentials: credentials)
            }
        }
    ) {
        self.qrClient = qrClient
        self.server = server
        self.session = session
        self.sessionStore = sessionStore
        self.credentialStore = credentialStore
        self.refreshCoordinator = refreshCoordinator
        self.authenticate = authenticate
    }

    func initialize(cookiesJSON: String) async throws {
        try await RustPersistenceCoordinator.shared.configure(
            databaseURL: GuiXuDataStore.applicationDatabaseURL()
        )
        let body = try JSONEncoder().encode(["cookies_json": cookiesJSON])
        _ = try await request(path: "/init", method: "POST", body: body)
    }

    func dumpCookies() async throws -> String {
        try await cookiesFlat()
    }

    func cookiesFlat() async throws -> String {
        String(decoding: try await request(path: "/cookies/flat"), as: UTF8.self)
    }

    func schedule() async throws -> [Course] {
        let data = try await authenticatedRequest(path: "/schedule")
        return try JSONDecoder().decode([Course].self, from: data)
    }

    func nextSchedule() async throws -> [Course] {
        let data = try await authenticatedRequest(path: "/schedule/next")
        return try JSONDecoder().decode([Course].self, from: data)
    }

    func currentWeek() async throws -> Int {
        let data = try await authenticatedRequest(path: "/schedule/current-week")
        return try TeachingWeekParser.parse(data)
    }

    func exams() async throws -> [CampusExam] {
        let data = try await authenticatedRequest(path: "/exam")
        return try JSONDecoder().decode([CampusExam].self, from: data)
    }

    func grades() async throws -> CampusGradeReport {
        try gradeParser.parse(try await authenticatedRequest(path: "/grade"))
    }

    func grades(studentID: String) async throws -> CampusGradeReport {
        let encoded = studentID.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? studentID
        return try gradeParser.parse(try await authenticatedRequest(path: "/grade?student_id=\(encoded)"))
    }

    func gradeProfiles() async throws -> [CampusGradeStudentProfile] {
        let data = try await authenticatedRequest(path: "/grade/profiles")
        return try JSONDecoder().decode([CampusGradeStudentProfile].self, from: data)
    }

    func gradeRank(studentID: String) async throws -> CampusGradeRankInfo? {
        let encoded = studentID.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? studentID
        let data = try await authenticatedRequest(path: "/grade/rank?student_id=\(encoded)")
        return try JSONDecoder().decode(CampusGradeRankInfo.self, from: data)
    }

    func cardBalance() async throws -> Double {
        try await cardBalance(allowsInteractiveLogin: false)
    }

    func cardBalance(allowsInteractiveLogin _: Bool) async throws -> Double {
        let balance = try cardParser.balance(from: try await authenticatedRequest(
            path: "/ycard/balance",
            scope: .campusCard
        ))
        try? await persistSessionCookies()
        return balance
    }

    func cardQRCode() async throws -> String {
        guard let snapshot = try await sessionStore.load() else { throw CampusCoreError.credentialsUnavailable }
        let revision = await refreshCoordinator.revision(scope: .campusCard)
        let payload = try await CampusCardQRRecovery.payload {
            try await self.firstPartyQRCode(expectedUser: snapshot.user)
        } fallback: {
            guard (try await self.sessionStore.load())?.user == snapshot.user else { throw CancellationError() }
            let payload = try self.cardParser.qrPayload(from: await self.request(path: "/ycard/qrcode", timeout: 12))
            try? await self.persistSessionCookies()
            return payload
        } refresh: {
            try Task.checkCancellation()
            guard (try await self.sessionStore.load())?.user == snapshot.user else { throw CancellationError() }
            try await self.refreshCoordinator.refresh(scope: .campusCard, observedRevision: revision) { [self] in
                try await self.refreshSession(scope: .campusCard)
            }
        }
        try Task.checkCancellation()
        guard (try await sessionStore.load())?.user == snapshot.user else { throw CancellationError() }
        return payload
    }

    private func firstPartyQRCode(expectedUser: User) async throws -> String {
        try Task.checkCancellation()
        let snapshot = try await sessionStore.load()
        guard snapshot?.user == expectedUser else { throw CancellationError() }
        // Read the Keychain snapshot directly so an unavailable local server does
        // not prevent an otherwise valid first-party session from displaying a code.
        let cookies: String
        if let snapshot, CampusCookieSnapshotPolicy.isFlat(snapshot.cookiesJSON) {
            cookies = snapshot.cookiesJSON
        } else {
            cookies = try await cookiesFlat()
        }
        return try await qrClient.payload(cookiesJSON: cookies)
    }

    func cardAccessToken() async throws -> String {
        let data = try await authenticatedRequest(
            path: "/ycard/refresh_token",
            method: "POST",
            retryPolicy: .safeRead
        )
        let response = try JSONDecoder().decode(CampusCardTokenResponse.self, from: data)
        guard !response.accessToken.isEmpty else { throw CampusCoreError.invalidResponse }
        return response.accessToken
    }

    func refreshSession(scope: CampusSessionScope) async throws {
        try await refreshSession(scope: scope, allowsInteractiveLogin: true)
    }

    func refreshSession(scope: CampusSessionScope, allowsInteractiveLogin _: Bool) async throws {
        if scope == .campusCard {
            let snapshot = try? await sessionStore.load()
            let credentials: LoginCredentials?
            if let snapshot {
                credentials = try? await credentialStore.credentials(for: snapshot.user.studentID)
            } else {
                credentials = nil
            }
            let isActive = if snapshot != nil, credentials != nil {
                try await CampusForegroundReadiness.wait()
            } else { false }
            guard CampusCardAutomaticLoginPolicy.canAttempt(
                snapshot: snapshot, credentials: credentials, isActive: isActive
            ), let snapshot, let credentials else {
                let reason = if snapshot == nil {
                    "本机没有已保存的校园会话，请先登录 App"
                } else if credentials == nil {
                    "本机没有该账号的登录凭据，请先登录 App"
                } else {
                    "请回到 App 前台后重试校园服务"
                }
                if snapshot != nil, credentials != nil { throw CampusCoreError.sessionRefreshDeferred }
                await postCampusCardDiagnostic(reason)
                throw CampusCoreError.credentialsUnavailable
            }
            guard (try await sessionStore.load())?.user == snapshot.user else { throw CancellationError() }
            do {
                let result = try await authenticate(.campusCard, credentials)
                guard let current = try await sessionStore.load(), current.user == snapshot.user else {
                    throw CancellationError()
                }
                let existing = (try? JSONDecoder().decode(
                    [CampusCookie].self,
                    from: Data(current.cookiesJSON.utf8)
                )) ?? []
                let merged = CampusCookieMerger.merge(existing: existing, incoming: result.cookies)
                let cookies = String(decoding: try JSONEncoder().encode(merged), as: UTF8.self)
                try await initialize(cookiesJSON: cookies)
                try await validateSession(scope: .campusCard)
                let validatedCookies = try await dumpCookies()
                guard let current = try await sessionStore.load(), current.user == snapshot.user else {
                    throw CancellationError()
                }
                try await sessionStore.save(CampusSessionSnapshot(
                    user: current.user, cookiesJSON: validatedCookies
                ))
                return
            } catch {
                await restoreCurrentCookies()
                let reason: String
                if let webError = error as? CampusWebAuthenticationError {
                    reason = webError.localizedDescription
                } else if error is CampusCoreError {
                    reason = "自动登录后校方会话校验失败"
                } else {
                    reason = "自动登录后 Cookie 保存或校验失败"
                }
                await postCampusCardDiagnostic(reason)
                throw error
            }
        }
        guard let snapshot = try await sessionStore.load(),
              let credentials = try await credentialStore.credentials(for: snapshot.user.studentID) else {
            await postNotification(.campusReauthenticationRequired)
            throw CampusCoreError.credentialsUnavailable
        }
        do {
            let result = try await authenticate(.academic, credentials)
            guard let current = try await sessionStore.load(), current.user == snapshot.user else {
                throw CancellationError()
            }
            let existing = (try? JSONDecoder().decode(
                [CampusCookie].self,
                from: Data(current.cookiesJSON.utf8)
            )) ?? []
            let merged = CampusCookieMerger.merge(existing: existing, incoming: result.cookies)
            let cookies = String(decoding: try JSONEncoder().encode(merged), as: UTF8.self)
            try await initialize(cookiesJSON: cookies)
            try await validateSession(scope: .academic)
            let validatedCookies = try await dumpCookies()
            guard let current = try await sessionStore.load(), current.user == snapshot.user else {
                throw CancellationError()
            }
            try await sessionStore.save(CampusSessionSnapshot(user: current.user, cookiesJSON: validatedCookies))
        } catch CampusWebAuthenticationError.credentialsRejected {
            guard (try await sessionStore.load())?.user == snapshot.user else { throw CancellationError() }
            await invalidateStoredSession()
            throw CampusCoreError.credentialsRejected
        } catch CampusWebAuthenticationError.interactionRequired,
                CampusWebAuthenticationError.credentialsUnavailable,
                CampusWebAuthenticationError.inactive,
                CampusWebAuthenticationError.timedOut {
            await restoreCurrentCookies()
            throw CampusCoreError.sessionRefreshDeferred
        } catch CampusCoreError.unauthorized {
            await restoreCurrentCookies()
            throw CampusCoreError.sessionRefreshDeferred
        } catch {
            await restoreCurrentCookies()
            throw error
        }
    }

    func validateSession(scope: CampusSessionScope) async throws {
        switch scope {
        case .academic:
            let data = try await request(path: "/schedule/current-week")
            _ = try TeachingWeekParser.parse(data)
        case .campusCard:
            // A slow balance endpoint must not gate the payment code after renewal.
            _ = try cardParser.qrPayload(from: try await request(path: "/ycard/qrcode"))
        }
    }

    func invalidateStoredSession() async {
        if let snapshot = try? await sessionStore.load() {
            try? await credentialStore.removeCredentials(for: snapshot.user.studentID)
        }
        try? await sessionStore.clear()
        try? await initialize(cookiesJSON: "")
        await postNotification(.campusCredentialsRejected)
    }

    func persistSessionCookies() async throws {
        guard let snapshot = try await sessionStore.load() else { return }
        let cookies = try await dumpCookies()
        guard (try await sessionStore.load())?.user == snapshot.user else { return }
        try await sessionStore.save(CampusSessionSnapshot(user: snapshot.user, cookiesJSON: cookies))
    }

    private func restoreCurrentCookies() async {
        let snapshot = try? await sessionStore.load()
        try? await initialize(cookiesJSON: snapshot?.cookiesJSON ?? "")
    }

    private func authenticatedRequest(
        path: String,
        method: String = "GET",
        body: Data? = nil,
        retryPolicy: CampusRequestRetryPolicy? = nil,
        scope: CampusSessionScope = .academic,
        timeout: TimeInterval = 60
    ) async throws -> Data {
        let retryPolicy = retryPolicy ?? .automatic(forHTTPMethod: method)
        let revision = await refreshCoordinator.revision(scope: scope)
        do {
            let data = try await request(path: path, method: method, body: body, timeout: timeout)
            try await refreshCoordinator.checkAccount(revision)
            try? await persistSessionCookies()
            return data
        } catch CampusCoreError.unauthorized {
            try await refreshCoordinator.refresh(scope: scope, observedRevision: revision) { [self] in
                try await self.refreshSession(scope: scope)
            }
            guard retryPolicy.allowsAutomaticRetry else {
                throw CampusCoreError.unauthorized
            }
            do {
                let data = try await request(path: path, method: method, body: body, timeout: timeout)
                try await refreshCoordinator.checkAccount(revision)
                try? await persistSessionCookies()
                return data
            } catch CampusCoreError.unauthorized {
                // A second expired response is still not evidence of a wrong
                // password (CAS and downstream services can expire separately).
                throw CampusCoreError.sessionRefreshDeferred
            }
        }
    }

    private func request(path: String, method: String = "GET", body: Data? = nil, timeout: TimeInterval = 60) async throws -> Data {
        let service = try await server.start()
        let pieces = path.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        var components = URLComponents(
            url: service.baseURL.appendingPathComponent(String(pieces[0])),
            resolvingAgainstBaseURL: false
        )
        if pieces.count == 2 { components?.percentEncodedQuery = String(pieces[1]) }
        guard let endpoint = components?.url else { throw CampusCoreError.invalidResponse }
        var request = URLRequest(url: endpoint)
        request.timeoutInterval = timeout
        request.httpMethod = method
        request.httpBody = body
        request.setValue(service.token, forHTTPHeaderField: "X-AHUTONG-TOKEN")
        if body != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }

        let (data, response) = try await session.diagnosticData(for: request)
        guard let response = response as? HTTPURLResponse else {
            throw CampusCoreError.invalidResponse
        }
        if response.statusCode == 401 {
            switch RustCampusServiceErrorMapper.code(from: data) {
            case "campus_session_expired": throw CampusCoreError.unauthorized
            case "campus_login_rejected": throw CampusCoreError.credentialsRejected
            default:
                throw CampusCoreError.campus("本地校园服务认证失败，请稍后重试")
            }
        }
        guard (200..<300).contains(response.statusCode) else {
            let message = RustCampusServiceErrorMapper.message(from: data)
                ?? "校园服务请求失败（\(response.statusCode)）"
            throw CampusCoreError.campus(message)
        }
        return data
    }

    private func postNotification(_ name: Notification.Name) async {
        await MainActor.run {
            NotificationCenter.default.post(name: name, object: nil)
        }
    }

    private func postCampusCardDiagnostic(_ reason: String) async {
        await MainActor.run {
            NotificationCenter.default.post(
                name: .campusCardAutomaticLoginFailed,
                object: reason
            )
        }
    }

}

struct RustScheduleRemoteDataSource: ScheduleRemoteDataSource {
    enum Scope: Sendable {
        case current
        case next
    }

    let api: any CampusCoreAPI
    let scope: Scope

    init(api: any CampusCoreAPI = RustCampusCoreAPI(), scope: Scope = .current) {
        self.api = api
        self.scope = scope
    }

    func fetchCourses(for semester: Semester) async throws -> [Course] {
        switch scope {
        case .current: try await api.schedule()
        case .next: try await api.nextSchedule()
        }
    }
}
