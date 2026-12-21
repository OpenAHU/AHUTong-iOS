import SwiftUI

struct RefreshToolbar<Controls: View>: ToolbarContent {
    private let title: LocalizedStringKey
    private let disabled: Bool
    private let action: @MainActor () async -> Void
    private let controls: (RefreshTrigger) -> Controls
    @State private var refresh: ToolbarRefresh

    init(_ title: LocalizedStringKey, disabled: Bool = false, refresh: ToolbarRefresh = .init(),
         action: @escaping @MainActor () async -> Void,
         @ViewBuilder controls: @escaping (RefreshTrigger) -> Controls = { $0 }) {
        _refresh = State(initialValue: refresh)
        self.title = title
        self.disabled = disabled
        self.action = action
        self.controls = controls
    }

    var body: some ToolbarContent {
        ToolActionToolbar(animation: refresh.animation) {
            controls(RefreshTrigger(title: title, disabled: disabled, busy: refresh.isRunning) {
                refresh.start(disabled: disabled, action: action)
            })
        }
    }
}

@MainActor @Observable
final class ToolbarRefresh {
    private(set) var animation: RefreshAnimation?
    var isRunning: Bool { animation?.isRunning == true }

    func start(disabled: Bool, action: @escaping @MainActor () async -> Void) {
        guard !isRunning, !disabled else { return }
        animation = RefreshAnimation(start: .now)
        Task { @MainActor in
            await action()
            let completion = Date.now
            animation?.completion = completion
            try? await Task.sleep(for: .seconds(RefreshAnimation.finishDuration))
            // A new tap can start another request during the fade.
            if animation?.completion == completion { animation = nil }
        }
    }
}

/// Native glass capsule shared by tool screens, with an optional refresh outline.
struct ToolActionToolbar<Controls: View>: ToolbarContent {
    private let controls: Controls
    private let animation: RefreshAnimation?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("theme.color", store: AppRuntime.sessionDefaults) private var theme = AndroidThemeColor.defaultValue
    @Environment(\.colorScheme) private var colorScheme

    init(animation: RefreshAnimation? = nil, @ViewBuilder controls: () -> Controls) {
        self.animation = animation
        self.controls = controls()
    }

    var body: some ToolbarContent {
        if #available(iOS 26, *) {
            ToolbarItem(placement: .topBarTrailing) {
                buttons.glassEffect(.regular, in: Capsule()).overlay { outline }
            }
            .sharedBackgroundVisibility(.hidden)
        } else {
            ToolbarItem(placement: .topBarTrailing) {
                buttons.overlay { outline }
            }
        }
    }

    private var accent: Color {
        let color = AndroidThemeColor.color(for: theme)
        if #available(iOS 18, *), colorScheme == .dark {
            return color.mix(with: .white, by: 0.18)
        }
        return color
    }

    private var buttons: some View {
        HStack(spacing: 0) {
            controls
        }
        .labelStyle(.iconOnly)
        .buttonStyle(ToolbarIconStyle())
        .tint(accent)
        .fixedSize()
    }

    @ViewBuilder private var outline: some View {
        if let animation {
            RefreshOutline(animation: animation, reduceMotion: reduceMotion)
                .foregroundStyle(accent)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

struct RefreshTrigger: View {
    let title: LocalizedStringKey
    let disabled: Bool
    let busy: Bool
    let action: () -> Void

    var body: some View {
        Button(title, systemImage: "arrow.clockwise", action: action)
            // Keep the normal tint once the finger lifts. The action guards duplicate taps.
            .disabled(disabled && !busy)
            .accessibilityValue(busy ? "正在刷新" : "")
    }
}

struct RefreshAnimation {
    private static let fill = 0.9
    private static let hold = 0.2
    private static let fade = 0.5
    static let finishDuration = fill + hold + fade

    let start: Date
    var completion: Date?
    var isRunning: Bool { completion == nil }

    func frame(at date: Date, reduceMotion: Bool) -> (offset: Double, length: Double, opacity: Double) {
        let running = max(0, (completion ?? date).timeIntervalSince(start))
        let finishing = max(0, date.timeIntervalSince(completion ?? date))
        let fade = min(1, max(0, (finishing - Self.fill - Self.hold) / Self.fade))
        if reduceMotion { return (0, 1, 1 - fade) }

        // Grow from the arc actually on screen, even for an instant cache hit.
        let progress = min(1, finishing / Self.fill)
        let initial = 0.32 * min(1, running / 0.32)
        let length = initial + (1 - initial) * progress * progress * (3 - 2 * progress)
        let travel = running + Self.fill * progress * (1 - progress / 2)
        return ((travel / 1.45).truncatingRemainder(dividingBy: 1), length, 1 - fade)
    }
}

private struct ToolbarIconStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 17, weight: .medium))
            .foregroundStyle(.tint)
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.91 : 1)
            .opacity(configuration.isPressed ? 0.48 : (enabled ? 1 : 0.45))
            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: configuration.isPressed)
    }
}

private struct RefreshOutline: View {
    let animation: RefreshAnimation
    let reduceMotion: Bool

    var body: some View {
        TimelineView(.animation(paused: reduceMotion && animation.isRunning)) { timeline in
            Canvas { context, size in
                let bounds = CGRect(origin: .zero, size: size).insetBy(dx: 1.25, dy: 1.25)
                let path = Capsule().path(in: bounds)
                let stroke = StrokeStyle(lineWidth: 2, lineCap: .round)
                let (phase, length, opacity) = animation.frame(at: timeline.date, reduceMotion: reduceMotion)
                context.opacity = opacity
                if length >= 1 {
                    context.stroke(path, with: .foreground, style: stroke)
                    return
                }
                let end = phase + length
                var arc = path.trimmedPath(from: phase, to: min(1, end))
                if end > 1 { arc.addPath(path.trimmedPath(from: 0, to: end - 1)) }
                context.stroke(arc, with: .foreground, style: stroke)
            }
        }
    }
}
