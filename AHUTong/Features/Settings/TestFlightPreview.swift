#if DEBUG || AHUTONG_ALPHA || AHUTONG_TESTFLIGHT
import SwiftUI

struct TestFlightUpdate: Equatable, Sendable {
    let message: String

    static func preview(installed: ReleaseDiagnostics = .current()) -> Self? {
        guard let build = Int(installed.build), build >= 0, build < Int.max else { return nil }
        return Self(message: "【模拟】安大通 \(installed.version) build \(build + 1) 已发布。")
    }
}

struct TestFlightPrompt: ViewModifier {
    @Binding var update: TestFlightUpdate?
    @Environment(\.openURL) private var openURL

    func body(content: Content) -> some View {
        content.alert("有可用更新", isPresented: Binding(
            get: { update != nil }, set: { if !$0 { update = nil } }
        ), presenting: update) { _ in
            Button("前往 TestFlight") { openURL(URL(string: "https://testflight.apple.com/")!) }
            Button("暂不更新", role: .cancel) {}
        } message: { item in Text(item.message) }
    }
}
#endif
