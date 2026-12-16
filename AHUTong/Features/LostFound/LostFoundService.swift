import CoreFoundation
import Foundation

private struct ObjectEnvelope<Value: Decodable>: Decodable {
    let code: Int
    let msg: String?
    let object: Value
}

private struct MutationEnvelope: Decodable {
    let code: Int
    let msg: String?
}

private struct PublishPayload: Encodable {
    let imgs: [String] = []
    let linkman: String
    let phone: String
    let typeid: String
    let num1: String?
    let campusid: String
    let title: String
    let state: String
    let auditresult = 1
}

struct CampusLostFoundRemote: LostFoundRemote {
    private let client: CampusAuthenticatedClient
    private let baseURL = URL(string: "https://adwmh.ahu.edu.cn")!

    init(campusAPI: any CampusCoreAPI) {
        client = CampusAuthenticatedClient(campusAPI: campusAPI)
    }

    init(client: CampusAuthenticatedClient) {
        self.client = client
    }

    func catalog() async throws -> LostFoundCatalog {
        async let campusesData = requestData(url: baseURL.appendingPathComponent("lostfound/campus/all"))
        async let typesData = requestData(url: baseURL.appendingPathComponent("lostfound/type/all"))
        let campuses = try JSONDecoder().decode(ObjectEnvelope<[LostFoundCampus]>.self, from: await campusesData)
        let types = try JSONDecoder().decode(ObjectEnvelope<[LostFoundType]>.self, from: await typesData)
        guard Self.readSuccess(campuses.code), Self.readSuccess(types.code) else {
            throw CampusWebError.server((Self.readSuccess(campuses.code) ? types.msg : campuses.msg) ?? "暂时无法读取校区和物品类型")
        }
        return LostFoundCatalog(campuses: campuses.object, types: types.object)
    }

    func page(state: Int, page: Int, size: Int) async throws -> LostFoundPage {
        let url = baseURL.appendingPathComponent("lostfound/all").appendingQueryItems([
            URLQueryItem(name: "pageNo", value: String(page)),
            URLQueryItem(name: "pageSize", value: String(size)),
            URLQueryItem(name: "state", value: String(state))
        ])
        return try Self.decodePage(await requestData(url: url), state: state, page: page, size: size)
    }

    // Legacy posts can omit images, type metadata, or the nested publisher.
    // Keep identifiers as text, including leading zeroes on string IDs.
    static func decodePage(_ data: Data, state: Int, page: Int, size: Int) throws -> LostFoundPage {
        typealias Object = [String: Any]
        func text(_ raw: Any?) -> String? {
            if let value = raw as? String {
                let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                return trimmed.isEmpty ? nil : trimmed
            }
            guard let number = raw as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                  let value = Int64(number.stringValue) else { return nil }
            return String(value)
        }
        func item(_ raw: Any) -> LostFoundItem? {
            guard let post = raw as? Object, let id = text(post["id"]) else { return nil }
            let publisher = post["pubuser"] as? Object
            let publisherID = text(publisher?["idNumber"]) ?? text(post["createuser"])
            let author = publisherID == nil && publisher == nil ? nil : LostFoundUser(idNumber: publisherID, userName: text(publisher?["userName"]))
            let kind = post["lostType"] as? Object
            let typeID = text(post["typeid"]) ?? text(kind?["typeId"])
            let type = text(kind?["typeName"]).map { LostFoundType(typeId: typeID ?? "", typeName: $0) }
            let images = (post["imgs"] as? [Any] ?? []).compactMap { raw -> LostFoundImage? in
                guard let photo = raw as? Object, let path = text(photo["imgPath"]) else { return nil }
                return LostFoundImage(imgId: text(photo["imgId"]) ?? path, imgPath: path)
            }
            return LostFoundItem(
                id: id, title: text(post["title"]) ?? "未填写标题",
                phone: text(post["phone"]), linkman: text(post["linkman"]), createtime: text(post["createtime"]),
                state: text(post["state"]).flatMap(Int.init) ?? state, typeid: typeID, campusid: text(post["campusid"]),
                num1: text(post["num1"]), campusName: text(post["campusName"]), imgs: images, pubuser: author, lostType: type
            )
        }

        guard size > 0, let envelope = try? JSONSerialization.jsonObject(with: data) as? Object,
              let code = text(envelope["code"]).flatMap(Int.init) else { throw CampusWebError.invalidResponse }
        guard readSuccess(code) else { throw CampusWebError.server("学校暂时无法提供帖子列表，请稍后重试") }
        guard let body = envelope["object"] as? Object else { throw CampusWebError.invalidResponse }
        let total = text(body["total"]).flatMap(Int.init)
        let rows = body["list"] as? [Any]
        guard rows != nil || (total == 0 && (body["list"] == nil || body["list"] is NSNull)) else {
            throw CampusWebError.invalidResponse
        }
        let items = (rows ?? []).compactMap(item)
        guard !items.isEmpty || ((rows ?? []).isEmpty && (total ?? 0) == 0) else { throw CampusWebError.invalidResponse }
        let actualSize = max(1, text(body["pageSize"]).flatMap(Int.init) ?? size)
        let pageCount = text(body["pages"]).flatMap(Int.init) ?? total.map { (max(1, $0) - 1) / actualSize + 1 } ?? 1
        return LostFoundPage(
            pageNum: text(body["pageNum"]).flatMap(Int.init) ?? page, pageSize: actualSize,
            total: total ?? items.count, pages: max(1, pageCount), list: items
        )
    }

