import Foundation

/// Redirects and cookies are handled per academic session. Ticket URLs and page bodies stay out of diagnostics.
struct AcademicHTTPTransport: NetworkTransport {
    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForResource = 25
        return URLSession(configuration: config)
    }()

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        do {
            let (data, response) = try await Self.session.data(for: request, delegate: CampusRedirectBlockingDelegate())
            guard let http = response as? HTTPURLResponse, http.url == request.url else {
                throw CampusWebAuthenticationError.invalidResponse
            }
            return (data, http)
        } catch let error as URLError {
            // Discard the failing URL, which may contain a service ticket.
            throw URLError(error.code)
        }
    }
}

struct AcademicCookies: Sendable {
    private(set) var values: [CampusCookie]

    init(_ cookies: [CampusCookie]) { values = cookies }

    func attach(to request: inout URLRequest) {
        request.httpShouldHandleCookies = false
        guard let url = request.url else { return }
        let header = values.filter {
            $0.matches(url) && ($0.name != "CASTGC" || url.host == "one.ahu.edu.cn")
        }.sorted { ($0.path?.count ?? 0) > ($1.path?.count ?? 0) }
            .map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
        request.setValue(header.isEmpty ? nil : header, forHTTPHeaderField: "Cookie")
    }

    mutating func receive(_ response: HTTPURLResponse, for url: URL) {
        guard let host = url.host?.lowercased(), response.url == url else { return }
        let fields = response.allHeaderFields.reduce(into: [String: String]()) { result, field in
            if let name = field.key as? String { result[name] = String(describing: field.value) }
        }
        let received = HTTPCookie.cookies(withResponseHeaderFields: fields, for: url)
        CampusCookieResponsePolicy.merge(received, into: &values, identityIsAllowed: { cookie in
            if cookie.name == "CASTGC", host != "one.ahu.edu.cn" { return false }
            let domain = Self.domain(cookie)
            return domain == host || domain == "ahu.edu.cn" && host.hasSuffix(".ahu.edu.cn")
        })
        // Match the HTTPS-only policy used when importing WebKit cookies.
        values = values.map { cookie in
            guard cookie.secure != true else { return cookie }
            return CampusCookie(name: cookie.name, value: cookie.value, domain: cookie.domain,
                                path: cookie.path, secure: true, httpOnly: cookie.httpOnly)
        }
    }

    static func domain(_ cookie: CampusCookie) -> String {
        cookie.domain.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()
    }
}

struct AcademicSSOClient: Sendable {
    enum Target: Sendable {
        case undergraduate, graduate
        var entry: URL { self == .graduate ? GraduatePortal.entry : CampusWebNavigationPolicy.academicEntryURL }
    }

    let transport: any NetworkTransport

    init(transport: any NetworkTransport = AcademicHTTPTransport()) {
        self.transport = transport
    }

    /// Only the existing central session is reused. Never authenticate another portal to discover an account on renewal.
    func resume(_ snapshot: CampusSessionSnapshot) async throws -> CampusWebAuthenticationResult? {
        guard let saved = try? JSONDecoder().decode([CampusCookie].self, from: Data(snapshot.cookiesJSON.utf8)) else { return nil }
        let central = saved.filter {
            AcademicCookies.domain($0) == "one.ahu.edu.cn"
                || ($0.name == "CASTGC" && AcademicCookies.domain($0) == "ahu.edu.cn")
        }
        guard central.contains(where: { $0.name == "CASTGC" && !$0.value.isEmpty && $0.matches(Self.casLogin) }) else { return nil }
        guard try await CampusForegroundReadiness.wait() else { throw CampusWebAuthenticationError.inactive }
        let target: Target = snapshot.user.isPostgraduate ? .graduate : .undergraduate
        return try await open(target, from: target.entry, cookies: central)
    }

    private static let casLogin = URL(string: "https://one.ahu.edu.cn/cas/login")!

