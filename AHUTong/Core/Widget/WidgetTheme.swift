import SwiftUI

/// Only appearance choices cross the extension boundary, independently of the selected timetable.
struct WidgetTheme: Codable, Equatable, Sendable {
    var tint = AndroidThemeColor.defaultValue
    var appearance = "system"

    static func read(in directory: URL? = ScheduleWidgetSnapshotStore.sharedContainerURL) -> Self {
        guard let folder = directory,
              let data = try? Data(contentsOf: folder.appending(path: "widget-theme.json")),
              let value = try? JSONDecoder().decode(Self.self, from: data) else { return .init() }
        return value
    }

    @discardableResult
    func publish(in directory: URL?) throws -> Bool {
        guard let directory, Self.read(in: directory) != self else { return false }
        try JSONEncoder().encode(self).write(to: directory.appending(path: "widget-theme.json"),
            options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        return true
    }

    func isDark(system: ColorScheme) -> Bool {
        switch appearance {
        case "dark": true
        case "light": false
        default: system == .dark
        }
    }
}

enum AndroidThemeColor {
    static let defaultValue = "default"
    static let auroraBlue = "#FF4A90E2"
    static let irisPurple = "#FF6750A4"
    static let options: [(value: String, name: String)] = [
        (defaultValue, "极光蓝"),
        (irisPurple, "鸢尾紫"),
        ("#FFE07A9F", "樱花粉"),
        ("#FFF4A261", "落日橙"),
        ("#FF5C6BC0", "靛夜蓝"),
        ("#FF6A994E", "苔藓绿"),
        ("#FF9B7EDE", "薰衣草紫"),
        ("#FFD64550", "绯红花"),
        ("#FF4CC9F0", "天空青"),
        ("#FF2E8B57", "森林翡翠"),
        ("#FF6A4C93", "午夜紫"),
        ("#FFFF6F61", "珊瑚粉"),
        ("#FF7ED9C3", "北极薄荷")
    ]

    static func color(for value: String) -> Color {
        if value == "green" { return .green }
        if value == "purple" { return .purple }
        if value == "orange" { return .orange }

        let components = rgbComponents(for: value)
        return Color(red: components.red, green: components.green, blue: components.blue)
    }

    static func rgbComponents(for value: String) -> (red: Double, green: Double, blue: Double) {
        let aliases = ["green": "#34C759", "purple": "#AF52DE", "orange": "#FF9500"]
        let value = canonicalValue(value) == defaultValue ? auroraBlue : (aliases[value] ?? value)
        let hex = value.hasPrefix("#") ? String(value.dropFirst()) : value
        guard let raw = UInt64(hex, radix: 16) else { return (0, 127 / 255, 172 / 255) }
        let rgb = hex.count == 8 ? raw & 0x00FF_FFFF : raw
        return (
            Double((rgb >> 16) & 0xFF) / 255,
            Double((rgb >> 8) & 0xFF) / 255,
            Double(rgb & 0xFF) / 255
        )
    }

    static func canonicalValue(_ value: String) -> String {
        [defaultValue, "blue", auroraBlue].contains(value) ? defaultValue : value
    }
}
