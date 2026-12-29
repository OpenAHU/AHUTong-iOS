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

    typealias Endpoint = (baseURL: URL, token: String)
    private var descriptor: RustServerDescriptor?

    // Rust keeps the cookie jar independently of the loopback listener.
    // Only the first failure for this listener may replace it.
    func restartIfCurrent(_ endpoint: Endpoint) throws -> Endpoint {
        if descriptor?.token == endpoint.token {
            ahutong_stop_server()
            descriptor = nil
        }
        return try start()
    }

    func start() throws -> Endpoint {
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
    func configureAcademics(postgraduate: Bool, graduateClient: GraduateAcademicClient?) async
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
    func configureAcademics(postgraduate: Bool, graduateClient: GraduateAcademicClient?) async {}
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
    private var isPostgraduate = false
    private var graduateClient: GraduateAcademicClient?
    private let academicSSO: AcademicSSOClient
    private let authenticateGraduate: @MainActor @Sendable (LoginCredentials) async throws -> CampusWebAuthenticationResult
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
        academicSSO: AcademicSSOClient = AcademicSSOClient(),
        campusCardLogin: CampusCardLoginFlow = .shared,
        authenticateGraduate: (@MainActor @Sendable (LoginCredentials) async throws -> CampusWebAuthenticationResult)? = nil,
        authenticate: (@MainActor @Sendable (CampusSessionScope, LoginCredentials) async throws -> CampusWebAuthenticationResult)? = nil
    ) {
        self.qrClient = qrClient
        self.server = server
        self.session = session
        self.sessionStore = sessionStore
        self.credentialStore = credentialStore
        self.refreshCoordinator = refreshCoordinator
        self.authenticate = authenticate ?? { scope, credentials in
            switch scope {
            case .academic:
                try await academicSSO.signIn(credentials, target: .undergraduate)
            case .campusCard:
                try await campusCardLogin.renew(credentials: credentials)
            }
        }
        self.authenticateGraduate = authenticateGraduate ?? { credentials in
            try await academicSSO.signIn(credentials, target: .graduate)
        }
        self.academicSSO = academicSSO
    }

    func configureAcademics(postgraduate: Bool, graduateClient: GraduateAcademicClient?) async {
        isPostgraduate = postgraduate
        self.graduateClient = postgraduate ? graduateClient : nil
    }

    func initialize(cookiesJSON: String) async throws {
        let databaseURL = GuiXuDataStore.applicationDatabaseURL()
        // /init merges into the existing Rust jar. Replace it when installing a student
        // session so a superseded root cookie cannot survive renewal or rollback.
        if let flat = try? JSONDecoder().decode([CampusCookie].self, from: Data(cookiesJSON.utf8)) {
            let scoped = CampusCookieMerger.normalizedStudentCookies(flat)
            let hasAcademicCookies = flat.contains {
                CampusCookieJar.domain($0) == GraduatePortal.host || $0.name == "CASTGC"
            }
            if isPostgraduate || scoped != nil || hasAcademicCookies {
                let seed = String(decoding: try JSONEncoder().encode(scoped ?? flat), as: UTF8.self)
                try await RustPersistenceCoordinator.shared.configure(databaseURL: databaseURL, replacingCookiesWith: seed)
                return
            }
        }
        try await RustPersistenceCoordinator.shared.configure(databaseURL: databaseURL)
        let body = try JSONEncoder().encode(["cookies_json": cookiesJSON])
        _ = try await request(path: "/init", method: "POST", body: body)
    }

    func dumpCookies() async throws -> String {
        try await cookiesFlat()
    }

    func cookiesFlat() async throws -> String {
        let data = try await DiagnosticLog.$suppressNetworkCapture.withValue(true) {
            try await request(path: "/cookies/dump")
        }
        let cookies = try RustCookieSnapshot.decode(data)
        return String(decoding: try JSONEncoder().encode(cookies), as: UTF8.self)
    }

    private func graduateRead<T: Sendable>(
        _ query: (GraduateAcademicClient) async throws -> T
    ) async throws -> T {
        try await withSession(scope: .academic, retryPolicy: .safeRead) {
            guard let graduateClient else { throw CampusCoreError.unauthorized }
            return try await query(graduateClient)
        }
    }

    func schedule() async throws -> [Course] {
        if isPostgraduate { return try await graduateRead { try await $0.courses(next: false) } }
        let data = try await authenticatedRequest(path: "/schedule")
        return try JSONDecoder().decode([Course].self, from: data)
    }

    func nextSchedule() async throws -> [Course] {
        if isPostgraduate { return try await graduateRead { try await $0.courses(next: true) } }
        let data = try await authenticatedRequest(path: "/schedule/next")
        return try JSONDecoder().decode([Course].self, from: data)
    }

    func currentWeek() async throws -> Int {
        if isPostgraduate { return try await GraduateAcademicClient.currentWeek() }
        let data = try await authenticatedRequest(path: "/schedule/current-week")
        return try TeachingWeekParser.parse(data)
    }

    func exams() async throws -> [CampusExam] {
        guard !isPostgraduate else { throw CampusCoreError.campus("研究生教务暂不支持考试安排") }
        let data = try await authenticatedRequest(path: "/exam")
        return try JSONDecoder().decode([CampusExam].self, from: data)
    }

    func grades() async throws -> CampusGradeReport {
        if isPostgraduate { return try await graduateRead { try await $0.grades() } }
        return try gradeParser.parse(try await authenticatedRequest(path: "/grade"))
    }

    func grades(studentID: String) async throws -> CampusGradeReport {
        if isPostgraduate { return try await grades() }
        let encoded = studentID.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? studentID
        return try gradeParser.parse(try await authenticatedRequest(path: "/grade?student_id=\(encoded)"))
    }

    func gradeProfiles() async throws -> [CampusGradeStudentProfile] {
        if isPostgraduate { return [] }
        let data = try await authenticatedRequest(path: "/grade/profiles")
        return try JSONDecoder().decode([CampusGradeStudentProfile].self, from: data)
    }

    func gradeRank(studentID: String) async throws -> CampusGradeRankInfo? {
        if isPostgraduate { return nil }
        let encoded = studentID.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? studentID
        let data = try await authenticatedRequest(path: "/grade/rank?student_id=\(encoded)")
        return try JSONDecoder().decode(CampusGradeRankInfo.self, from: data)
    }

    func cardBalance() async throws -> Double {
        try await cardBalance(allowsInteractiveLogin: false)
    }

    func cardBalance(allowsInteractiveLogin _: Bool) async throws -> Double {
        let observed = await refreshCoordinator.revision(scope: .campusCard)
        if let snapshot = try await sessionStore.load(), CampusCookieSnapshotPolicy.isFlat(snapshot.cookiesJSON) {
            // A working first-party session can still serve the balance while the local SDK is unavailable.
            do {
                let value = try await qrClient.balance(cookiesJSON: snapshot.cookiesJSON)
                try Task.checkCancellation()
                try await refreshCoordinator.checkAccount(observed)
                return value
            } catch {
                try Task.checkCancellation()
                if error is CancellationError || (error as? URLError)?.code == .cancelled { throw error }
            }
        }
        try await refreshCoordinator.checkAccount(observed)
        return try await withSession(scope: .campusCard, retryPolicy: .safeRead) {
            let data = try await request(path: "/ycard/balance", timeout: 12)
            return try cardParser.balance(from: data)
        }
    }

    func cardQRCode() async throws -> String {
        guard let snapshot = try await sessionStore.load() else { throw CampusCoreError.credentialsUnavailable }
        let revision = await refreshCoordinator.revision(scope: .campusCard)
        let payload = try await CampusCardQRRecovery.payload {
            try await self.firstPartyQRCode(expectedUser: snapshot.user)
        } fallback: {
            guard (try await self.sessionStore.load())?.user == snapshot.user else { throw CancellationError() }
            let observed = await self.refreshCoordinator.revision(scope: .campusCard)
            let payload = try self.cardParser.qrPayload(from: await self.request(path: "/ycard/qrcode", timeout: 12))
            // A valid code can be shown while the shared cookie writer is busy.
            // Account and revision are checked again inside the queued write.
            Task { try? await self.persistCookies(scope: .campusCard, observed: observed) }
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
        // /ycard/refresh_token authenticates through ycard's neusoftCas redirect to one.ahu.edu.cn (CAS).
        let data = try await authenticatedRequest(
            path: "/ycard/refresh_token",
            method: "POST",
            retryPolicy: .safeRead,
            scope: .academic
        )
        let response = try JSONDecoder().decode(CampusCardTokenResponse.self, from: data)
        guard !response.accessToken.isEmpty else { throw CampusCoreError.invalidResponse }
        return response.accessToken
    }

    func refreshSession(scope: CampusSessionScope) async throws {
        try await refreshSession(scope: scope, allowsInteractiveLogin: true)
    }

    func refreshSession(scope: CampusSessionScope, allowsInteractiveLogin _: Bool) async throws {
        let revision = await refreshCoordinator.revision(scope: scope)
        guard let snapshot = try await sessionStore.load() else {
            try await refreshCoordinator.checkAccount(revision)
            if scope == .academic { await postNotification(.campusReauthenticationRequired) }
            throw CampusCoreError.credentialsUnavailable
        }
        let result: CampusWebAuthenticationResult
        do {
            try await refreshCoordinator.checkAccount(revision)
            if scope == .academic, let resumed = try await academicSSO.resume(snapshot) {
                result = resumed
            } else {
                try Task.checkCancellation()
                try await refreshCoordinator.checkAccount(revision)
                guard let credentials = try await credentialStore.credentials(for: snapshot.user.studentID) else {
                    try await refreshCoordinator.checkAccount(revision)
                    if scope == .academic { await postNotification(.campusReauthenticationRequired) }
                    throw CampusCoreError.credentialsUnavailable
                }
                if scope == .campusCard {
                    let active = try await CampusForegroundReadiness.waitForActiveApp()
                    guard CampusCardAutomaticLoginPolicy.canAttempt(
                        snapshot: snapshot, credentials: credentials, isActive: active
                    ) else { throw CampusWebAuthenticationError.inactive }
                }
                try await refreshCoordinator.checkAccount(revision)
                if scope == .academic && snapshot.user.isPostgraduate {
                    result = try await authenticateGraduate(credentials)
                } else {
                    result = try await authenticate(scope, credentials)
                }
            }
            if scope == .academic, snapshot.user.isPostgraduate != (result.graduatePortal != nil) {
                throw GraduatePortalError.studentRequired
            }
        } catch let error as CampusWebAuthenticationError where scope == .academic &&
            [.interactionRequired, .deviceRejected, .academicFormUnavailable].contains(error) {
            if snapshot.user.isPostgraduate { throw GraduatePortalError.verificationRequired }
            throw CampusCoreError.campus("需要校方验证，请在「设置」中选择「重新登录」并使用校方网页验证")
        } catch CampusWebAuthenticationError.credentialsRejected where scope == .academic {
            try await refreshCoordinator.checkAccount(revision)
            guard (try await sessionStore.load())?.user == snapshot.user else { throw CancellationError() }
            await invalidateStoredSession()
            throw CampusCoreError.credentialsRejected
        }

        // Authentication has its own cookie jar. Commit only to the original account.
        try Task.checkCancellation()
        try await refreshCoordinator.serializeCookieWrite(observed: revision, scope: scope) { [self] in
            try await installRenewedSession(result, scope: scope, expectedUser: snapshot.user)
        }
    }

    private func installRenewedSession(
        _ result: CampusWebAuthenticationResult, scope: CampusSessionScope, expectedUser: User
    ) async throws {
        guard let current = try await sessionStore.load(), current.user == expectedUser else {
            throw CancellationError()
        }
        let existing = try JSONDecoder().decode([CampusCookie].self, from: Data(current.cookiesJSON.utf8))
        let merged = result.sessionCookies(merging: existing)
        let cookies = String(decoding: try JSONEncoder().encode(merged), as: UTF8.self)
        do {
            try await initialize(cookiesJSON: cookies)
            if scope != .academic || !expectedUser.isPostgraduate {
                try await validateSession(scope: scope)
            }
            let validatedCookies = try await dumpCookies()
            guard (try await sessionStore.load())?.user == expectedUser else { throw CancellationError() }
            try await sessionStore.save(CampusSessionSnapshot(user: expectedUser, cookiesJSON: validatedCookies))
            if scope == .academic, expectedUser.isPostgraduate, let portal = result.graduatePortal {
                isPostgraduate = true
                graduateClient = GraduateAcademicClient(portal: portal, cookies: result.cookies, transport: academicSSO.transport)
            }
        } catch {
            await restoreCurrentCookies()
            throw error
        }
    }

    func validateSession(scope: CampusSessionScope) async throws {
        switch scope {
        case .academic:
            if isPostgraduate {
                guard graduateClient != nil else { throw CampusCoreError.unauthorized }
                return
            }
            let data = try await request(path: "/schedule/current-week")
            _ = try TeachingWeekParser.parse(data)
        case .campusCard:
            // A slow balance endpoint must not gate the payment code after renewal.
            _ = try cardParser.qrPayload(from: try await request(path: "/ycard/qrcode"))
        }
    }

    func invalidateStoredSession() async {
        await configureAcademics(postgraduate: false, graduateClient: nil)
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

    private func persistCookies(
        scope: CampusSessionScope, observed: SessionRefreshCoordinator.Revision
    ) async throws {
        try await refreshCoordinator.updateCookies(scope: scope, observed: observed) { [self] in
            try await persistSessionCookies()
        }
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
        try await withSession(scope: scope, retryPolicy: retryPolicy ?? .automatic(forHTTPMethod: method)) {
            try await request(path: path, method: method, body: body, timeout: timeout)
        }
    }

    // Validate business responses before persisting cookies. An HTTP 200 may still mean login expired.
    private func withSession<Value: Sendable>(
        scope: CampusSessionScope, retryPolicy: CampusRequestRetryPolicy,
        read: () async throws -> Value
    ) async throws -> Value {
        let revision = await refreshCoordinator.revision(scope: scope)
        do {
            let data = try await read()
            try await refreshCoordinator.checkAccount(revision)
            try? await persistCookies(scope: scope, observed: revision)
            return data
        } catch CampusCoreError.unauthorized {
            try await refreshCoordinator.refresh(scope: scope, observedRevision: revision) { [self] in
                try await self.refreshSession(scope: scope)
            }
            guard retryPolicy.allowsAutomaticRetry else {
                throw CampusCoreError.unauthorized
            }
            let renewed = await refreshCoordinator.revision(scope: scope)
            try await refreshCoordinator.checkAccount(revision)
            do {
                let data = try await read()
                try await refreshCoordinator.checkAccount(revision)
                try? await persistCookies(scope: scope, observed: renewed)
                return data
            } catch CampusCoreError.unauthorized {
                AppDiagnostics.shared.report(.sessionRefreshFailed, stage: .refresh, error: CampusCoreError.unauthorized, scope: scope)
                // A second expired response is still not evidence of a wrong
                // password (CAS and downstream services can expire separately).
                throw CampusCoreError.sessionRefreshDeferred
            }
        }
    }

    private func request(path: String, method: String = "GET", body: Data? = nil, timeout: TimeInterval = 60) async throws -> Data {
        let service = try await server.start()
        let revision = await refreshCoordinator.revision()
        do {
            return try await send(to: service, path: path, method: method, body: body, timeout: timeout)
        } catch let error as URLError where error.code == .cannotConnectToHost || error.code == .networkConnectionLost {
            try Task.checkCancellation()
            let endpoint = error.code == .cannotConnectToHost
                ? try await server.restartIfCurrent(service) : try await server.start()
            // Only replay reads, once. No campus HTTP response, timeout or payment write enters this retry.
            guard method == "GET" else { throw error }
            try await refreshCoordinator.checkAccount(revision)
            try Task.checkCancellation()
            return try await send(to: endpoint, path: path, method: method, body: body, timeout: timeout)
        }
    }

    private func send(
        to service: RustLocalServer.Endpoint, path: String, method: String, body: Data?, timeout: TimeInterval
    ) async throws -> Data {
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