    /// Called after the user presses Login, or after session reuse has failed for a known account.
    func signIn(_ credentials: LoginCredentials, target: Target, detectGraduate: Bool = false) async throws -> CampusWebAuthenticationResult {
        guard !credentials.studentID.isEmpty, !credentials.password.isEmpty else {
            throw CampusWebAuthenticationError.credentialsUnavailable
        }
        guard try await CampusForegroundReadiness.wait() else { throw CampusWebAuthenticationError.inactive }
        guard let session = try await open(target, from: target.entry, cookies: [],
                                           credentials: credentials, detectGraduate: detectGraduate) else {
            throw CampusWebAuthenticationError.interactionRequired
        }
        return session
    }

    /// Session reuse and WebKit callbacks omit credentials and can only issue GETs.
    func open(_ initial: Target, from start: URL, cookies: [CampusCookie],
              credentials: LoginCredentials? = nil, detectGraduate: Bool = false) async throws -> CampusWebAuthenticationResult? {
        var target = initial
        let host = target == .graduate ? GraduatePortal.host : "jw.ahu.edu.cn"
        var jar = AcademicCookies(cookies.filter {
            ["one.ahu.edu.cn", host, "ahu.edu.cn"].contains(AcademicCookies.domain($0))
        })
        var url = start
        var resumed = false
        var submitted = false
        var tickets = Set<URL>()
        let deadline = ContinuousClock.now.advanced(by: .seconds(credentials == nil ? 25 : 55))
        for _ in 0..<12 {
            try Task.checkCancellation()
            if target == .graduate, let secure = GraduatePortal.upgradedCallback(url) { url = secure }
            guard CampusWebNavigationPolicy.isAllowed(url, scope: .academic) else {
                throw CampusWebAuthenticationError.blockedNavigation
            }
            if GraduatePortal.isCASLanding(url) {
                guard !resumed else { return nil }
                resumed = true
                url = target.entry
                continue
            }
            let central = CampusCASForm.isLogin(url)
            let student = target == .graduate ? GraduatePortal(index: url) : nil
            let bachelorHome = target == .undergraduate && CampusWebNavigationPolicy.isSuccess(url, scope: .academic)
            let canSwitch = detectGraduate && submitted && target == .undergraduate
            if canSwitch && GraduatePortal.shouldTryAfterUndergraduate(url, status: 200) {
                target = .graduate
                url = target.entry
                continue
            }
            guard central || student != nil || bachelorHome ||
                (target == .graduate ? GraduatePortal.isCallback(url) : url.host == target.entry.host && url.path == target.entry.path)
            else { return nil }
            if Self.hasTicket(url), !tickets.insert(url).inserted {
                if target == .graduate { throw GraduatePortalError.redirectFailed }
                throw CampusWebAuthenticationError.invalidResponse
            }
            var (data, http) = try await request(url, jar: &jar, deadline: deadline)
            if canSwitch && [401, 403].contains(http.statusCode) && url.host == "jw.ahu.edu.cn" {
                target = .graduate
                url = target.entry
                continue
            }
            if central, http.statusCode == 200, let credentials, !submitted {
                let form = try CampusCASForm(AcademicPortalPage(data), at: url, target: target)
                let fields = try form.fields(for: credentials)
                try await verifyDevice(fields, jar: &jar, deadline: deadline)
                submitted = true
                url = form.action
                (data, http) = try await request(url, fields: form.submission(fields), jar: &jar, deadline: deadline)
                // 307/308 would replay the password-bearing request. Never follow those redirects.
                if [307, 308].contains(http.statusCode) { throw CampusWebAuthenticationError.interactionRequired }
            }
            if [301, 302, 303, 307, 308].contains(http.statusCode) {
                guard let location = http.value(forHTTPHeaderField: "Location"),
                      let next = URL(string: location, relativeTo: url)?.absoluteURL else {
                    throw CampusWebAuthenticationError.invalidResponse
                }
                url = next
                continue
            }
            if http.statusCode == 412 { throw CampusWebAuthenticationError.interactionRequired }
            if [401, 403].contains(http.statusCode) { return nil }
            guard http.statusCode == 200 else { throw NetworkError.unacceptableStatusCode(http.statusCode) }
            if central {
                guard submitted else { return nil }
                let message = try AcademicPortalPage(data).rejectionMessage
                if AcademicLoginFailurePolicy.error(for: message) == .credentialsRejected {
                    throw CampusWebAuthenticationError.credentialsRejected
                }
                if !resumed, jar.values.contains(where: { $0.name == "CASTGC" && $0.matches(Self.casLogin) }) {
                    resumed = true
                    url = target.entry
                    continue
                }
                return nil
            }
            if CampusSessionExpiryDetector.isExpired(response: http, data: data) { return nil }
            if let student {
                guard let home = try AcademicPortalPage(data).homeURL(index: url, portal: student) else { return nil }
                let (document, response) = try await request(home, jar: &jar, deadline: deadline)
                if response.statusCode == 412 { throw CampusWebAuthenticationError.interactionRequired }
                if response.statusCode >= 500 { throw NetworkError.unacceptableStatusCode(response.statusCode) }
                guard response.statusCode == 200, !CampusSessionExpiryDetector.isExpired(response: response, data: document),
                      try AcademicPortalPage(document).isStudentHome else { return nil }
            } else if !bachelorHome { return nil }
            guard !jar.values.isEmpty || student?.hasSessionPath == true else { return nil }
            guard credentials == nil || submitted else { return nil }
            let verified = jar.values.filter { student == nil || AcademicCookies.domain($0) != "jw.ahu.edu.cn" }
            return CampusWebAuthenticationResult(credentials: credentials, cookies: verified, graduatePortal: student)
        }
        throw CampusWebAuthenticationError.invalidResponse
    }

