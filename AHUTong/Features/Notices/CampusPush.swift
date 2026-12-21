import SwiftUI
import UserNotifications

@MainActor
final class CampusPush: ObservableObject {
    static let shared = CampusPush()
    private let subscriptions: NoticeSubscriptions?
    private let defaults: UserDefaults
    private let key = "campus-notices.subscriptions"
    private let deleteKey = "campus-notices.pending-delete"
    @Published private(set) var channels: Set<NoticeChannel>
    @Published private(set) var updating = false
    @Published private(set) var feedback: String?
    @Published private(set) var permissionDenied = false
    @Published var route: NoticeChannel?

    private var allowed = false
    private var saving = false
    private var waitingForToken = false
    private var timeout: Task<Void, Never>?

    private init() {
        let endpoint = Bundle.main.object(forInfoDictionaryKey: "AHUTongNoticeSubscriptions") as? String ?? ""
        subscriptions = NoticeSubscriptions(endpoint: endpoint)
        let store = AppRuntime.sessionDefaults
        defaults = store
        channels = Set((store.stringArray(forKey: key) ?? []).compactMap(NoticeChannel.init(rawValue:)))
    }

    var configured: Bool { subscriptions != nil && !AppRuntime.usesIsolatedUITestStorage }

    func restore(allowed: Bool) {
        guard configured else { return }
        self.allowed = allowed
        if !allowed && !channels.isEmpty {
            setChannels([])
        } else if !updating && (!channels.isEmpty || defaults.bool(forKey: deleteKey)) {
            synchronize()
        }
    }

    func toggle(_ channel: NoticeChannel) async {
        guard configured, allowed, !updating else { return }
        var desired = channels
        if !desired.insert(channel).inserted {
            desired.remove(channel)
        } else {
            permissionDenied = false
            do {
                guard try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) else {
                    permissionDenied = true
                    return
                }
            } catch { permissionDenied = true; return }
        }
        guard allowed, !updating else { return }
        setChannels(desired)
    }

    private func setChannels(_ desired: Set<NoticeChannel>) {
        permissionDenied = false
        channels = desired
        defaults.set(desired.map(\.rawValue), forKey: key)
        defaults.set(desired.isEmpty, forKey: deleteKey)
        if desired.isEmpty {
            route = nil
            UIApplication.shared.unregisterForRemoteNotifications()
        }
        synchronize()
    }

    func synchronize() {
        guard !saving, configured else { return }
        feedback = nil
        updating = true
        if channels.isEmpty {
            waitingForToken = false
            timeout?.cancel()
            save(token: nil)
        } else if allowed {
            waitingForToken = true
            timeout?.cancel()
            timeout = Task {
                try? await Task.sleep(for: .seconds(20))
                if !Task.isCancelled { registrationFailed() }
            }
            UIApplication.shared.registerForRemoteNotifications()
        }
    }

    func registrationFailed() {
        guard waitingForToken else { return }
        waitingForToken = false
        updating = false
        feedback = "暂时无法注册通知"
    }

    func received(_ deviceToken: Data) {
        guard configured, allowed, !channels.isEmpty, !saving else { return }
        waitingForToken = false
        timeout?.cancel()
        save(token: deviceToken)
    }

    private func save(token: Data?) {
        guard let subscriptions else { return }
        let requested = channels
        saving = true
        updating = true
        Task {
            do {
                try await subscriptions.sync(requested, token: token)
                if requested.isEmpty { defaults.removeObject(forKey: deleteKey) }
                feedback = nil
            } catch {
                feedback = requested.isEmpty ? "正在等待服务端取消订阅" : "订阅尚未同步"
            }
            saving = false
            updating = false
            if channels != requested { synchronize() }
        }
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

    nonisolated static func channel(for content: UNNotificationContent) -> NoticeChannel? {
        guard content.categoryIdentifier == "ahu.campus-notice",
              let name = content.userInfo["channel"] as? String else { return nil }
        return NoticeChannel(rawValue: name)
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler completion: @escaping @Sendable (UNNotificationPresentationOptions) -> Void) {
        #if DEBUG || AHUTONG_ALPHA || AHUTONG_TESTFLIGHT
        if notification.request.identifier == DebugSession.notificationID {
            completion([.banner, .list, .sound])
            return
        }
        #endif
        let channel = Self.channel(for: notification.request.content)
        Task { @MainActor in
            guard let channel, CampusPush.shared.channels.contains(channel) else { completion([]); return }
            completion([.banner, .list, .sound])
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler completion: @escaping @Sendable () -> Void) {
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier else { completion(); return }
        let channel = Self.channel(for: response.notification.request.content)
        let identifier = response.notification.request.identifier
        Task { @MainActor in
            #if DEBUG || AHUTONG_ALPHA || AHUTONG_TESTFLIGHT
            if identifier == DebugSession.notificationID { DebugSession.shared.prompt = TestFlightUpdate.preview() }
            #endif
            if let channel, CampusPush.shared.channels.contains(channel) { CampusPush.shared.route = channel }
            completion()
        }
    }
}
