import Foundation

enum LaundryKind: String, CaseIterable {
    case washingMachine, dryer, shoeWasher
    var title: String {
        switch self { case .washingMachine: "洗衣机"; case .dryer: "烘干机"; case .shoeWasher: "洗鞋机" }
    }

    var shop: [String: String] {
        let pair = switch self {
        case .washingMachine: ("202308241533480000011301057363", "00")
        case .dryer: ("202309021831210000067493218753", "02")
        case .shoeWasher: ("202406080925310000015886164817", "01")
        }
        return ["shopId": pair.0, "machineTypeId": pair.1]
    }
}

struct LaundryRoom: Decodable, Identifiable, Hashable {
    let orgId: String
    let orgName: String
    var id: String { orgId }
    init(orgId: String, orgName: String) {
        self.orgId = orgId
        self.orgName = orgName
    }
    enum CodingKeys: CodingKey { case orgId, orgName }
    init(from decoder: Decoder) throws {
        let data = try decoder.container(keyedBy: CodingKeys.self)
        if let value = try? data.decode(Int64.self, forKey: .orgId) { orgId = String(value) }
        else { orgId = try data.decode(String.self, forKey: .orgId) }
        orgName = try data.decode(String.self, forKey: .orgName)
    }
}

struct LaundryMachine: Identifiable {
    let id: String
    let name: String
    let detail: String
    let status: String
    let floor: Int?
    let slot: String
    var deviceId: String = ""
    var occupancy: LaundryOccupancy? = nil
    var idle: Bool { status == "空闲" }
    var caption: String {
        if let occupancy { return occupancy.caption() }
        return status == "使用中" && !detail.isEmpty ? detail : status
    }
}

struct LaundryDirectory: Decodable {
    struct Park: Decodable {
        let parkName: String
        let devices: [Device]
    }
    struct Device: Decodable {
        let deviceId: String
        let deviceType: String
        let slot: String?
        let floor: Int?
        let location: String?
        let remark: String?
        let online: Bool
    }

    let version: Int?
    let updatedAt: String
    let parks: [Park]
    var effectiveVersion: Int { version ?? 0 }

    static func bundled() throws -> Self {
        guard let url = Bundle.main.url(forResource: "LaundryRooms", withExtension: "json") else {
            throw CampusWebError.invalidResponse
        }
        return try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
    }

    func devices(park: String, kind: LaundryKind) -> [Device] {
        let raw = (parks.first { $0.parkName == park }?.devices ?? []).filter { $0.deviceType == kind.rawValue }
        return Self.normalizeMissingFloorSlots(raw)
    }

    func machines(
        park: String,
        kind: LaundryKind,
        occupancies: [String: LaundryOccupancy] = [:],
        now: Date = .now
    ) -> [LaundryMachine] {
        let list = devices(park: park, kind: kind)
        let ordered = Self.orderedDevices(list)
        return ordered.map { device in
            let position = device.location ?? device.remark ?? ""
            let slot = device.slot.map { position + $0 + "号" } ?? (position.isEmpty ? String(device.deviceId.suffix(4)) : position)
            let baseDetail = [device.floor.map { "\($0) 楼" }, "编号 \(device.deviceId)"].compactMap { $0 }.joined(separator: " · ")
            let occupancy = occupancies[device.deviceId]
            let status: String
            let detail: String
            if let occupancy {
                status = occupancy.statusText
                let occDetail = occupancy.detail(now: now)
                detail = occDetail.isEmpty ? baseDetail : "\(occDetail) · 编号 \(device.deviceId)"
            } else {
                status = device.online ? "已登记" : "登记离线"
                detail = baseDetail
            }
            return LaundryMachine(
                id: "qy-" + device.deviceId,
                name: slot + kind.title,
                detail: detail,
                status: status,
                floor: device.floor,
                slot: slot,
                deviceId: device.deviceId,
                occupancy: occupancy
            )
        }
    }

