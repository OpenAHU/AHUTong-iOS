import Foundation

struct LockerCabinet: Codable, Equatable, Identifiable, Sendable {
    let sn: String
    let deviceGroupSn: String
    let name: String
    let group: String
    let setThreeDigit: Int
    let isFourCode: Bool
    let showCellSnType: Int
    let campus: String
    let cabinetNo: String

    var id: String { sn }

    init(
        sn: String,
        deviceGroupSn: String,
        name: String,
        group: String,
        setThreeDigit: Int = 4,
        isFourCode: Bool = true,
        showCellSnType: Int = 1,
        campus: String = "",
        cabinetNo: String = ""
    ) {
        self.sn = sn
        self.deviceGroupSn = deviceGroupSn
        self.name = name
        self.group = group
        self.setThreeDigit = setThreeDigit
        self.isFourCode = isFourCode
        self.showCellSnType = showCellSnType
        self.campus = campus
        self.cabinetNo = cabinetNo
    }
}

struct LockerCatalog: Codable, Equatable, Sendable {
    let enabled: Bool
    let multiCabinetEnabled: Bool
    let cabinets: [LockerCabinet]
    let minClientVersion: Int

    init(enabled: Bool, multiCabinetEnabled: Bool, cabinets: [LockerCabinet], minClientVersion: Int = 0) {
        self.enabled = enabled
        self.multiCabinetEnabled = multiCabinetEnabled
        self.cabinets = cabinets
        self.minClientVersion = minClientVersion
    }
}

enum LockerIdentityMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case cloud
    case selfMode = "self"

    var id: String { rawValue }
    var title: String {
        switch self {
        case .cloud: "云端代开"
        case .selfMode: "自己填写"
        }
    }
}

struct LockerOpenReport: Codable, Equatable, Sendable {
    let studentId: String
    let cabinetSn: String
    let deviceGroupSn: String
    let cell: String
    let result: String
    let orderId: String
    let mid: String
    let ts: Int64
}

enum LockerSelection: Equatable, Sendable {
    case group(String)
    case cabinet(String)
}

struct LockerSiteGroup: Equatable, Identifiable, Sendable {
    let campus: String
    let group: String
    let cabinets: [LockerCabinet]

    var id: String { LockerProtocol.siteKey(campus: campus, group: group) }
    var isMultiCabinet: Bool { cabinets.count > 1 }
}

struct LockerCampusGroup: Equatable, Identifiable, Sendable {
    let campus: String
    let sites: [LockerSiteGroup]

    var id: String { campus }
}

struct LockerOrder: Equatable, Identifiable, Sendable {
    let cabinetSn: String
    let cabinetGroupSn: String
    let cabinetLabel: String
    let backupDigits: Int
    let showCellSnType: Int
    let deviceBoxId: String
    let deviceOrderId: String
    let cellSn: String
    let deviceName: String
    let boxCode: String
    let userMobile: String
    let mustBackup: Bool
    let needPay: Bool

    var id: String { "\(cabinetSn)|\(deviceOrderId)" }
}

struct LockerCabinetQueryResult: Equatable, Sendable {
    let cabinet: LockerCabinet
    let ok: Bool
    let orders: [LockerOrder]

    init(cabinet: LockerCabinet, ok: Bool, orders: [LockerOrder] = []) {
        self.cabinet = cabinet
        self.ok = ok
        self.orders = orders
    }
}

enum LockerQueryDecision: Equatable, Sendable {
    case confirm(LockerOrder)
    case needBackup(orders: [LockerOrder], digits: Int)
    case needPay
    case empty(anyNetworkError: Bool, triedCount: Int, groupMode: Bool)
}

enum LockerBackupDecision: Equatable, Sendable {
    case confirm(LockerOrder)
    case choose([LockerOrder])
    case none
}

enum LockerProtocol {
    static let privacyVersion = 1
    // Represents the locker v1 compliance protocol revision (privacy consent,
    // audit report, self-ID, repeatOpen). Backend compares X-Client-Version
    // against minClientVersion (currently 305015), so iOS must not send CFBundleVersion.
    static let protocolClientVersion = 305015
    static let selfIdGuideURL = "https://ahutong.inchangejiang.cn/qucan"
    static let maxPendingReports = 50

