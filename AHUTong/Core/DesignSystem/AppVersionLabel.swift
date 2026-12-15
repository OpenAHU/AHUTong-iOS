import SwiftUI

struct AppVersionLabel: View {
    var body: some View {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "—"
        let build = info?["CFBundleVersion"] as? String
        Text(verbatim: version + (build.map { " build \($0)" } ?? ""))
            .accessibilityIdentifier("settings.app-version")
    }
}
