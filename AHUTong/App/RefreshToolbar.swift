import SwiftUI

/// One glass surface, sized by the real controls (a single circle or a capsule).
struct RefreshToolbar<Controls: View>: ToolbarContent {
    private let title: LocalizedStringKey
    private let disabled: Bool
    private let action: @MainActor () async -> Void
    private let controls: (RefreshTrigger) -> Controls
    @State private var phase: RefreshPhase = .idle
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("theme.color", store: AppRuntime.sessionDefaults) private var theme = AndroidThemeColor.defaultValue
    @Environment(\.colorScheme) private var colorScheme

    init(_ title: LocalizedStringKey, disabled: Bool = false,
         action: @escaping @MainActor () async -> Void,
         @ViewBuilder controls: @escaping (RefreshTrigger) -> Controls = { $0 }) {
        self.title = title
        self.disabled = disabled
        self.action = action
        self.controls = controls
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
            controls(RefreshTrigger(title: title, disabled: disabled, busy: phase != .idle, action: refresh))
        }
        .labelStyle(.iconOnly)
        .buttonStyle(ToolbarIconStyle())
        .tint(accent)
        .fixedSize()
    }

    @ViewBuilder private var outline: some View {
        if phase != .idle {
            RefreshOutline(moving: phase == .running && !reduceMotion)
                .foregroundStyle(accent)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    private func refresh() {
        guard phase == .idle, !disabled else { return }
        phase = .running
        Task { @MainActor in
            let firstFrame = ContinuousClock.now
            await action()
            // Keep a quick cache hit visible without delaying the request or its result.
            if !reduceMotion {
                try? await Task.sleep(until: firstFrame.advanced(by: .milliseconds(510)), clock: .continuous)
                phase = .complete
                try? await Task.sleep(for: .milliseconds(160))
            }
            phase = .idle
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

private enum RefreshPhase { case idle, running, complete }

private struct ToolbarIconStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 17, weight: .medium))
            .foregroundStyle(.tint)
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.48 : (enabled ? 1 : 0.45))
    }
}

private struct RefreshOutline: View {
    let moving: Bool
    @State private var start = Date()

    var body: some View {
        TimelineView(.animation(paused: !moving)) { timeline in
            Canvas { context, size in
                let bounds = CGRect(origin: .zero, size: size).insetBy(dx: 1.25, dy: 1.25)
                let path = Capsule().path(in: bounds)
                let stroke = StrokeStyle(lineWidth: 2, lineCap: .round)
                guard moving else {
                    context.stroke(path, with: .foreground, style: stroke)
                    return
                }
                let elapsed = max(0, timeline.date.timeIntervalSince(start))
                let phase = (elapsed / 1.45).truncatingRemainder(dividingBy: 1)
                let end = phase + 0.32
                var arc = path.trimmedPath(from: phase, to: min(1, end))
                if end > 1 { arc.addPath(path.trimmedPath(from: 0, to: end - 1)) }
                context.stroke(arc, with: .foreground, style: stroke)
            }
        }
    }
}
