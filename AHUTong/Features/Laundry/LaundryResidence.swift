import Foundation

struct LaundryResidence: Hashable {
    let longhe: Bool
    let building: String
    let floor: Int?

    init?(_ preset: ElectricityRoomPreset) {
        let campus = preset.campus.name
        if campus.contains("龙河") || campus.contains("金寨路") { longhe = true }
        else if campus.contains("磬苑") { longhe = false }
        else { return nil }
        building = preset.building.name
        floor = Self.level(in: preset.floor.name)
    }

    var label: String { building + (floor.map { " · \($0) 楼" } ?? "") }

    private static func normalized(_ name: String) -> String {
        var text = name.precomposedStringWithCompatibilityMapping.uppercased().filter { !$0.isWhitespace }
        for prefix in ["安徽大学", "磬苑校区", "龙河校区", "金寨路校区", "磬苑", "龙河", "金寨路"] where text.hasPrefix(prefix) {
            text.removeFirst(prefix.count)
        }
        return text.replacingOccurrences(of: "宿舍楼", with: "").replacingOccurrences(of: "宿舍", with: "")
            .replacingOccurrences(of: "幢", with: "栋")
    }

    static func level(in text: String) -> Int? {
        let value = normalized(text)
        let digits = value.firstMatch(of: /([0-9一二三四五六七八九十]{1,3})(?:层|楼|F)/)?.1 ?? value[...]
        if let number = Int(digits) { return (1...99).contains(number) ? number : nil }
        let numbers = Array("〇一二三四五六七八九")
        if digits.count == 1, let first = digits.first, let index = numbers.firstIndex(of: first), index > 0 { return index }
        guard digits.first == "十" else { return nil }
        if digits.count == 1 { return 10 }
        guard digits.count == 2, let last = digits.last, let unit = numbers.firstIndex(of: last) else { return nil }
        return 10 + unit
    }

    static func longheBuilding(_ name: String) -> String? {
        let text = normalized(name)
        if let number = text.firstMatch(of: /([0-9]{3})(?:栋|号楼)/)?.1 { return "\(number)栋" }
        if text.hasPrefix("博士") { return "博士楼" }
        if let named = text.firstMatch(of: /^([\p{Han}]{2,})[0-9]+[层楼]/)?.1 { return "\(named)楼" }
        return nil
    }

    func candidates(in choices: [LaundryRoom]) -> [LaundryRoom] {
        if longhe {
            guard let key = Self.longheBuilding(building) else { return [] }
            return choices.filter { Self.longheBuilding($0.orgName) == key }
        }
        let name = Self.normalized(building)
        let exact = choices.filter { Self.normalized($0.orgName) == name }
        if !exact.isEmpty { return exact }
        guard let end = name.firstIndex(of: "园") else { return [] }
        let park = name[...end]
        return choices.filter { Self.normalized($0.orgName).hasPrefix(park) }
    }
}

struct LaundryFloor: Identifiable {
    let number: Int?
    let machines: [LaundryMachine]
    var id: Int { number ?? 0 }
    var title: String { number.map { "\($0) 楼" } ?? "楼层未标注" }
    var idle: Int { machines.filter(\.idle).count }

    var availability: String {
        if idle > 0 { return "\(idle) 台空闲" }
        if machines.isEmpty || machines.contains(where: { !["使用中", "不可用"].contains($0.status) }) { return "空闲未知" }
        return "暂无空闲"
    }

    static func groups(_ machines: [LaundryMachine]) -> [Self] {
        Dictionary(grouping: machines, by: \.floor)
            .map { LaundryFloor(number: $0.key, machines: $0.value) }
            .sorted { $0.id > $1.id }
    }
}
