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
                NavigationLink {
                    ScheduleTimelineDemo()
                } label: {
                    Label("课表时间线演示", systemImage: "clock")
                }
                .accessibilityIdentifier("debug.timeline")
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

private struct ScheduleTimelineDemo: View {
    @State private var graduate = false
    @State private var enabled = true
    @State private var clock = GraduateSample.morning.addingTimeInterval(310 * 60)
    @State private var week = 8
    @State private var selectedCourse: Course?

    private var minute: Int {
        let time = ScheduleCalendar.campus.dateComponents([.hour, .minute], from: clock)
        return (time.hour ?? 0) * 60 + (time.minute ?? 0)
    }

    var body: some View {
        AndroidScreen {
            VStack(spacing: 12) {
                VStack(spacing: 10) {
                    Picker("身份", selection: $graduate) {
                        Text("本科生").tag(false)
                        Text("研究生").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("debug.timeline.identity")
                    HStack(spacing: 16) {
                        DatePicker("模拟时间", selection: $clock, displayedComponents: .hourAndMinute)
                            .labelsHidden()
                            .environment(\.timeZone, ScheduleCalendar.campus.timeZone)
                        Toggle("显示时间线", isOn: $enabled)
                            .accessibilityIdentifier("debug.timeline.enabled")
                    }
                    HStack(spacing: 8) {
                        preset("上午", 8 * 60 + 30)
                        preset("午休", 13 * 60 + 10)
                        preset("下午", 14 * 60 + 30)
                    }
                    .buttonStyle(.bordered)
                    .font(.subheadline)
                }
                .padding(.horizontal, 16)
                ScrollView {
                    ScheduleWeekGrid(courses: graduate ? GraduateSample.courses : ScheduleViewModel.demoCourses,
                                     presentation: .init(), currentDisplayWeek: week, currentWeekdayIndex: 0,
                                     showAllCourses: false, compactPeriods: graduate,
                                     preview: .init(minute: minute, enabled: enabled),
                                     selectedWeek: $week, selectedCourse: $selectedCourse) {
                        ScheduleCalendar.date(week: $1, weekday: $0, currentWeek: 1, referenceDate: GraduateSample.monday)
                    }
                    .padding(.bottom, 48)
                }
            }
        }
        .navigationTitle("课表时间线演示")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .tabBar)
        .sheet(item: $selectedCourse) { CourseDetailView(course: $0) }
    }

    private func preset(_ label: String, _ value: Int) -> some View {
        Button {
            clock = GraduateSample.monday.addingTimeInterval(TimeInterval(value * 60))
        } label: {
            Text("\(label) \(ScheduleWeekGrid.clock(value))")
                .fontWeight(minute == value ? .semibold : .regular)
                .monospacedDigit()
                .frame(maxWidth: .infinity)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .accessibilityIdentifier("debug.timeline.\(value)")
    }
}
#endif