    private static let feedbackQRPaths: Set<String> = ["/wxapp/device/qucan/device", "/wxapp/prod/device"]
    private static let campusOrder = ["磬苑", "龙河"]

    static func isValidSelfId(_ raw: String) -> Bool {
        let selfIdRegex = /^\d{15}$/
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.wholeMatch(of: selfIdRegex) != nil
    }

    static func isValidMealCode(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.count == 4 && trimmed.allSatisfy(\.isASCII) && trimmed.allSatisfy(\.isNumber)
    }

    static func requiresUpgrade(minClientVersion: Int, current: Int = protocolClientVersion) -> Bool {
        minClientVersion > 0 && current < minClientVersion
    }

    static func siteKey(campus: String, group: String) -> String {
        "\(campus)\n\(group)"
    }

    static func groupLabel(location: String, count: Int) -> String {
        "\(location)（\(count)台柜机同查）"
    }

    static func buildOpenReport(
        studentId: String,
        order: LockerOrder,
        opened: Bool,
        orderId: String,
        mid: String,
        timestampMs: Int64
    ) -> LockerOpenReport {
        LockerOpenReport(
            studentId: studentId.trimmingCharacters(in: .whitespacesAndNewlines),
            cabinetSn: order.cabinetSn,
            deviceGroupSn: order.cabinetGroupSn.isEmpty ? order.cabinetSn : order.cabinetGroupSn,
            cell: cellLabel(for: order),
            result: opened ? "opened" : "failed",
            orderId: orderId,
            mid: mid,
            ts: timestampMs
        )
    }

    static func buildCampusTree(cabinets: [LockerCabinet], multiCabinetEnabled: Bool = true) -> [LockerCampusGroup] {
        _ = multiCabinetEnabled
        let byCampus = Dictionary(grouping: cabinets) { cab in
            let trimmed = cab.campus.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "其他" : trimmed
        }
        let orderedCampuses = byCampus.keys.sorted { lhs, rhs in
            let leftIdx = campusOrder.firstIndex(of: lhs) ?? campusOrder.count
            let rightIdx = campusOrder.firstIndex(of: rhs) ?? campusOrder.count
            if leftIdx != rightIdx { return leftIdx < rightIdx }
            return lhs < rhs
        }
        return orderedCampuses.map { campus in
            let members = byCampus[campus] ?? []
            var siteOrder: [String] = []
            var bySite: [String: [LockerCabinet]] = [:]
            for cab in members {
                let key = cab.group.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? cab.name : cab.group
                if bySite[key] == nil { siteOrder.append(key) }
                bySite[key, default: []].append(cab)
            }
            let sites = siteOrder.map { location -> LockerSiteGroup in
                let sorted = (bySite[location] ?? []).sorted { lhs, rhs in
                    let leftNo = Int(lhs.cabinetNo.trimmingCharacters(in: .whitespacesAndNewlines)) ?? .max
                    let rightNo = Int(rhs.cabinetNo.trimmingCharacters(in: .whitespacesAndNewlines)) ?? .max
                    if leftNo != rightNo { return leftNo < rightNo }
                    if lhs.name != rhs.name { return lhs.name < rhs.name }
                    return lhs.sn < rhs.sn
                }
                return LockerSiteGroup(campus: campus, group: location, cabinets: sorted)
            }
            return LockerCampusGroup(campus: campus, sites: sites)
        }
    }

    static func defaultSelection(catalog: LockerCatalog) -> LockerSelection? {
        let tree = buildCampusTree(cabinets: catalog.cabinets, multiCabinetEnabled: catalog.multiCabinetEnabled)
        if catalog.multiCabinetEnabled {
            for campus in tree {
                if let multi = campus.sites.first(where: { $0.isMultiCabinet }),
                   let first = multi.cabinets.first {
                    return .group(siteKey(campus: first.campus, group: first.group))
                }
            }
        }
        if let first = tree.first?.sites.first?.cabinets.first ?? catalog.cabinets.first {
            return .cabinet(first.sn)
        }
        return nil
    }

