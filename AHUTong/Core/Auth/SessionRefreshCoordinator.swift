import Foundation

/// App-wide equivalent of Android's TokenAuthenticator mutex. Every campus
/// client awaits the same refresh task instead of starting competing logins.
actor SessionRefreshCoordinator {
    static let shared = SessionRefreshCoordinator()

    private struct PendingTask {
        let id: UUID
        let task: Task<Void, Error>
    }

    struct Revision: Equatable, Sendable {
        fileprivate let account: UUID
        fileprivate let count: Int
    }

    private var activeRefreshes: [CampusSessionScope: PendingTask] = [:]
    private var account = UUID()
    private var revisions: [CampusSessionScope: Int] = [:]
    private var cookieWrite: PendingTask?

    func revision(scope: CampusSessionScope = .academic) -> Revision {
        Revision(account: account, count: revisions[scope, default: 0])
    }

    func checkAccount(_ observed: Revision) throws {
        guard observed.account == account else { throw CancellationError() }
    }

    func accountChanged() async {
        account = UUID()
        for refresh in activeRefreshes.values { refresh.task.cancel() }
        activeRefreshes.removeAll()
        // Finish any write already inside initialize() before replacing the account.
        _ = await cookieWrite?.task.result
    }

    // Web clients share one Rust cookie jar. Serialize the entire read/merge/write
    // across actor suspension points, and discard responses from an older login.
    func updateCookies(
        scope: CampusSessionScope, observed: Revision,
        operation: @escaping @Sendable () async throws -> Void
    ) async throws {
        try checkAccount(observed)
        guard observed == revision(scope: scope), activeRefreshes[scope] == nil else { return }
        let previous = cookieWrite?.task
        let id = UUID()
        let task = Task {
            _ = await previous?.result
            try checkAccount(observed)
            guard observed == revision(scope: scope) else { return }
            try await operation()
        }
        cookieWrite = PendingTask(id: id, task: task)
        defer { if cookieWrite?.id == id { cookieWrite = nil } }
        try await task.value
        try checkAccount(observed)
    }

    func refresh(
        scope: CampusSessionScope = .academic,
        observedRevision: Revision? = nil,
        operation: @escaping @Sendable () async throws -> Void
    ) async throws {
        if let observedRevision {
            try checkAccount(observedRevision)
            guard observedRevision == revision(scope: scope) else { return }
        }
        if let active = activeRefreshes[scope] {
            try await active.task.value
            if let observedRevision { try checkAccount(observedRevision) }
            return
        }

        let id = UUID()
        let pendingWrite = cookieWrite?.task
        let task = Task {
            defer { clearRefresh(id: id, scope: scope) }
            _ = await pendingWrite?.result
            try Task.checkCancellation()
            do {
                try await operation()
                try Task.checkCancellation()
                // Publish before waking any caller waiting on this task.
                revisions[scope, default: 0] += 1
            } catch {
                AppDiagnostics.shared.report(.sessionRefreshFailed, stage: .refresh, error: error, scope: scope)
                throw error
            }
        }
        activeRefreshes[scope] = PendingTask(id: id, task: task)
        try await task.value
        if let observedRevision { try checkAccount(observedRevision) }
    }

    private func clearRefresh(id: UUID, scope: CampusSessionScope) {
        guard activeRefreshes[scope]?.id == id else { return }
        activeRefreshes[scope] = nil
    }
}

enum CampusRequestRetryPolicy: Equatable, Sendable {
    case safeRead
    case sideEffecting

    static func automatic(forHTTPMethod method: String) -> Self {
        switch method.uppercased() {
        case "GET", "HEAD": .safeRead
        default: .sideEffecting
        }
    }

    var allowsAutomaticRetry: Bool {
        self == .safeRead
    }
}
