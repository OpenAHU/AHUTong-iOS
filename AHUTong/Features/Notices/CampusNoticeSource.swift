import Foundation
import libxml2

enum NoticeChannel: String, CaseIterable, Codable, Identifiable, Sendable {
    case campus, academic, graduate
    var id: String { rawValue }

    var title: String {
        switch self {
        case .campus: "学校"
        case .academic: "教务处"
        case .graduate: "研究生院"
        }
    }

    var page: URL {
        switch self {
        case .campus: URL(string: "https://www.ahu.edu.cn/15046/list.htm")!
        case .academic: URL(string: "https://jwc.ahu.edu.cn/10314/list.htm")!
        case .graduate: URL(string: "https://graschool.ahu.edu.cn/9577/list.htm")!
        }
    }

    func isList(_ url: URL) -> Bool {
        guard url.scheme == "https", url.host == page.host, url.port == nil,
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil else { return false }
        if url.path(percentEncoded: true) == page.path { return true }
        return self == .graduate && url.path(percentEncoded: true) == "/9577/listm.htm"
    }

    func article(_ href: String) -> URL? {
        if self == .graduate, href.hasPrefix("https://www.ahu.edu.cn/") {
            return NoticeChannel.campus.article(href)
        }
        guard let url = URL(string: href, relativeTo: page)?.absoluteURL,
              url.scheme == "https", url.host == page.host, url.user == nil, url.password == nil, url.port == nil,
              url.query == nil, url.fragment == nil,
              let path = url.path(percentEncoded: true).wholeMatch(of: #/\/[0-9]{4}\/[0-9]{4}\/c([0-9]+)a[0-9]+\/page(m?)\.htm/#)
        else { return nil }
        if self == .academic && path.1 != "10314" { return nil }
        if self == .graduate && path.1 != "9577" { return nil }
        if self != .graduate && !path.2.isEmpty { return nil }
        return url
    }
}

struct CampusNotice: Identifiable, Equatable, Codable, Sendable {
    let title: String
    let date: String
    let url: URL
    var id: URL { url }
}

struct CampusNoticeSource: Sendable {
    let transport: any NetworkTransport

    init(transport: any NetworkTransport = AcademicHTTPTransport()) { self.transport = transport }

    func fetch(_ channel: NoticeChannel,
               render: @MainActor @Sendable (NoticeChannel) async throws -> [CampusNotice] = {
                   let renderer = NoticeListRenderer(channel: $0)
                   // WKWebView holds its navigation delegate weakly, including across redirects.
                   defer { withExtendedLifetime(renderer) {} }
                   return try await renderer.load()
               }) async throws -> [CampusNotice] {
        var request = URLRequest(url: channel.page, timeoutInterval: 14)
        request.httpShouldHandleCookies = false
        request.setValue("text/html", forHTTPHeaderField: "Accept")
        let (data, response) = try await transport.data(for: request)
        try Task.checkCancellation()
        guard let url = response.url, channel.isList(url) else { throw CampusWebError.invalidResponse }
        if response.statusCode == 412, channel != .campus { return try await render(channel) }
        guard response.statusCode == 200 else {
            throw NetworkError.unacceptableStatusCode(response.statusCode)
        }
        return try Self.parse(data, channel: channel)
    }

    static func parse(_ data: Data, channel: NoticeChannel) throws -> [CampusNotice] {
        guard !data.isEmpty, data.count <= 2_000_000 else { throw CampusWebError.invalidResponse }
        let options = HTML_PARSE_NONET.rawValue | HTML_PARSE_NOERROR.rawValue | HTML_PARSE_NOWARNING.rawValue
        let document = data.withUnsafeBytes {
            htmlReadMemory($0.bindMemory(to: CChar.self).baseAddress, Int32(data.count), nil, "UTF-8", Int32(options))
        }
        guard let document else { throw CampusWebError.invalidResponse }
        defer { xmlFreeDoc(document) }
        guard let context = xmlXPathNewContext(document) else { throw CampusWebError.invalidResponse }
        defer { xmlXPathFreeContext(context) }
        func nodes(_ path: String, under node: xmlNodePtr? = nil) -> [xmlNodePtr] {
            context.pointee.node = node ?? xmlDocGetRootElement(document)
            guard let result = xmlXPathEvalExpression(path, context) else { return [] }
            defer { xmlXPathFreeObject(result) }
            guard let set = result.pointee.nodesetval?.pointee, let items = set.nodeTab else { return [] }
            return (0..<min(100, Int(set.nodeNr))).compactMap { items[$0] }
        }
        func text(_ node: xmlNodePtr?) -> String {
            guard let node, let buffer = xmlBufferCreate() else { return "" }
            defer { xmlBufferFree(buffer) }
            guard xmlNodeBufGetContent(buffer, node) == 0, let content = xmlBufferContent(buffer) else { return "" }
            return String(cString: content).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        }
        let graduate = channel == .graduate
        let rows = nodes(graduate ? "//ul[contains(@class,'wp_article_list')]/li[contains(@class,'list_item')]"
                                  : "//ul[contains(@class,'news_list') and contains(@class,'list2')]/li[contains(@class,'news')]")
        let titleClass = graduate ? "Article_Title" : "news_title"
        let dateClass = graduate ? "Article_PublishDate" : "news_meta"
        var seen = Set<URL>()
        var notices = [CampusNotice]()
        for row in rows {
            guard let anchor = nodes(".//span[contains(@class,'\(titleClass)')]//a[@href]", under: row).first,
                  let url = channel.article(text(nodes("./@href", under: anchor).first)) else { continue }
            let attr = text(nodes("./@title", under: anchor).first)
            let title = attr.isEmpty ? text(anchor) : attr
            let date = text(nodes(".//span[contains(@class,'\(dateClass)')]", under: row).first)
            guard !title.isEmpty, title.count <= 512, date.wholeMatch(of: /[0-9]{4}-[0-9]{2}-[0-9]{2}/) != nil,
                  seen.insert(url).inserted else { continue }
            notices.append(.init(title: title, date: date, url: url))
        }
        guard !notices.isEmpty else { throw CampusWebError.invalidResponse }
        return notices
    }
}
