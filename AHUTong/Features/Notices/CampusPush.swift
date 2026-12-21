import CryptoKit
import SwiftUI
import UserNotifications

enum PushDestination: Equatable, Sendable {
    case notice(NoticeChannel, URL?)
    case testFlight([Int])

    init?(_ content: UNNotificationContent, installed: ReleaseDiagnostics = .testFlightBaseline()) {
        let data = content.userInfo
        switch content.categoryIdentifier {
        case "ahu.campus-notice":
            guard let name = data["channel"] as? String, let channel = NoticeChannel(rawValue: name) else { return nil }
            self = .notice(channel, (data["url"] as? String).flatMap(channel.article))
        case "ahu.testflight":
            guard let version = data["version"] as? String, let build = data["build"] as? Int,
                  let next = TestFlightManifest(version: version, build: build, joinCode: "").number,
                  let current = installed.testFlightNumber, current.lexicographicallyPrecedes(next) else { return nil }
            self = .testFlight(next)
        default: return nil
        }
    }
}

struct PushSelection: Equatable, Sendable {
    var campuses: Set<NoticeChannel>
    var updates: Bool

    init(_ stored: [String]? = nil, supportsUpdates: Bool) {
        campuses = stored.map { Set($0.compactMap(NoticeChannel.init(rawValue:))) } ?? Set(NoticeChannel.allCases)
        updates = supportsUpdates && (stored?.contains("testflight") ?? true)
    }

    var values: [String] {
        (campuses.map(\.rawValue) + (updates ? ["testflight"] : [])).sorted()
    }

    subscript(channel: NoticeChannel) -> Bool {
        get { campuses.contains(channel) }
        set {
            if newValue { campuses.insert(channel) }
            else { campuses.remove(channel) }
        }
    }

    var isEmpty: Bool { campuses.isEmpty && !updates }
}

@MainActor
final class CampusPush: ObservableObject {
    static let shared = CampusPush(
        subscriptions: AppRuntime.usesIsolatedUITestStorage ? nil : .configured,
        store: AppRuntime.sessionDefaults
    )
    private let subscriptions: NoticeSubscriptions?
    private let defaults: UserDefaults
    private let key = "campus-notices.subscriptions"
    private let deleteKey = "campus-notices.pending-delete"
    private let selectionKey = "push.preferences"
    // Older builds stored the graduate choice even when it was hidden for undergraduates.
    private let undergraduateOptInKey = "push.preferences.undergraduate.graduate"
    private var postgraduate = false
    private var preferences: PushSelection
    @Published private(set) var selection: PushSelection
    @Published private(set) var enabled: Bool
    @Published private(set) var updating = false
    @Published private(set) var feedback: String?
    @Published private(set) var permissionDenied = false
    #if AHUTONG_ALPHA
    @Published private(set) var deviceDigest: String?
    #endif
    @Published var route: PushDestination?
    @Published var foregroundUpdate: [Int]?

    private var allowed = false
    private var saving = false
    private var waitingForToken = false
    private var registrationToken: Data?
    private var lastSync: Date?
    private var timeout: Task<Void, Never>?
    private var retry: Task<Void, Never>?
    private var retrySeconds = 15
    private let register: @MainActor () -> Void
    private let waitToRetry: @MainActor (Int) async throws -> Bool

    init(subscriptions: NoticeSubscriptions?, store: UserDefaults,
         register: @escaping @MainActor () -> Void = { UIApplication.shared.registerForRemoteNotifications() },
         waitToRetry: @escaping @MainActor (Int) async throws -> Bool = { delay in
             try await Task.sleep(for: .seconds(delay))
             return UIApplication.shared.applicationState == .active
         }) {
        self.subscriptions = subscriptions
        self.register = register
        self.waitToRetry = waitToRetry
        defaults = store
        let active = store.stringArray(forKey: key) ?? []
        let stored = store.stringArray(forKey: selectionKey) ?? (active.isEmpty ? nil : active)
        #if AHUTONG_TESTFLIGHT || AHUTONG_ALPHA
        let supportsUpdates = true
        #else
        let supportsUpdates = false
        #endif
        preferences = PushSelection(stored, supportsUpdates: supportsUpdates)
        let registered = PushSelection(active, supportsUpdates: supportsUpdates)
        selection = active.isEmpty ? preferences : registered
        if let stored, store.object(forKey: selectionKey) == nil { store.set(stored, forKey: selectionKey) }
        enabled = !registered.isEmpty
    }

    var configured: Bool { subscriptions != nil }
    // Existing installations can check in-app until the user explicitly opts out.
    var permitsUpdateChecks: Bool {
        configured && selection.updates && (enabled || defaults.object(forKey: key) == nil)
    }