    func ownedPosts(userID: String) async throws -> [LostFoundItem] {
        guard !userID.isEmpty else { return [] }
        async let lost = ownedPages(state: 1, userID: userID)
        async let found = ownedPages(state: 2, userID: userID)
        let (lostItems, foundItems) = try await (lost, found)
        let values = lostItems + foundItems
        var seen: Set<String> = []
        return values
            .filter { seen.insert($0.id).inserted }
            .sorted { ($0.createtime ?? "") > ($1.createtime ?? "") }
    }

    func publish(_ draft: LostFoundPublishDraft) async throws -> LostFoundItem {
        if let message = draft.validationMessage { throw CampusWebError.server(message) }
        let payload = PublishPayload(
            linkman: draft.contact,
            phone: draft.phone,
            typeid: draft.typeID!,
            num1: draft.documentNumber.isEmpty ? nil : draft.documentNumber,
            campusid: draft.campusID!,
            title: draft.title,
            state: String(draft.state)
        )
        let data = try await requestData(
            url: baseURL.appendingPathComponent("lostfound/saveupdate"),
            method: "POST",
            body: try JSONEncoder().encode(payload),
            contentType: "application/json"
        )
        let response = try JSONDecoder().decode(MutationEnvelope.self, from: data)
        guard Self.mutationSuccess(response.code) else { throw CampusWebError.server(response.msg ?? "发布失败") }
        return LostFoundItem(
            id: UUID().uuidString,
            title: draft.title,
            phone: draft.phone,
            linkman: draft.contact,
            createtime: nil,
            state: draft.state,
            typeid: draft.typeID,
            campusid: draft.campusID,
            num1: draft.documentNumber.isEmpty ? nil : draft.documentNumber,
            campusName: nil,
            imgs: [],
            pubuser: nil,
            lostType: nil
        )
    }

    func delete(id: String) async throws {
        var components = URLComponents()
        components.queryItems = [URLQueryItem(name: "id", value: id)]
        let body = components.percentEncodedQuery?.data(using: .utf8)
        let data = try await requestData(
            url: baseURL.appendingPathComponent("lostfound/delete"),
            method: "POST",
            body: body,
            contentType: "application/x-www-form-urlencoded"
        )
        let response = try JSONDecoder().decode(MutationEnvelope.self, from: data)
        guard Self.mutationSuccess(response.code) else { throw CampusWebError.server(response.msg ?? "删除失败") }
    }

    static func readSuccess(_ code: Int) -> Bool { code == 0 || code == 200 || code == 10_000 }
    static func mutationSuccess(_ code: Int) -> Bool { code == 0 || code == 200 }

    private func requestData(
        url: URL,
        method: String = "GET",
        body: Data? = nil,
        contentType: String? = nil
    ) async throws -> Data {
        try await client.response(
            url: url,
            method: method,
            body: body,
            contentType: contentType,
            followsRedirects: false
        ).data
    }

    private func ownedPages(state: Int, userID: String) async throws -> [LostFoundItem] {
        var items: [LostFoundItem] = []
        for number in 1...100 {
            try Task.checkCancellation()
            let result = try await page(state: state, page: number, size: 100)
            guard result.pageNum == number else { throw CampusWebError.invalidResponse }
            items.append(contentsOf: result.list.filter { $0.belongs(to: userID) })
            if number >= result.pages { return items }
        }
        throw CampusWebError.server("帖子数量超出查询范围，未能加载完整列表。")
    }
}