    /// Mirrors Android LaundryViewModel.normalizeMissingFloorSlots: when a floor+location
    /// group already has numeric slots and a sibling is missing one, fill the smallest gap.
    private static func normalizeMissingFloorSlots(_ devices: [Device]) -> [Device] {
        let hasMissing = devices.contains {
            ($0.slot?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true) && $0.floor != nil && $0.location != nil
        }
        guard hasMissing else { return devices }
        struct GroupKey: Hashable { let floor: Int; let location: String? }
        var usedByGroup: [GroupKey: Set<Int>] = [:]
        for device in devices {
            guard let floor = device.floor, let slot = device.slot, let num = Int(slot) else { continue }
            usedByGroup[GroupKey(floor: floor, location: device.location), default: []].insert(num)
        }
        return devices.map { device in
            let slotEmpty = device.slot?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true
            guard slotEmpty, let floor = device.floor else { return device }
            let key = GroupKey(floor: floor, location: device.location)
            guard var used = usedByGroup[key], !used.isEmpty else { return device }
            var candidate = 1
            while used.contains(candidate) { candidate += 1 }
            used.insert(candidate)
            usedByGroup[key] = used
            return Device(
                deviceId: device.deviceId,
                deviceType: device.deviceType,
                slot: String(candidate),
                floor: device.floor,
                location: device.location,
                remark: device.remark,
                online: device.online
            )
        }
    }

    private static func orderedDevices(_ devices: [Device]) -> [Device] {
        guard !devices.isEmpty, devices.allSatisfy({ $0.floor != nil }) else { return devices }
        return devices.sorted { lhs, rhs in
            let lf = lhs.floor ?? .max, rf = rhs.floor ?? .max
            if lf != rf { return lf < rf }
            let ll = lhs.location ?? "", rl = rhs.location ?? ""
            if ll != rl { return ll < rl }
            let ls = lhs.slot.flatMap(Int.init) ?? .max, rs = rhs.slot.flatMap(Int.init) ?? .max
            if ls != rs { return ls < rs }
            return lhs.deviceId < rhs.deviceId
        }
    }
}

actor LongheLaundry {
    private struct Envelope<T: Decodable>: Decodable { let code: Int; let data: T? }
    private struct Machines: Decodable { let items: [Machine] }
    private struct Machine: Decodable {
        let goodsId: Int64
        let goodsName: String
        let deviceWorkStatus: Int?
        let endUseTimeValue: String?
    }
    private var nextRequest = ContinuousClock.now
    private var cached: [LaundryKind: [LaundryRoom]] = [:]
    private let transport: any NetworkTransport

    init(transport: any NetworkTransport = AcademicHTTPTransport()) { self.transport = transport }

    private func fetch<T: Decodable>(_ path: String, fields: [String: String]) async throws -> T {
        let time = max(nextRequest, .now)
        nextRequest = time.advanced(by: .milliseconds(1200))
        try await Task.sleep(until: time, clock: .continuous)
        try Task.checkCancellation()
        let url = URL(string: "https://userapi.qiekj.com/appointNew/")!.appending(path: path)
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.httpMethod = "POST"
        request.httpShouldHandleCookies = false
        request.httpBody = try CampusFormEncoding.body(fields)
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("AHUTong-iOS/1.0", forHTTPHeaderField: "User-Agent")
        let (body, response) = try await transport.data(for: request)
        guard response.statusCode == 200, body.count < 2_000_000,
              let value = try? JSONDecoder().decode(Envelope<T>.self, from: body),
              value.code == 0, let list = value.data else { throw CampusWebError.invalidResponse }
        return list
    }

    func rooms(for kind: LaundryKind) async throws -> [LaundryRoom] {
        if let rooms = cached[kind] { return rooms }
        let rooms: [LaundryRoom] = try await fetch("point/listByShopId", fields: kind.shop)
        cached[kind] = rooms
        return rooms
    }

    func machines(kind: LaundryKind, room: String) async throws -> [LaundryMachine] {
        var fields = kind.shop
        fields["orgId"] = room
        let result: Machines = try await fetch("near/newMachines", fields: fields)
        return result.items.map { device in
            let status = switch device.deviceWorkStatus {
            case 10: "空闲"
            case 20: "使用中"
            case 30, 40: "不可用"
            default: "未知"
            }
            let name = device.goodsName.filter { !$0.isWhitespace }
            let short = name.firstMatch(of: /(\d+)号(?!楼)/).map { "\($0.1)号" }
                ?? name.firstMatch(of: /(\d+)$/).map { "\($0.1)号" }
            return .init(id: "lh-\(device.goodsId)", name: device.goodsName,
                         detail: device.deviceWorkStatus == 20 ? device.endUseTimeValue ?? "" : "", status: status,
                         floor: LaundryResidence.level(in: name), slot: short ?? name)
        }
    }
}