    private func verifyDevice(_ fields: CampusCASForm.Fields, jar: inout AcademicCookies,
                              deadline: ContinuousClock.Instant) async throws {
        struct Reply: Decodable { let info: String }
        func status(_ values: [String: String], jar: inout AcademicCookies) async throws -> String {
            let (data, response) = try await request(CampusCASForm.device, fields: values, jar: &jar, deadline: deadline)
            if response.statusCode >= 500 { throw NetworkError.unacceptableStatusCode(response.statusCode) }
            guard response.statusCode == 200, let reply = try? JSONDecoder().decode(Reply.self, from: data) else {
                throw CampusWebAuthenticationError.interactionRequired
            }
            return reply.info
        }
        var values = fields.values
        values["method"] = "login"
        switch try await status(values, jar: &jar) {
        case "ok": return
        case "unbind":
            // School's session-only choice. Do not register a trusted device.
            guard try await status(["method": "bind2", "saveDevice": "0"], jar: &jar) == "ok" else {
                throw CampusWebAuthenticationError.interactionRequired
            }
        // Stop on a device rejection, but only an explicit password rejection may erase saved credentials.
        case "nf", "err": throw CampusWebAuthenticationError.deviceRejected
        default: throw CampusWebAuthenticationError.interactionRequired
        }
    }

    static func hasTicket(_ url: URL) -> Bool {
        URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.contains {
            $0.name == "ticket" && $0.value?.isEmpty == false
        } == true
    }

    private func request(_ url: URL, fields: [String: String]? = nil, jar: inout AcademicCookies, deadline: ContinuousClock.Instant) async throws -> (Data, HTTPURLResponse) {
        try Task.checkCancellation()
        let remaining = ContinuousClock.now.duration(to: deadline)
        guard remaining > .zero else { throw URLError(.timedOut) }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData,
                                 timeoutInterval: min(15, Double(remaining.components.seconds) + 1))
        if let fields {
            guard url == CampusCASForm.device || CampusCASForm.isLogin(url) else {
                throw CampusWebAuthenticationError.blockedNavigation
            }
            guard try await CampusForegroundReadiness.wait() else { throw CampusWebAuthenticationError.inactive }
            try Task.checkCancellation()
            request.httpMethod = "POST"
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            request.httpBody = try CampusCASForm.body(fields)
        }
        jar.attach(to: &request)
        let (data, response) = try await transport.data(for: request)
        try Task.checkCancellation()
        guard response.url == url, data.count <= 4_000_000 else { throw CampusWebAuthenticationError.invalidResponse }
        jar.receive(response, for: url)
        return (data, response)
    }
}
