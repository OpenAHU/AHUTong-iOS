import Network
import SwiftUI

@MainActor
private final class ConnectionStatus: ObservableObject {
    static let shared = ConnectionStatus()
    @Published private(set) var online = true
    private let monitor = NWPathMonitor()

    private init() {
        monitor.pathUpdateHandler = { [weak self] path in
            let online = path.status == .satisfied
            Task { @MainActor in self?.online = online }
        }
        monitor.start(queue: .main)
    }
}

private struct ConnectionRecovery: ViewModifier {
    @Environment(\.scenePhase) private var phase
    @ObservedObject private var connection = ConnectionStatus.shared
    let retry: @MainActor () async -> Void

    func body(content: Content) -> some View {
        content
            .onChange(of: phase == .active && connection.online) { _, ready in
                guard ready, !AppRuntime.usesIsolatedUITestStorage else { return }
                Task { await retry() }
            }
    }
}

extension View {
    func retryOnReconnect(_ retry: @escaping @MainActor () async -> Void) -> some View {
        modifier(ConnectionRecovery(retry: retry))
    }
}
