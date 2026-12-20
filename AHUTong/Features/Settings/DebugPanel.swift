#if DEBUG || AHUTONG_ALPHA || AHUTONG_TESTFLIGHT
import SwiftUI

struct DebugPanel: View {
    let online: Bool
    @ObservedObject private var session = DebugSession.shared
    @Environment(\.openURL) private var openURL
    @State private var preview = false
    @State private var week = 8
    @State private var clock = GraduateSample.morning
    @State private var sending = false
    @State private var denied = false
    @State private var message: String?
    private let installed = ReleaseDiagnostics.current()

    var body: some View {
        ComponentForm {
            Section {
                Button { preview = true } label: {
                    Label("预览研究生体验", systemImage: "graduationcap")
                }
                .accessibilityIdentifier("debug.graduate")
                Stepper("第 \(week) 教学周", value: $week, in: 1...20)
                DatePicker("模拟时间", selection: $clock, displayedComponents: .hourAndMinute)
                    .environment(\.timeZone, ScheduleCalendar.campus.timeZone)
            } header: { Text("模拟数据") } footer: {
                Text("模拟数据不影响真实账号。")
            }
            Section {
                Toggle(isOn: $session.showsFPS) {
                    Label("显示帧率", systemImage: "speedometer")
                }
                .accessibilityIdentifier("debug.fps")
            } footer: {
                Text("每半秒统计屏幕回调频率，后台暂停。")
            }
            Section {
                Button {
                    session.prompt = TestFlightUpdate.preview()
                } label: { Label("预览更新弹窗", systemImage: "rectangle.on.rectangle") }
                .accessibilityIdentifier("debug.update.preview")
                Button {
                    sending = true
                    Task { await send() }
                } label: { Label("发送模拟更新通知", systemImage: "bell.badge") }
                .accessibilityIdentifier("debug.update.notify")
                .disabled(sending)
                if denied, let url = URL(string: UIApplication.openSettingsURLString) {
                    Button("前往系统设置开启通知") { openURL(url) }
                }
                if let message { Text(message).font(.footnote).foregroundStyle(.secondary) }
            } header: { Text("TestFlight") } footer: {
                Text("仅本机测试，不影响正式提醒。")
            }
            Section("本机信息") {
                LabeledContent("安大通", value: "\(installed.version) (\(installed.build))")
                LabeledContent("构建渠道", value: channel)
                LabeledContent("设备型号", value: Self.machine)
                LabeledContent("系统", value: ProcessInfo.processInfo.operatingSystemVersionString)
                if let screen {
                    let size = screen.nativeBounds.size
                    LabeledContent("屏幕", value: "\(Int(size.width)) × \(Int(size.height)) px")
                    LabeledContent("显示倍率", value: "\(screen.scale.formatted())×")
                    LabeledContent("最高刷新率", value: "\(screen.maximumFramesPerSecond) Hz")
                }
                let info = ProcessInfo.processInfo
                LabeledContent("处理器核心", value: String(info.processorCount))
                LabeledContent("物理内存", value: ByteCountFormatter.string(fromByteCount: Int64(info.physicalMemory), countStyle: .memory))
                LabeledContent("低电量模式", value: info.isLowPowerModeEnabled ? "开启" : "关闭")
                LabeledContent("时区", value: TimeZone.current.identifier)
            }
            Section {
                Button("恢复调试默认值") {
                    session.reset()
                    week = 8
                    clock = GraduateSample.morning
                    denied = false
                    message = nil
                }
                .disabled(sending)
                .accessibilityIdentifier("debug.reset")
            }
        }
        .navigationTitle("调试模式")
        .navigationBarTitleDisplayMode(.inline)
        .fullScreenCover(isPresented: $preview) {
            GraduatePreview(week: week, clock: clock, online: online)
        }
    }

    private func send() async {
        defer { sending = false }
        guard let update = TestFlightUpdate.preview() else { message = "当前版本号无效"; return }
        do {
            let scheduled = try await session.schedule(update)
            denied = !scheduled
            message = denied ? "未开启通知权限。" : "5 秒后提醒。"
        } catch { message = "未能安排通知，请稍后重试。" }
    }

    private var channel: String {
        #if AHUTONG_TESTFLIGHT
        "TestFlight"
        #elseif AHUTONG_ALPHA
        "Alpha"
        #else
        "Debug"
        #endif
    }

    private var screen: UIScreen? {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }?.screen
    }

    private static var machine: String {
        var system = utsname()
        uname(&system)
        return withUnsafeBytes(of: &system.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }
}
#endif
