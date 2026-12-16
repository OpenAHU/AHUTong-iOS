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
    let deadline: Date?
    let retry: @MainActor () async -> Void

    func body(content: Content) -> some View {
        let ready = phase == .active && connection.online && !AppRuntime.usesIsolatedUITestStorage
        content
            .task(id: ready ? deadline : nil) {
                guard ready, let deadline else { return }
                do { try await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow))) }
                catch { return }
                await retry()
            }
            .onChange(of: ready) { _, online in
                if online { Task { await retry() } }
            }
    }
}

extension View {
    func retryOnReconnect(_ retry: @escaping @MainActor () async -> Void) -> some View {
        modifier(ConnectionRecovery(deadline: nil, retry: retry))
    }

    // One delayed retry per explicit read, also eligible after reconnecting.
    // Only use for queries, never for order creation or payment submission.
    func recoverRead(at deadline: Date?, retry: @escaping @MainActor () async -> Void) -> some View {
        modifier(ConnectionRecovery(deadline: deadline) {
            await SessionRefreshCoordinator.$isPassive.withValue(true) { await retry() }
        })
    }
}
