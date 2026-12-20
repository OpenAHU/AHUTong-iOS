#if DEBUG || AHUTONG_ALPHA || AHUTONG_TESTFLIGHT
import SwiftUI
import UserNotifications

struct VersionTapSequence {
    private var last: TimeInterval?
    private(set) var remaining = 10

    mutating func register(at time: TimeInterval) -> Bool {
        if let last, !(0...1).contains(time - last) { remaining = 10 }
        last = time
        remaining -= 1
        guard remaining == 0 else { return false }
        self = Self()
        return true
    }
}

@MainActor
final class DebugSession: NSObject, ObservableObject, UNUserNotificationCenterDelegate {
    static let shared = DebugSession()
    nonisolated static let notificationID = "debug.testflight.update"
    @Published var showsFPS = false
    @Published var prompt: TestFlightUpdate?

    func registerNotifications() {
        UNUserNotificationCenter.current().delegate = self
    }

    static func request(for update: TestFlightUpdate) -> UNNotificationRequest {
        let content = UNMutableNotificationContent()
        content.title = "TestFlight 更新测试"
        content.body = update.message
        content.sound = .default
        return UNNotificationRequest(identifier: notificationID, content: content,
                                     trigger: UNTimeIntervalNotificationTrigger(timeInterval: 5, repeats: false))
    }

    func schedule(_ update: TestFlightUpdate) async throws -> Bool {
        let center = UNUserNotificationCenter.current()
        switch await center.notificationSettings().authorizationStatus {
        case .denied: return false
        case .notDetermined:
            guard try await center.requestAuthorization(options: [.alert, .sound]) else { return false }
        default: break
        }
        try await center.add(Self.request(for: update))
        return true
    }

    func reset() {
        prompt = nil
        showsFPS = false
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [Self.notificationID])
        center.removeDeliveredNotifications(withIdentifiers: [Self.notificationID])
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler completion: @escaping @Sendable (UNNotificationPresentationOptions) -> Void) {
        completion(notification.request.identifier == Self.notificationID ? [.banner, .list, .sound] : [])
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler completion: @escaping @Sendable () -> Void) {
        guard response.notification.request.identifier == Self.notificationID,
              response.actionIdentifier == UNNotificationDefaultActionIdentifier else { completion(); return }
        Task { @MainActor in
            self.prompt = TestFlightUpdate.preview()
            completion()
        }
    }
}

struct FrameRateSample {
    private var start: TimeInterval?
    private var frames = 0

    static func requestedRange(maximumFPS: Int) -> CAFrameRateRange {
        guard maximumFPS > 60 else { return .default }
        let peak = Float(maximumFPS)
        return CAFrameRateRange(minimum: 10, maximum: peak, preferred: peak)
    }

    mutating func record(at time: TimeInterval) -> Int? {
        guard let start, time > start, time - start < 2 else {
            self.start = time
            frames = 0
            return nil
        }
        frames += 1
        let duration = time - start
        guard duration >= 0.5 else { return nil }
        self.start = time
        defer { frames = 0 }
        return Int((Double(frames) / duration).rounded())
    }
}

struct DebugFPSOverlay: View {
    @Environment(\.scenePhase) private var phase
    @ObservedObject private var debug = DebugSession.shared

    var body: some View {
        if debug.showsFPS && phase == .active {
            FrameRateLabel()
                .frame(width: 70, height: 26)
                .padding(.trailing, 12).padding(.bottom, 72)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                .allowsHitTesting(false)
        }
    }
}

private struct FrameRateLabel: UIViewRepresentable {
    final class Meter: UILabel {
        private var sample = FrameRateSample()
        private var link: CADisplayLink?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            stop()
            guard let screen = window?.windowScene?.screen else { return }
            let link = CADisplayLink(target: self, selector: #selector(frame(_:)))
            link.preferredFrameRateRange = FrameRateSample.requestedRange(maximumFPS: screen.maximumFramesPerSecond)
            link.add(to: .main, forMode: .common)
            self.link = link
        }

        func stop() {
            link?.invalidate()
            link = nil
            sample = FrameRateSample()
            text = "— FPS"
        }

        @objc func frame(_ link: CADisplayLink) {
            if let fps = sample.record(at: link.timestamp) { text = "\(fps) FPS" }
        }
    }

    func makeUIView(context: Context) -> Meter {
        let meter = Meter()
        meter.text = "— FPS"
        meter.textColor = .white
        meter.font = .monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        meter.textAlignment = .center
        meter.backgroundColor = .black.withAlphaComponent(0.76)
        meter.layer.cornerRadius = 13
        meter.clipsToBounds = true
        meter.isUserInteractionEnabled = false
        meter.accessibilityIdentifier = "debug.fps.value"
        return meter
    }

    func updateUIView(_ view: Meter, context: Context) {}
    static func dismantleUIView(_ view: Meter, coordinator: ()) {
        view.stop()
    }
}
#endif
