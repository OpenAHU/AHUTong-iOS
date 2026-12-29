import AVFoundation
import SwiftUI

struct LockerSelectView: View {
    @ObservedObject var model: LockerViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var expandedSites: Set<String> = []
    @State private var showsScanner = false

    private var catalog: LockerCatalog {
        LockerCatalog(
            enabled: model.enabled,
            multiCabinetEnabled: model.multiEnabled,
            cabinets: model.cabinets
        )
    }

    var body: some View {
        ComponentList {
            let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
            if model.cabinets.isEmpty {
                ContentUnavailableView(
                    model.loadingConfig ? "正在加载柜机列表" : "暂无柜机",
                    systemImage: "takeoutbag.and.cup.and.straw",
                    description: Text(model.loadingConfig ? "请稍候" : "可点击下方扫码反馈缺失柜机")
                )
            } else if !trimmed.isEmpty {
                let matches = model.cabinets.filter { cab in
                    cab.name.localizedStandardContains(trimmed)
                        || cab.group.localizedStandardContains(trimmed)
                        || cab.campus.localizedStandardContains(trimmed)
                        || cab.cabinetNo.localizedStandardContains(trimmed)
                }
                if matches.isEmpty {
                    ContentUnavailableView("未匹配到柜机", systemImage: "magnifyingglass")
                } else {
                    Section {
                        ForEach(matches) { cab in
                            cabinetRow(cab, subtitle: [cab.campus, cab.group].filter { !$0.isEmpty }.joined(separator: " · "))
                        }
                    }
                }
            } else {
                ForEach(LockerProtocol.buildCampusTree(cabinets: model.cabinets, multiCabinetEnabled: model.multiEnabled)) { campus in
                    Section(campus.campus) {
                        ForEach(campus.sites) { site in
                            if model.multiEnabled && site.isMultiCabinet {
                                multiSiteRows(site)
                            } else {
                                ForEach(site.cabinets) { cab in
                                    cabinetRow(cab, subtitle: site.isMultiCabinet && cab.name != site.group ? site.group : nil)
                                }
                            }
                        }
                    }
                }
            }

            Section {
                Button {
                    showsScanner = true
                } label: {
                    Label(model.submitting ? "正在提交反馈…" : "没有需要的柜机？扫码反馈", systemImage: "qrcode.viewfinder")
                }
                .disabled(model.submitting)
                .accessibilityIdentifier("locker.feedback-scan")
            } footer: {
                if !model.submitStatus.isEmpty {
                    Text(model.submitStatus)
                        .foregroundStyle(model.submitError ? .red : .secondary)
                }
            }
        }
        .navigationTitle("选择柜机")
        .searchable(text: $query, prompt: "搜索柜机名称或位置")
        .sheet(isPresented: $showsScanner) {
            LockerFeedbackScanSheet { raw in
                showsScanner = false
                model.onFeedbackScanned(raw)
            }
        }
    }

    @ViewBuilder
    private func multiSiteRows(_ site: LockerSiteGroup) -> some View {
        let isExpanded = expandedSites.contains(site.id)
        let isSelected = model.selection == .group(site.id)
        HStack(spacing: 8) {
            Button {
                model.selectGroup(site.id)
                dismiss()
            } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(LockerProtocol.groupLabel(location: site.group, count: site.cabinets.count))
                            .foregroundStyle(.primary)
                        if isSelected {
                            Text("当前选择")
                                .font(.caption)
                                .foregroundStyle(.tint)
                        }
                    }
                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button {
                if isExpanded { expandedSites.remove(site.id) }
                else { expandedSites.insert(site.id) }
            } label: {
                Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 36, height: 36)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isExpanded ? "收起\(site.group)单台柜机" : "展开\(site.group)单台柜机")
        }
        if isExpanded {
            ForEach(site.cabinets) { cab in
                cabinetRow(cab, subtitle: nil)
                    .padding(.leading, 18)
            }
        }
    }

    private func cabinetRow(_ cab: LockerCabinet, subtitle: String?) -> some View {
        let isSelected = model.selection == .cabinet(cab.sn)
        return Button {
            model.selectCabinet(cab.sn)
            dismiss()
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(cab.name).foregroundStyle(.primary)
                    if let subtitle, !subtitle.isEmpty {
                        Text(subtitle).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if isSelected {
                    Image(systemName: "checkmark")
                        .foregroundStyle(.tint)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

struct LockerFeedbackScanSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    let onDecoded: (String) -> Void
    @State private var cameraAllowed = false
    @State private var isChecking = true
    @State private var isHandling = false
    @State private var torchAvailable = false
    @State private var torchOn = false
    @State private var failure: String?

    private var supportsCamera: Bool {
        #if targetEnvironment(simulator)
        false
        #else
        true
        #endif
    }

    var body: some View {
        NavigationStack {
            Group {
                if cameraAllowed && supportsCamera {
                    ScannerCamera(
                        isRunning: !isHandling && failure == nil && scenePhase == .active,
                        torchOn: torchOn,
                        onCode: { raw in
                            guard !isHandling else { return }
                            isHandling = true
                            onDecoded(raw)
                        },
                        onTorchState: { available, enabled in
                            torchAvailable = available
                            torchOn = enabled
                        },
                        onFailure: { failure = $0 }
                    )
                    .ignoresSafeArea()
                    .overlay {
                        Image(systemName: "viewfinder")
                            .font(.system(size: 210, weight: .ultraLight))
                            .foregroundStyle(.white.opacity(0.75))
                            .accessibilityHidden(true)
                            .allowsHitTesting(false)
                    }
                } else if isChecking {
                    ProgressView()
                } else {
                    ContentUnavailableView {
                        Label("暂时无法扫码", systemImage: "qrcode.viewfinder")
                    } description: {
                        Text(cameraAllowed ? "请在支持相机扫描的 iPhone 上扫描柜机二维码。" : "允许安大通使用相机后即可扫码反馈。")
                    } actions: {
                        if !cameraAllowed, let settingsURL = URL(string: UIApplication.openSettingsURLString) {
                            Link("打开系统设置", destination: settingsURL)
                        }
                    }
                }
            }
            .navigationTitle("扫码反馈柜机")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
                if supportsCamera && cameraAllowed {
                    ToolbarItem(placement: .bottomBar) {
                        Button(torchOn ? "关闭手电筒" : "打开手电筒",
                               systemImage: torchOn ? "flashlight.on.fill" : "flashlight.off.fill") {
                            torchOn.toggle()
                        }
                        .disabled(!torchAvailable)
                    }
                }
            }
            .safeAreaInset(edge: .bottom) {
                Text("请扫描小煌柜屏幕或柜身上的取餐二维码")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding()
            }
            .alert("扫码失败", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
                Button("重试", role: .cancel) { isHandling = false }
            } message: {
                Text(failure ?? "")
            }
            .task { await checkCamera() }
        }
    }

    private func checkCamera() async {
        #if targetEnvironment(simulator)
        cameraAllowed = true
        #else
        cameraAllowed = switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: true
        case .notDetermined: await AVCaptureDevice.requestAccess(for: .video)
        default: false
        }
        #endif
        isChecking = false
    }
}
