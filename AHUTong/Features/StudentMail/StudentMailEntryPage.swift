import Foundation
import libxml2

/// Inspect the official entry response without executing scripts or loading external resources.
enum StudentMailEntryPage {
    static func redirect(_ data: Data, base: URL, encoding: String? = nil, refresh: String? = nil) -> URL? {
        if let refresh, let url = refreshURL(refresh, base: base) { return url }
        guard !data.isEmpty, data.count <= 2_000_000 else { return nil }
        let options = HTML_PARSE_NONET.rawValue | HTML_PARSE_NOERROR.rawValue | HTML_PARSE_NOWARNING.rawValue
        let document = data.withUnsafeBytes { bytes in
            htmlReadMemory(bytes.bindMemory(to: CChar.self).baseAddress, Int32(data.count), nil, encoding, Int32(options))
        }
        guard let document else { return nil }
        defer { xmlFreeDoc(document) }
        guard let context = xmlXPathNewContext(document) else { return nil }
        defer { xmlXPathFreeContext(context) }
        func contents(_ path: String) -> [String] {
            guard let result = xmlXPathEvalExpression(path, context) else { return [] }
            defer { xmlXPathFreeObject(result) }
            guard let set = result.pointee.nodesetval?.pointee, let nodes = set.nodeTab else { return [] }
            return (0..<min(128, Int(set.nodeNr))).compactMap { index in
                guard let buffer = xmlBufferCreate() else { return nil }
                defer { xmlBufferFree(buffer) }
                guard xmlNodeBufGetContent(buffer, nodes[index]) == 0, let value = xmlBufferContent(buffer) else { return nil }
                return String(cString: value)
            }
        }
        // The provider may quote the URL or encode the separator and quotes as HTML entities.
        let refreshes = contents("//meta[translate(normalize-space(@http-equiv),'ABCDEFGHIJKLMNOPQRSTUVWXYZ','abcdefghijklmnopqrstuvwxyz')='refresh']/@content")
        for value in refreshes {
            if let url = refreshURL(value, base: base) { return url }
        }
        let patterns = [
            #"(?i)\blocation\s*\.\s*(?:replace|assign)\s*\(\s*['"]([^'"]+)['"]\s*\)"#,
            #"(?i)\blocation(?:\s*\.\s*href)?\s*=\s*['"]([^'"]+)['"]\s*(?:;|$)"#
        ]
        for script in contents("//script[not(@src)]") {
            for pattern in patterns {
                guard let expression = try? NSRegularExpression(pattern: pattern) else { continue }
                for match in expression.matches(in: script, range: NSRange(script.startIndex..., in: script)) {
                    guard let range = Range(match.range(at: 1), in: script) else { continue }
                    let value = String(script[range]).replacingOccurrences(of: "&amp;", with: "&")
                        .replacingOccurrences(of: #"\/"#, with: "/")
                        .replacingOccurrences(of: #"\u0026"#, with: "&")
                    if let url = target(value, base: base) { return url }
                }
            }
        }
        return nil
    }

    private static func refreshURL(_ value: String, base: URL) -> URL? {
        guard let prefix = value.range(of: #"(?i)(?:^|;)\s*url\s*=\s*"#, options: .regularExpression) else { return nil }
        let address = value[prefix.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
        return target(address, base: base)
    }

    private static func target(_ raw: String, base: URL) -> URL? {
        guard let url = URL(string: raw.trimmingCharacters(in: .whitespacesAndNewlines), relativeTo: base)?.absoluteURL,
              let target = StudentMailRoutes.mailboxCallback(url) else { return nil }
        return target
    }
}
