import Foundation

/// Only the school's CAS endpoint may receive form fields. Preserve the portal's
/// service identifier exactly, including the legacy http identifier for GMIS.
struct CampusCASForm {
    static let device = URL(string: "https://one.ahu.edu.cn/cas/device")!
    let action: URL
    let token: String
    let execution: String

    struct Fields {
        let encoded: String
        let userLength: Int
        let passwordLength: Int

        var values: [String: String] {
            ["rsa": encoded, "ul": String(userLength), "pl": String(passwordLength)]
        }
    }

    init(_ page: AcademicPortalPage, at url: URL, target: AcademicSSOClient.Target) throws {
        guard let action = page.loginAction, let token = page.loginToken, !token.isEmpty,
              let resolved = URL(string: action, relativeTo: url)?.absoluteURL,
              var parts = URLComponents(url: resolved, resolvingAgainstBaseURL: false),
              Self.isLogin(url), Self.isLogin(resolved) else { throw CampusWebAuthenticationError.academicFormUnavailable }
        if parts.percentEncodedQuery == nil {
            parts.percentEncodedQuery = URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedQuery
        }
        let services = parts.queryItems?.filter { $0.name == "service" } ?? []
        guard services.count == 1, let service = services.first?.value.flatMap(URL.init(string:)),
              Self.isIntendedService(service, target: target), let destination = parts.url else {
            throw CampusWebAuthenticationError.blockedNavigation
        }
        self.action = destination
        self.token = token
        execution = page.loginExecution ?? "e1s1"
    }

    static func isLogin(_ url: URL) -> Bool {
        CampusWebNavigationPolicy.isAllowed(url, scope: .academic) && url.host?.lowercased() == "one.ahu.edu.cn"
            && url.path(percentEncoded: true).range(of: #"^/cas/login(?:;jsessionid=[A-Za-z0-9._-]+)?/?$"#,
                                                    options: .regularExpression) != nil
    }

    private static func isIntendedService(_ url: URL, target: AcademicSSOClient.Target) -> Bool {
        guard url.query == nil, url.fragment == nil else { return false }
        if target == .graduate { return GraduatePortal.isCallback(GraduatePortal.upgradedCallback(url) ?? url) }
        return CampusWebNavigationPolicy.isAllowed(url, scope: .academic) &&
            url.host == target.entry.host && url.path == target.entry.path
    }

    func fields(for credentials: LoginCredentials) throws -> Fields {
        let value = credentials.studentID + credentials.password + token
        guard !value.utf8.contains(0), value.utf8.count <= 8192,
              let pointer = value.withCString({ ahutong_cas_form_value($0) }) else {
            throw CampusWebAuthenticationError.invalidResponse
        }
        defer { ahutong_free_string(pointer) }
        return Fields(encoded: String(cString: pointer), userLength: credentials.studentID.utf16.count,
                      passwordLength: credentials.password.utf16.count)
    }

    func submission(_ fields: Fields) -> [String: String] {
        var result = fields.values
        result["lt"] = token
        result["execution"] = execution
        result["_eventId"] = "submit"
        return result
    }

    static func body(_ fields: [String: String]) throws -> Data {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        let encoded = try fields.sorted { $0.key < $1.key }.map { key, value in
            guard let escaped = value.addingPercentEncoding(withAllowedCharacters: allowed) else {
                throw CampusWebAuthenticationError.invalidResponse
            }
            return "\(key)=\(escaped)"
        }
        return Data(encoded.joined(separator: "&").utf8)
    }
}