    private var current: PushSelection { enabled ? selection : PushSelection([], supportsUpdates: false) }

    func accepts(_ destination: PushDestination) -> Bool {
        guard enabled && configured else { return false }
        switch destination {
        case .notice(let channel, _): return selection.campuses.contains(channel)
        case .testFlight: return selection.updates
        }
    }

    func restore(allowed: Bool, postgraduate: Bool = false) {
        self.allowed = allowed
        self.postgraduate = allowed && postgraduate
        var resolved = preferences
        if !self.postgraduate { resolved[.graduate] = defaults.bool(forKey: undergraduateOptInKey) }
        let changed = selection != resolved
        selection = resolved
        guard configured else { return }
        if let route, !accepts(route) { self.route = nil }
        if !allowed && enabled {
            setEnabled(false)
        } else if allowed && enabled && changed {
            setEnabled(!selection.isEmpty)
        } else if !updating && (enabled || defaults.bool(forKey: deleteKey)),
                  lastSync.map({ Date().timeIntervalSince($0) >= 3600 }) ?? true {
            synchronize()
        }
    }

    // A pending DELETE has no channels, so local choices can still be edited.
    var canEditSelection: Bool { !updating || (!enabled && saving) }

    func changeSelection(_ desired: PushSelection) {
        guard canEditSelection, desired != selection else { return }
        var saved = desired
        if !postgraduate {
            defaults.set(desired[.graduate], forKey: undergraduateOptInKey)
            saved[.graduate] = preferences[.graduate]
        }
        preferences = saved
        selection = desired
        if enabled { setEnabled(!desired.isEmpty) }
        else { defaults.set(preferences.values, forKey: selectionKey) }
    }

    func request(_ enable: Bool) async {
        guard configured, allowed, !updating, enable != enabled else { return }
        if enable {
            guard !selection.isEmpty else { return }
            updating = true
            let granted = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
            updating = false
            guard granted == true else { permissionDenied = true; return }
        }
        guard allowed else { return }
        setEnabled(enable)
    }

    private func setEnabled(_ enable: Bool) {
        permissionDenied = false
        enabled = enable
        defaults.set(preferences.values, forKey: selectionKey)
        defaults.set(current.values, forKey: key)
        defaults.set(!enabled, forKey: deleteKey)
        if let route, !accepts(route) { self.route = nil }
        if !current.updates { foregroundUpdate = nil }
        if !enabled {
            registrationToken = nil
            #if AHUTONG_ALPHA
            deviceDigest = nil
            #endif
            UIApplication.shared.unregisterForRemoteNotifications()
        }
        lastSync = nil
        retrySeconds = 15
        synchronize()
    }

    func synchronize() {
        guard !saving, configured else { return }
        retry?.cancel()
        retry = nil
        feedback = nil
        updating = true
        timeout?.cancel()
        if !enabled {
            waitingForToken = false
            save(token: nil)
        } else if allowed, let registrationToken {
            save(token: registrationToken)
        } else if allowed {
            waitingForToken = true
            timeout = Task {
                try? await Task.sleep(for: .seconds(20))
                if !Task.isCancelled { registrationFailed() }
            }
            register()
        }
    }

    func registrationFailed() {
        guard waitingForToken else { return }
        waitingForToken = false
        updating = false
        feedback = "暂时无法注册通知，将自动重试。"
        scheduleRetry()
    }

    private func scheduleRetry() {
        retry?.cancel()
        let delay = retrySeconds
        retrySeconds = min(900, delay * 2)
        retry = Task { [weak self, waitToRetry] in
            guard (try? await waitToRetry(delay)) == true, let self, !Task.isCancelled,
                  !updating, (allowed && enabled) || defaults.bool(forKey: deleteKey) else { return }
            synchronize()
        }
    }

    func received(_ deviceToken: Data) {
        guard configured, allowed, enabled else { return }
        waitingForToken = false
        timeout?.cancel()
        #if AHUTONG_ALPHA
        let hex = deviceToken.map { String(format: "%02x", $0) }.joined()
        deviceDigest = SHA256.hash(data: Data(hex.utf8)).map { String(format: "%02x", $0) }.joined()
        #endif
        registrationToken = deviceToken
        if !saving { save(token: deviceToken) }
    }

