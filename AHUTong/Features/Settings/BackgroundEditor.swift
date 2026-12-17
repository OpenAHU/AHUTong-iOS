import SwiftUI

struct BackgroundEditor: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State var draft: BackgroundDraft
    let store: AppBackgroundStore
    @State private var tab = Tab.crop
    @State private var dragStart: CGSize?
    @State private var zoomStart: CGFloat?
    @State private var saving = false
    @State private var failed = false
    @State private var previewing = false

    private enum Tab: String, CaseIterable { case crop = "构图", tone = "画面", motion = "视差" }

    var body: some View {
        GeometryReader { geometry in
            BackgroundPhotoView(image: draft.image, adjustments: draft.adjustments)
                .contentShape(Rectangle())
                .gesture(pan(in: geometry.size))
                .simultaneousGesture(zoom)
                .onTapGesture { previewing.toggle() }
                .accessibilityLabel("背景预览")
                .accessibilityHint("轻点切换全屏预览，可拖动和双指缩放")
                .accessibilityIdentifier("background.editor.preview")
        }
        .ignoresSafeArea()
        .overlay {
            if !previewing {
                VStack(spacing: 12) {
                    HStack {
                        Button("取消") { dismiss() }
                            .componentButton().tint(.primary).accessibilityIdentifier("background.editor.cancel")
                        Spacer()
                        Button("预览", systemImage: "eye") { previewing = true }
                            .labelStyle(.iconOnly).componentButton().tint(.primary)
                        Button("完成", action: save)
                            .componentButton(prominent: true).accessibilityIdentifier("background.editor.save")
                    }
                    .controlSize(.large)
                    Spacer(minLength: 0)
                    ViewThatFits(in: .vertical) {
                        controls
                        ScrollView { controls }
                    }
                    .padding(18)
                    .componentSurface(28, fill: Color(uiColor: .secondarySystemGroupedBackground))
                }
                .padding(16)
            }
        }
        .overlay { if saving { ProgressView("正在保存").padding().background(.regularMaterial, in: Capsule()) } }
        .disabled(saving)
        .interactiveDismissDisabled()
        .alert("未能保存背景", isPresented: $failed) { Button("好", role: .cancel) {} }
    }

    private var controls: some View {
        VStack(spacing: 16) {
            Picker("调整项目", selection: $tab) {
                ForEach(Tab.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("background.editor.tabs")

            switch tab {
            case .crop:
                HStack {
                    Button("旋转", systemImage: "rotate.right") {
                        draft.adjustments.turns = (draft.adjustments.turns + 1) % 4
                        draft.adjustments.pan = .zero
                    }
                    .accessibilityIdentifier("background.editor.rotate")
                    Button("镜像", systemImage: "arrow.left.and.right.righttriangle.left.righttriangle.right") {
                        draft.adjustments.mirrored.toggle()
                        draft.adjustments.pan.width.negate()
                    }
                    .accessibilityAddTraits(draft.adjustments.mirrored ? .isSelected : [])
                    Spacer()
                    Button("还原") { draft.adjustments = BackgroundAdjustments() }
                        .accessibilityIdentifier("background.editor.reset")
                }
                .componentButton().tint(.primary)
                adjustment("缩放", $draft.adjustments.zoom, 1...4, suffix: "×")
                Text("拖动调整位置，双指缩放，轻点图片隐藏工具栏。")
                    .font(.caption).foregroundStyle(.secondary)
            case .tone:
                adjustment("遮罩", $draft.adjustments.maskOpacity, 0...1)
                adjustment("亮度", $draft.adjustments.brightness, -0.5...0.5)
                adjustment("饱和度", $draft.adjustments.saturation, 0...2)
                adjustment("模糊", Binding(
                    get: { draft.adjustments.blurPixels(at: displayScale) },
                    set: { draft.adjustments.blur = $0 / displayScale }
                ), BackgroundAdjustments.blurRange, suffix: " px", step: BackgroundAdjustments.blurStep)
            case .motion:
                Toggle("动态视差", isOn: $draft.adjustments.motionEnabled)
                    .accessibilityIdentifier("background.editor.motion")
                adjustment("幅度", $draft.adjustments.motionRange, 4...24, suffix: " pt")
                    .disabled(!draft.adjustments.motionEnabled)
                Text(reduceMotion ? "系统已开启减弱动态效果，视差将暂停。" : "轻轻倾斜手机，背景会向相反方向移动。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func adjustment<T: BinaryFloatingPoint>(
        _ title: String, _ value: Binding<T>, _ range: ClosedRange<T>, suffix: String = "%", step: T.Stride? = nil
    ) -> some View where T.Stride: BinaryFloatingPoint {
        let number = Double(value.wrappedValue) * (suffix == "%" ? 100 : 1)
        let digits = step != nil ? 0...1 : (suffix == "×" ? 2...2 : 0...0)
        let label = number.formatted(.number.precision(.fractionLength(digits))) + suffix
        return HStack(spacing: 12) {
            Text(title).font(.subheadline)
            Group {
                if let step { Slider(value: value, in: range, step: step) }
                else { Slider(value: value, in: range) }
            }
            .accessibilityLabel(title)
            .accessibilityValue(label)
            Text(label)
                .font(.caption.monospacedDigit()).frame(minWidth: 48, alignment: .trailing)
        }
    }

    private func pan(in size: CGSize) -> some Gesture {
        DragGesture().onChanged { event in
            let start = dragStart ?? draft.adjustments.pan
            dragStart = start
            draft.adjustments.pan = draft.adjustments.translated(
                from: start, by: event.translation, image: draft.image.size, viewport: size)
        }.onEnded { _ in dragStart = nil }
    }

    private var zoom: some Gesture {
        MagnifyGesture().onChanged { event in
            let start = zoomStart ?? draft.adjustments.zoom
            zoomStart = start
            draft.adjustments.zoom = min(4, max(1, start * event.magnification))
        }.onEnded { _ in zoomStart = nil }
    }

    private func save() {
        guard !saving else { return }
        saving = true
        Task {
            defer { saving = false }
            do {
                try await store.save(draft)
                dismiss()
            } catch { failed = true }
        }
    }
}
