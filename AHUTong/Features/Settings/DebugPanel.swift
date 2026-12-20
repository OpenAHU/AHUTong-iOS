#if DEBUG || AHUTONG_ALPHA
import SwiftUI

struct DebugPanel: View {
    let online: Bool
    @ObservedObject private var session = DebugSession.shared
    @Environment(\.openURL) private var openURL
    @State private var preview = false
    @State private var week = 8
    @State private var clock = GraduateSample.morning
    @State private var cardOnly = false
    @State private var checking = false
    @State private var sending = false
    @State private var denied = false
    @State private var message: String?
    @State private var manifest: String?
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
                Toggle("年报仅使用校园卡数据", isOn: $cardOnly)
            } header: { Text("模拟数据") } footer: {
                Text("使用虚构账号和课表。退出预览后返回这里，不更改登录、提醒或小组件。")
            }
            Section {
                Toggle(isOn: $session.showsFPS) {
                    Label("显示帧率", systemImage: "speedometer")
                }
                .accessibilityIdentifier("debug.fps")
            } footer: {
                Text("每半秒统计一次屏幕刷新回调，切到后台时暂停。")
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
                if online {
                    Button {
                        checking = true
                        Task { await check() }
                    } label: { Label("检查线上版本清单", systemImage: "arrow.clockwise") }
                    .disabled(checking)
                    .accessibilityIdentifier("debug.update.check")
                    if let manifest { Text(manifest).font(.footnote).foregroundStyle(.secondary) }
                }
            } header: { Text("TestFlight") } footer: {
                Text("模拟版本为当前构建号加一，按钮前往 Apple 的 TestFlight 页面。测试不会更改正式提醒记录。")
            }
            Section("本机信息") {
                LabeledContent("当前版本", value: "\(installed.version) (\(installed.build))")
                LabeledContent("系统版本", value: "iOS \(UIDevice.current.systemVersion)")
                Button("恢复调试默认值") {
                    session.reset()
                    week = 8
                    clock = GraduateSample.morning
                    cardOnly = false
                    denied = false
                    message = nil
                    manifest = nil
                }
                .disabled(sending || checking)
                .accessibilityIdentifier("debug.reset")
            }
        }
        .navigationTitle("调试模式")
        .navigationBarTitleDisplayMode(.inline)
        .fullScreenCover(isPresented: $preview) {
            GraduatePreview(week: week, clock: clock, cardOnly: cardOnly, online: online)
        }
    }

    private func send() async {
        defer { sending = false }
        guard let update = TestFlightUpdate.preview() else { message = "当前版本号无效"; return }
        do {
            let scheduled = try await session.schedule(update)
            denied = !scheduled
            message = denied ? "通知权限未开启，仍可预览弹窗。" : "已安排 5 秒后提醒，重复发送会替换待发送的测试通知。"
        } catch { message = "未能安排通知，请稍后重试。" }
    }

    private func check() async {
        defer { checking = false }
        do {
            let release = try await TestFlightUpdateMonitor().fetchManifest()
            let status = release.joinCode.isEmpty ? "未开放邀请" :
                TestFlightUpdate(release, installed: installed) == nil ? "没有更高版本" : "有可用更新"
            manifest = "线上 \(release.version) (\(release.build)) · \(status)"
        } catch NetworkError.unacceptableStatusCode(404) {
            manifest = "官网尚未提供版本清单（HTTP 404），暂时无法检测新版本。"
        } catch { manifest = "检查失败，请核对网络和线上版本清单。" }
    }
}
#endif