    static func selectionLabel(selection: LockerSelection?, catalog: LockerCatalog) -> String {
        switch selection {
        case let .group(key) where catalog.multiCabinetEnabled:
            let members = catalog.cabinets.filter { siteKey(campus: $0.campus, group: $0.group) == key }
            if let first = members.first {
                return groupLabel(location: first.group, count: members.count)
            }
            return "请选择柜机"
        case let .cabinet(sn):
            return catalog.cabinets.first(where: { $0.sn == sn })?.name ?? "请选择柜机"
        default:
            return "请选择柜机"
        }
    }

    static func targetCabinets(selection: LockerSelection?, catalog: LockerCatalog) -> [LockerCabinet] {
        switch selection {
        case let .group(key) where catalog.multiCabinetEnabled:
            return catalog.cabinets.filter { siteKey(campus: $0.campus, group: $0.group) == key }
        case let .cabinet(sn):
            if let found = catalog.cabinets.first(where: { $0.sn == sn }) { return [found] }
            return catalog.cabinets.first.map { [$0] } ?? []
        default:
            return catalog.cabinets.first.map { [$0] } ?? []
        }
    }

    static func extractFeedbackSn(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let components = URLComponents(string: trimmed),
              components.scheme?.lowercased() == "https",
              components.host?.lowercased() == "third.dhyct.com",
              components.user == nil,
              components.password == nil,
              components.port == nil || components.port == 443 else {
            return nil
        }
        let path = components.path.hasSuffix("/") ? String(components.path.dropLast()) : components.path
        guard feedbackQRPaths.contains(path),
              let snRaw = components.queryItems?.first(where: { $0.name.lowercased() == "sn" })?.value else {
            return nil
        }
        let snRegex = /^[A-Za-z0-9_-]*[0-9][A-Za-z0-9_-]*$/
        let decoded = snRaw.removingPercentEncoding ?? snRaw
        let candidate = decoded.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (6...64).contains(candidate.count),
              candidate.wholeMatch(of: snRegex) != nil else {
            return nil
        }
        return candidate
    }

    static func cellLabel(for order: LockerOrder) -> String {
        let cell = order.cellSn.trimmingCharacters(in: .whitespacesAndNewlines)
        if order.showCellSnType == 1 && !cell.isEmpty && cell != "null" {
            return cell
        }
        let combined = order.deviceName + order.boxCode
        if !combined.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return combined
        }
        return cell.isEmpty ? order.deviceBoxId : cell
    }

    static func decideQuery(results: [LockerCabinetQueryResult]) -> LockerQueryDecision {
        let groupMode = results.count > 1
        let anyNetworkError = results.contains { !$0.ok }
        var seen = Set<String>()
        var candidates: [LockerOrder] = []

        for result in results where result.ok {
            for order in result.orders {
                let matchesCabinet: Bool
                if !order.cabinetGroupSn.isEmpty {
                    matchesCabinet = order.cabinetGroupSn == result.cabinet.deviceGroupSn
                        || order.cabinetGroupSn == result.cabinet.sn
                } else {
                    matchesCabinet = order.cabinetSn == result.cabinet.sn
                        || order.cabinetSn == result.cabinet.deviceGroupSn
                }
                guard matchesCabinet else { continue }
                let dedupeKey = "\(order.cabinetSn)|\(order.deviceOrderId)"
                if seen.insert(dedupeKey).inserted {
                    candidates.append(order)
                }
            }
        }

        if candidates.isEmpty {
            return .empty(anyNetworkError: anyNetworkError, triedCount: results.count, groupMode: groupMode)
        }
        let payable = candidates.filter { !$0.needPay }
        if payable.isEmpty {
            return .needPay
        }
        if payable.count == 1, let only = payable.first, !only.mustBackup {
            return .confirm(only)
        }
        let digits = min(6, max(3, payable.map(\.backupDigits).max() ?? 4))
        return .needBackup(orders: payable, digits: digits)
    }

    static func decideBackup(orders: [LockerOrder], backupCode: String) -> LockerBackupDecision {
        let trimmed = backupCode.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2 else { return .none }
        let matched = orders.filter { order in
            !order.needPay && !order.userMobile.isEmpty && order.userMobile.hasPrefix(trimmed)
        }
        switch matched.count {
        case 0: return .none
        case 1: return .confirm(matched[0])
        default: return .choose(matched)
        }
    }
}
