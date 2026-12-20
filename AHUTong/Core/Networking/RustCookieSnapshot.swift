import Foundation

// The SDK's flat export guesses a domain when Set-Cookie omits Domain. Its native
// export keeps the resolved host and path, including for redirects between campus services.
enum RustCookieSnapshot {
    private struct Envelope: Decodable { let cookies: String }

    static func decode(_ data: Data, now: Date = Date()) throws -> [CampusCookie] {
        let dump = try JSONDecoder().decode(Envelope.self, from: data).cookies
        let cookies = try dump.split(whereSeparator: \.isNewline).compactMap { line -> CampusCookie? in
            guard let item = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  let domain = item["domain"] as? [String: String],
                  let host = domain["HostOnly"] ?? domain["Suffix"],
                  let path = (item["path"] as? [Any])?.first as? String,
                  let raw = item["raw_cookie"] as? String else { throw CampusCoreError.invalidResponse }

            // The native dump includes expired entries. Never resurrect one on restore.
            if let expiry = item["expires"] as? [String: String], let text = expiry["AtUtc"] {
                guard let date = (try? Date.ISO8601FormatStyle().parse(text))
                        ?? (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(text)),
                      date > now else { return nil }
            } else if item["expires"] as? String != "SessionEnd" {
                throw CampusCoreError.invalidResponse
            }

            var origin = URLComponents()
            origin.scheme = "https"
            origin.host = host
            origin.path = path
            guard !host.isEmpty, let url = origin.url,
                  let cookie = HTTPCookie.cookies(withResponseHeaderFields: ["Set-Cookie": raw], for: url).first,
                  !cookie.value.isEmpty else { return nil }
            return CampusCookie(name: cookie.name, value: cookie.value, domain: host, path: path,
                                secure: cookie.isSecure, httpOnly: cookie.isHTTPOnly)
        }
        return CampusCookieMerger.normalizedStudentCookies(cookies) ?? cookies
    }
}