actor DemoLostFoundRemote: LostFoundRemote {
    private var items = DemoLostFoundRemote.fixtures

    func catalog() -> LostFoundCatalog {
        if let catalog = DebugRuntimeSettings.decode("lost-found", as: DebugLostFoundPayload.self)?.catalog {
            return catalog
        }
        return LostFoundCatalog(
            campuses: [LostFoundCampus(id: "1", campusName: "磬苑校区"), LostFoundCampus(id: "2", campusName: "龙河校区")],
            types: [
                LostFoundType(typeId: "1", typeName: "校园卡"),
                LostFoundType(typeId: "2", typeName: "电子设备"),
                LostFoundType(typeId: "3", typeName: "证件资料"),
                LostFoundType(typeId: "4", typeName: "生活用品")
            ]
        )
    }

    func page(state: Int, page: Int, size: Int) -> LostFoundPage {
        if let custom = DebugRuntimeSettings.decode("lost-found", as: DebugLostFoundPayload.self)?.items {
            let matching = custom.filter { $0.state == state }
            return LostFoundPage(pageNum: 1, pageSize: size, total: matching.count, pages: 1, list: matching)
        }
        let matching = items.filter { $0.state == state }
        let start = min((page - 1) * size, matching.count)
        let end = min(start + size, matching.count)
        return LostFoundPage(
            pageNum: page,
            pageSize: size,
            total: matching.count,
            pages: max(1, Int(ceil(Double(matching.count) / Double(size)))),
            list: Array(matching[start..<end])
        )
    }

    func ownedPosts(userID: String) -> [LostFoundItem] {
        items
            .filter { $0.belongs(to: userID) }
            .sorted { ($0.createtime ?? "") > ($1.createtime ?? "") }
    }

    func publish(_ draft: LostFoundPublishDraft) throws -> LostFoundItem {
        if let message = draft.validationMessage { throw CampusWebError.server(message) }
        let item = LostFoundItem(
            id: "demo-owned-\(items.count + 1)",
            title: draft.title,
            phone: draft.phone,
            linkman: draft.contact,
            createtime: "2026-07-14 10:05:00",
            state: draft.state,
            typeid: draft.typeID,
            campusid: draft.campusID,
            num1: draft.documentNumber.isEmpty ? nil : draft.documentNumber,
            campusName: draft.campusID == "2" ? "龙河校区" : "磬苑校区",
            imgs: [],
            pubuser: LostFoundUser(idNumber: "AB220001", userName: "测试同学"),
            lostType: [
                LostFoundType(typeId: "1", typeName: "校园卡"),
                LostFoundType(typeId: "2", typeName: "电子设备"),
                LostFoundType(typeId: "3", typeName: "证件资料"),
                LostFoundType(typeId: "4", typeName: "生活用品")
            ].first { $0.id == draft.typeID }
        )
        items.insert(item, at: 0)
        return item
    }

    func delete(id: String) throws {
        guard let index = items.firstIndex(where: { $0.id == id && $0.pubuser?.idNumber == "AB220001" }) else {
            throw CampusWebError.server("只能删除自己发布的帖子")
        }
        items.remove(at: index)
    }

    static let fixtures = [
        LostFoundItem(id: "demo-lost-1", title: "文典阁三楼捡到 U 盘 - 请描述外观后领取", phone: "13900001001", linkman: "Mock 同学", createtime: "2026-07-14 09:00:00", state: 1, typeid: "2", campusid: "1", num1: "文典阁 3F 自习区", campusName: "磬苑校区", imgs: [LostFoundImage(imgId: "demo-lost-1-img", imgPath: "/mock-images/mock-lost-mixed-1.jpg")], pubuser: LostFoundUser(idNumber: "U20261001", userName: "Mock 同学"), lostType: LostFoundType(typeId: "2", typeName: "电子设备")),
        LostFoundItem(id: "demo-lost-2", title: "实验中心捡到蓝牙耳机 - 物品保存在学院办公室", phone: "13900001002", linkman: "Mock 同学", createtime: "2026-07-14 08:00:00", state: 1, typeid: "3", campusid: "1", num1: "实验中心 5F", campusName: "磬苑校区", imgs: [], pubuser: LostFoundUser(idNumber: "U20261002", userName: "Mock 同学"), lostType: LostFoundType(typeId: "3", typeName: "证件资料")),
        LostFoundItem(id: "demo-lost-3", title: "磬苑食堂捡到钥匙 - 可在晚自习后联系", phone: "13900001003", linkman: "Mock 同学", createtime: "2026-07-14 07:00:00", state: 1, typeid: "4", campusid: "2", num1: "磬苑食堂二楼", campusName: "龙河校区", imgs: [], pubuser: LostFoundUser(idNumber: "U20261003", userName: "Mock 同学"), lostType: LostFoundType(typeId: "4", typeName: "生活用品")),
        LostFoundItem(id: "demo-found-1", title: "寻找黑色 U 盘 - 内有课程资料", phone: "13900001003", linkman: "Mock 同学", createtime: "2026-07-14 07:00:00", state: 2, typeid: "2", campusid: "1", num1: "龙河教学楼 204", campusName: "磬苑校区", imgs: [], pubuser: LostFoundUser(idNumber: "U20261003", userName: "Mock 同学"), lostType: LostFoundType(typeId: "2", typeName: "电子设备"))
    ]
}

private struct DebugLostFoundPayload: Codable {
    let catalog: LostFoundCatalog?
    let items: [LostFoundItem]?
}