    private func save(token: Data?) {
        guard let subscriptions else { return }
        retry?.cancel()
        retry = nil
        let requested = current
        saving = true
        updating = true
        Task {
            do {
                try await subscriptions.sync(requested.campuses, token: token, installed: requested.updates ? .testFlightBaseline() : nil)
                if requested.isEmpty { defaults.removeObject(forKey: deleteKey) }
                feedback = nil
                lastSync = Date()
                retrySeconds = 15
            } catch {
                let status = requested.isEmpty ? "本机已关闭通知，退订尚未同步" : "通知设置尚未同步"
                let reason: String
                switch error {
                case NetworkError.unacceptableStatusCode(let code): reason = "（HTTP \(code)）"
                case let error as URLError: reason = "（网络错误 \(error.code.rawValue)）"
                case is SecureStoreError: reason = "（无法访问钥匙串）"
                default: reason = ""
                }
                feedback = "\(status)\(reason)，将自动重试。"
                lastSync = nil
                scheduleRetry()
            }
            saving = false
            updating = false
            if current != requested || (enabled && registrationToken != token) { synchronize() }
        }
    }
}

struct PushPreferencesView: View {
    @ObservedObject private var push = CampusPush.shared
    #if AHUTONG_ALPHA
    @State private var copiedDigest = false
    #endif

    var body: some View {
        ComponentForm {
            Section {
                Toggle("接收通知", isOn: Binding(get: { push.enabled }, set: { enabled in
                    Task { await push.request(enabled) }
                }))
                .disabled(!push.configured || push.updating || push.selection.isEmpty)
                if push.updating { CenteredLoadingRow("正在同步...") }
                if push.permissionDenied, let url = URL(string: UIApplication.openSettingsURLString) {
                    Link("在系统设置中允许通知", destination: url)
                } else if let feedback = push.feedback {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(feedback).font(.footnote).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Button("重新同步") { push.synchronize() }.disabled(push.updating)
                    }
                }
            } footer: {
                Text("启用 APNs 推送通知")
            }
            #if AHUTONG_TESTFLIGHT || AHUTONG_ALPHA
            Section {
                Toggle("TestFlight 更新", isOn: Binding(get: { push.selection.updates }, set: { value in
                    var selection = push.selection
                    selection.updates = value
                    push.changeSelection(selection)
                }))
                .accessibilityIdentifier("preferences.testflight-notifications")
                .disabled(!push.canEditSelection)
            } footer: {
                Text("启用更新推送")
            }
            #endif
            #if AHUTONG_ALPHA
            if let digest = push.deviceDigest {
                Section("沙盒验证") {
                    Button {
                        UIPasteboard.general.setItems([["public.utf8-plain-text": digest]],
                            options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(120)])
                        copiedDigest = true
                    } label: {
                        Label(copiedDigest ? "已复制到本机，2 分钟内有效" : "复制本机推送摘要",
                              systemImage: copiedDigest ? "checkmark.circle" : "doc.on.doc")
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .task(id: copiedDigest) {
                        guard copiedDigest else { return }
                        try? await Task.sleep(for: .seconds(3))
                        if !Task.isCancelled { copiedDigest = false }
                    }
                }
            }
            #endif
            Section("校园通知") {
                ForEach(NoticeChannel.allCases) { channel in
                    Toggle(channel.title, isOn: Binding(get: { push.selection[channel] }, set: { value in
                        var selection = push.selection
                        selection[channel] = value
                        push.changeSelection(selection)
                    }))
                    .accessibilityIdentifier("preferences.push.\(channel.rawValue)")
                }.disabled(!push.canEditSelection)
            }
        }
        .navigationTitle("推送通知")
        .navigationBarTitleDisplayMode(.inline)
    }
}

final class CampusNotificationDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        return true
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken token: Data) {
        CampusPush.shared.received(token)
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        CampusPush.shared.registrationFailed()
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler completion: @escaping @Sendable (UNNotificationPresentationOptions) -> Void) {
        #if DEBUG || AHUTONG_ALPHA || AHUTONG_TESTFLIGHT
        if notification.request.identifier == DebugSession.notificationID {
            completion([.banner, .list, .sound])
            return
        }
        #endif
        let destination = PushDestination(notification.request.content)
        Task { @MainActor in
            guard let destination, CampusPush.shared.accepts(destination) else { completion([]); return }
            if case let .testFlight(number) = destination {
                CampusPush.shared.foregroundUpdate = number
                completion([])
            } else { completion([.banner, .list, .sound]) }
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler completion: @escaping @Sendable () -> Void) {
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier else { completion(); return }
        let destination = PushDestination(response.notification.request.content)
        let identifier = response.notification.request.identifier
        Task { @MainActor in
            #if DEBUG || AHUTONG_ALPHA || AHUTONG_TESTFLIGHT
            if identifier == DebugSession.notificationID { DebugSession.shared.prompt = TestFlightUpdate.preview() }
            #endif
            if let destination, CampusPush.shared.accepts(destination) { CampusPush.shared.route = destination }
            completion()
        }
    }
}
