import PhotosUI
import SwiftUI

struct BackgroundSettingsView: View {
    @ObservedObject private var store = AppBackgroundStore.shared
    @AppStorage("theme.color") private var themeColor = AndroidThemeColor.defaultValue
    @State private var selectedPhoto: PhotosPickerItem?
    @State private var draft: BackgroundDraft?
    @State private var isImporting = false
    @State private var errorMessage: String?

    var body: some View {
        let photoTitle = store.image == nil ? "选择照片" : "更换照片"
        ComponentForm {
            Section {
                PhotosPicker(selection: $selectedPhoto, matching: .images) {
                    Label(photoTitle, systemImage: "photo")
                }
                .buttonStyle(PressFeedbackStyle())
                .disabled(isImporting)
                .accessibilityIdentifier("background.select")
                if isImporting { CenteredLoadingRow("正在导入...") }
            } footer: { Text("照片仅保存在本机。") }

            if let image = store.image {
                Section {
                    Button {
                        draft = BackgroundDraft(image: image, adjustments: store.adjustments)
                    } label: {
                        HStack(spacing: 16) {
                            BackgroundPhotoView(image: image, adjustments: store.adjustments)
                                .frame(width: 60, height: 96)
                                .clipShape(RoundedRectangle(cornerRadius: 12))
                            Label("编辑背景", systemImage: "crop.rotate")
                            Spacer()
                            Image(systemName: "chevron.right").font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                    .buttonStyle(PressFeedbackStyle())
                    .accessibilityIdentifier("background.edit")
                }
                Section {
                    VStack(alignment: .leading) {
                        HStack {
                            Text("遮罩不透明度")
                            Spacer()
                            Text(store.adjustments.maskOpacity, format: .percent.precision(.fractionLength(0)))
                                .foregroundStyle(.secondary).monospacedDigit()
                        }
                        Slider(value: $store.adjustments.maskOpacity, in: 0...1, step: 0.01)
                            .accessibilityLabel("遮罩不透明度")
                            .accessibilityIdentifier("background.opacity")
                    }
                    Toggle("动态视差", isOn: $store.adjustments.motionEnabled)
                        .accessibilityIdentifier("background.motion")
                } footer: { Text("浅色模式叠加白色遮罩，深色模式叠加黑色遮罩。背景随手机倾斜反向轻移，减弱动态效果时停用。") }
                Section {
                    Button("从背景图取主题色", systemImage: "eyedropper") {
                        if let color = store.themeColor { themeColor = color }
                    }
                    .buttonStyle(PressFeedbackStyle())
                    .disabled(store.themeColor == nil)
                    .accessibilityIdentifier("background.theme")
                    Button("清除背景", systemImage: "trash", role: .destructive) {
                        do { try store.clear() } catch { errorMessage = "未能清除背景，请重试。" }
                    }
                    .buttonStyle(PressFeedbackStyle())
                    .accessibilityIdentifier("background.clear")
                }
            }
        }
        .appBackground()
        .navigationTitle("背景")
        .navigationBarTitleDisplayMode(.inline)
        .fullScreenCover(item: $draft) { item in
            BackgroundEditor(draft: item, store: store)
        }
        .task(id: selectedPhoto) {
            guard let selectedPhoto else { return }
            isImporting = true
            defer {
                isImporting = false
                self.selectedPhoto = nil
            }
            do {
                guard let data = try await selectedPhoto.loadTransferable(type: Data.self) else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                draft = try await store.prepare(data)
            } catch is CancellationError {
                return
            } catch { errorMessage = "无法导入这张照片，请重试。" }
        }
        .alert("背景", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("好", role: .cancel) { errorMessage = nil }
        } message: { Text(errorMessage ?? "") }
    }
}
