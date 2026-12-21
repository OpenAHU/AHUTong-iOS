import Foundation
import libxml2

/// Inspect CAS and GMIS pages without running scripts or loading subresources.
struct AcademicPortalPage {
    private(set) var title = ""
    private(set) var frames: [String] = []
    private(set) var body = ""
    private var blocked = false
    private(set) var loginAction: String?
    private(set) var loginToken: String?
    private(set) var loginExecution: String?
    private(set) var rejectionMessage: String?

    init(_ data: Data) throws {
        guard !data.isEmpty, data.count <= 4_000_000 else { throw CampusWebAuthenticationError.invalidResponse }
        let options = HTML_PARSE_NONET.rawValue | HTML_PARSE_NOERROR.rawValue | HTML_PARSE_NOWARNING.rawValue
        let document = data.withUnsafeBytes { bytes in
            htmlReadMemory(bytes.bindMemory(to: CChar.self).baseAddress, Int32(data.count), nil, "UTF-8", Int32(options))
        }
        guard let document else { throw CampusWebAuthenticationError.invalidResponse }
        defer { xmlFreeDoc(document) }
        guard let root = xmlDocGetRootElement(document) else { throw CampusWebAuthenticationError.invalidResponse }
        read(root, inBody: false)
        title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        body = body.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private mutating func read(_ node: xmlNodePtr, inBody: Bool, inLogin: Bool = false, inError: Bool = false) {
        let element = node.pointee
        if element.type == XML_TEXT_NODE, let text = element.content, inBody {
            let value = String(cString: text)
            body += value
            if inError { rejectionMessage = (rejectionMessage ?? "") + value }
            return
        }
        guard element.type == XML_ELEMENT_NODE, let tag = element.name else { return }
        let name = String(cString: tag)
        if ["script", "style", "template", "noscript"].contains(name) { return }
        var attributes: [String: String] = [:]
        var attribute = element.properties
        while let item = attribute?.pointee {
            defer { attribute = item.next }
            guard let key = item.name, let value = item.children?.pointee.content else { continue }
            attributes[String(cString: key)] = String(cString: value)
        }
        let id = attributes["id"]?.lowercased()
        let login = name == "form" && id == "loginform"
        if login { loginAction = attributes["action"] ?? "" }
        if inLogin && name == "input" {
            switch attributes["name"] {
            case "lt": loginToken = attributes["value"]
            case "execution": loginExecution = attributes["value"]
            default: break
            }
        }
        if login || id == "errorinfo" || (name == "input" && attributes["type"]?.lowercased() == "password") {
            blocked = true
        }
        if (name == "iframe" || name == "frame"), let src = attributes["src"] { frames.append(src) }
        if name == "title", let text = element.children?.pointee.content { title = String(cString: text) }
        var child = element.children
        while let item = child {
            read(item, inBody: inBody || name == "body", inLogin: inLogin || login, inError: inError || id == "errormsg")
            child = item.pointee.next
        }
    }

    func homeURL(index: URL, portal: GraduatePortal) -> URL? {
        guard !blocked, title == "学生端" else { return nil }
        return frames.compactMap { URL(string: $0, relativeTo: index)?.absoluteURL }
            .first(where: portal.accepts(home:))
    }

    var isStudentHome: Bool {
        !blocked && !body.isEmpty && !title.contains("错误")
            && !["教师端", "导师端", "请选择角色", "统一身份认证"].contains(where: { body.contains($0) || title.contains($0) })
    }
}
