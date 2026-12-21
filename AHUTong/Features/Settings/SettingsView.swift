import AppIntents
import SwiftUI

private enum SettingsRoute: Hashable {
    case preferences, licenses, contributors, feedback
}

struct SettingsView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.openURL) private var openURL
    @EnvironmentObject private var toastCenter: AppToastCenter
    @ObservedObject var onboardingModel: OnboardingViewModel
    @ObservedObject var appModel: AppModel
    @State private var showClearConfirmation = false
    @State private var showUpdateLog = false
    #if !AHUTONG_TESTFLIGHT && !AHUTONG_ALPHA
    @State private var updateResult: AppUpdateResult?
    @State private var isCheckingUpdate = false
    #endif
    @State private var showsPrivacyConsent = false
    #if DEBUG || AHUTONG_ALPHA || AHUTONG_TESTFLIGHT
    @State private var taps = VersionTapSequence()
    @State private var showDiagnostics = false
    #endif

    var body: some View {
        ComponentForm {
            Section {
                appCard
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }
            Section("账户信息") { accountCard }
            Section {
                NavigationLink(value: SettingsRoute.preferences) { Label("偏好设置", systemImage: "slider.horizontal.3") }
                .buttonStyle(PressFeedbackStyle())
                .accessibilityIdentifier("settings.preferences")
            }
            Section("关于") {
                NavigationLink(value: SettingsRoute.licenses) {
                    Label("开源协议", systemImage: "doc.text")
                }
                .buttonStyle(PressFeedbackStyle())
                NavigationLink(value: SettingsRoute.contributors) {
                    Label("贡献名单", systemImage: "person.2")
                }
                .buttonStyle(PressFeedbackStyle())
                .accessibilityIdentifier("settings.contributors")
                NavigationLink(value: SettingsRoute.feedback) { Label("意见反馈", systemImage: AndroidParitySymbol.feedback) }
                    .buttonStyle(PressFeedbackStyle())
                    .accessibilityIdentifier("settings.feedback")
                settingsButton("清除本机数据", systemImage: "line.3.horizontal.decrease.circle") {
                    showClearConfirmation = true
                }
                .accessibilityIdentifier("settings.clear-data")
                #if !AHUTONG_TESTFLIGHT && !AHUTONG_ALPHA
                settingsButton(isCheckingUpdate ? "正在检查..." : "检查更新", systemImage: "arrow.triangle.2.circlepath") {
                    guard !isCheckingUpdate else { return }
                    isCheckingUpdate = true
                    Task {
                        defer { isCheckingUpdate = false }
                        do {
                            let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
                            updateResult = try await AppUpdateChecker().check(currentVersion: version)
                        } catch {
                            updateResult = AppUpdateResult(message: "检查更新失败：\(error.localizedDescription)", destination: nil)
                        }
                    }
                }
                .disabled(isCheckingUpdate)
                #endif
                settingsButton("更新说明", systemImage: "doc.text") { showUpdateLog = true }
                    .accessibilityIdentifier("settings.update-notes")
            }
        }
        .appBackground()
        .navigationTitle("设置")
        .navigationBarTitleDisplayMode(.large)
        .toolbar(.visible, for: .navigationBar)
        #if DEBUG || AHUTONG_ALPHA || AHUTONG_TESTFLIGHT
        .navigationDestination(isPresented: $showDiagnostics) {
            DebugPanel(online: onboardingModel.consent.privacyDecision == .accepted).androidDetailScreen()
        }
        .onDisappear { taps = VersionTapSequence() }
        #endif
        .navigationDestination(for: SettingsRoute.self) { route in
            switch route {
            case .preferences:
                AndroidPreferencesView(onboardingModel: onboardingModel, appModel: appModel).androidDetailScreen()
            case .licenses: ThirdPartyLicensesView().androidDetailScreen()
            case .contributors: ContributorsView().androidDetailScreen()
            case .feedback: FeedbackView().androidDetailScreen()
            }
        }
        .confirmationDialog("清除本机数据？", isPresented: $showClearConfirmation, titleVisibility: .visible) {
            Button("清除", role: .destructive) {
                Task {
                    let issues = await appModel.resetLocalData(consent: onboardingModel)
                    if issues.isEmpty {
                        toastCenter.show("已清除本机数据")
                    } else {
                        toastCenter.show("部分数据未能清除（\(issues.joined(separator: "、"))），请重试。", duration: .seconds(8))
                    }
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将退出登录，清除本机课表、缓存、偏好、背景副本和隐私选择，并取消课程提醒。相册原图不受影响。待确认的支付记录会保留。手动添加的课表码需在小组件中清除。")
        }
        .alert("更新说明", isPresented: $showUpdateLog) {
            Button("确定", role: .cancel) {}
        } message: {
            Text(verbatim: Self.currentReleaseNotes)
        }
        #if !AHUTONG_TESTFLIGHT && !AHUTONG_ALPHA
        .alert("检查更新", isPresented: Binding(
            get: { updateResult != nil },
            set: { if !$0 { updateResult = nil } }
        )) {
            if let destination = updateResult?.destination {
                Button("查看") { openURL(destination) }
            }
            Button("知道了", role: .cancel) { updateResult = nil }
        } message: { Text(updateResult?.message ?? "") }
        #endif
        .sheet(isPresented: $showsPrivacyConsent) {
            PrivacyConsentSheet(
                accept: onboardingModel.consent.privacyDecision == .accepted ? nil : {
                    Task {
                        await onboardingModel.setPrivacyDecisionAndConfirm(.accepted)
                        await appModel.prepareForRealLogin()
                        showsPrivacyConsent = false
                        toastCenter.show("已同意，请登录校园账号")
                    }
                }
            )
        }
    }

    private static let currentReleaseNotes: String = {
        let bundle = Bundle.main
        guard let version = bundle.object(forInfoDictionaryKey: "AHUTongTestFlightVersion") as? String,
              let build = bundle.object(forInfoDictionaryKey: "AHUTongTestFlightBuild") as? String,
              let url = bundle.url(forResource: "TestFlight-\(version)-\(build)-zh-Hans", withExtension: "txt"),
              let text = try? String(contentsOf: url, encoding: .utf8) else {
            return "暂无本次更新说明。"
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }()

    private var appCard: some View {
        HStack(spacing: 16) {
            Image("AppMark")
                .resizable()
                .scaledToFit()
                .frame(width: 72, height: 72)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            VStack(alignment: .leading, spacing: 4) {
                Text("安大通").font(.title2)
                AppVersionLabel()
                    .font(.headline).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 24).padding(.vertical, 16)

        .componentSurface(26, fill: AndroidParityPalette.primaryContainer(colorScheme))
        #if DEBUG || AHUTONG_ALPHA || AHUTONG_TESTFLIGHT
        .contentShape(Rectangle())
        .onTapGesture {
            if taps.register(at: ProcessInfo.processInfo.systemUptime) {
                toastCenter.dismiss()
                showDiagnostics = true
            } else if taps.remaining <= 4 {
                toastCenter.show("再点 \(taps.remaining) 次进入调试模式", duration: .seconds(1))
            }
        }
        #endif
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("settings.app-card")
    }

    private var accountCard: some View {
        let user: User? = switch appModel.sessionState {
        case let .authenticated(user), let .experience(user): user
        default: nil
        }
        return VStack(alignment: .leading, spacing: 28) {
            Text(appModel.isExperienceMode ? user?.name ?? "未登录" : user?.studentID ?? "未登录")
                .font(.title2)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .accessibilityIdentifier("settings.account-id")
            if appModel.isPostgraduate {
                Label("研究生教务", systemImage: "graduationcap")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
            }
            Button {
                if appModel.isExperienceMode {
                    if onboardingModel.consent.privacyDecision == .accepted {
                        Task { await appModel.prepareForRealLogin() }
                    } else {
                        showsPrivacyConsent = true
                    }
                } else {
                    Task { await appModel.signOut() }
                }
            } label: {
                Label(
                    appModel.isExperienceMode ? "登录真实账号" : "重新登录",
                    systemImage: "rectangle.portrait.and.arrow.forward"
                )
                    .font(.headline)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(PressFeedbackStyle())
            .accessibilityIdentifier("settings.account-login")
        }
        .padding(.vertical, 8)
    }

    private func settingsButton(_ title: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage).frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(PressFeedbackStyle())
    }

}

private struct ShortcutsGuideView: View {
    @Environment(\.openURL) private var openURL
    var body: some View {
        AndroidScreen {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    AndroidHeader(title: "Siri 与快捷指令")
                    Text("打开付款码、扫一扫，或查询某天的课表")
                        .foregroundStyle(.secondary)
                    AndroidCard {
                        VStack(alignment: .leading, spacing: 12) {
                            Label("允许 Siri 调用", systemImage: "mic").font(.headline)
                            Text("在系统设置中开启 Siri，并在“安大通”的“Siri”或“Apple 智能与 Siri”中，打开“与 Siri 请求搭配使用”（若有）。")
                                .font(.subheadline).foregroundStyle(.secondary)
                            Button("前往系统设置") {
                                if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                            }
                            .buttonStyle(PressFeedbackStyle())
                            .accessibilityIdentifier("shortcuts.siri-settings")
                        }
                        .frame(maxWidth: .infinity, alignment: .leading).padding(20)
                    }
                    ShortcutsLink()
                        .shortcutsLinkStyle(.automaticOutline)
                        .buttonStyle(PressFeedbackStyle(cornerRadius: 16))
                        .accessibilityIdentifier("shortcuts.open")
                    guideCard(
                        "打开付款码", icon: "qrcode",
                        phrase: "“打开安大通付款”\n“打开安大通付款码”",
                        detail: "全屏显示并临时调亮屏幕。需要登录真实账号。"
                    )
                    guideCard(
                        "打开扫一扫", icon: "qrcode.viewfinder",
                        phrase: "“打开安大通扫一扫”\n“用安大通扫码”",
                        detail: "添加安大通的“打开扫一扫”动作，可放到主屏幕、操作按钮或自动化中。首次使用需允许相机。"
                    )
                    guideCard(
                        "只说“打开校园码”", icon: "waveform",
                        phrase: "“打开校园码”",
                        detail: "在“快捷指令”中新建指令，添加安大通的“打开付款码”动作，命名为“打开校园码”。先在快捷指令中点运行一次，再对 Siri 说“运行快捷指令打开校园码”。若被当作搜索，改名为“安大通校园码”后再试。"
                    )
                    guideCard(
                        "查询指定日期课表", icon: "calendar",
                        phrase: "“用安大通查询课表”",
                        detail: "添加动作后，将日期设为“当前日期”或“每次询问”，也可连接“朗读文本”。"
                    )
                    Text("课表依据本机最近同步或导入的数据，离线也可查询；临时调课请先在 App 中刷新。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 24)
            }
            .scrollIndicators(.hidden)
        }
        .accessibilityIdentifier("shortcuts.guide")
    }

    private func guideCard(_ title: String, icon: String, phrase: String, detail: String) -> some View {
        AndroidCard {
            VStack(alignment: .leading, spacing: 12) {
                Label(title, systemImage: icon).font(.headline)
                Text(phrase).font(.headline).foregroundStyle(.tint)
                Text(detail).font(.subheadline).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(20)
        }
    }
}

@MainActor
final class PreferencesModel: ObservableObject {
    @Published var errorMessage: String?
    @Published private(set) var isUpdatingReminders = false
    @Published private(set) var isUpdatingLiveActivity = false
    private let repository: ScheduleRepository
    private let weekRepository: ScheduleWeekRepository
    private let reminder: CourseReminderCoordinator
    private let liveActivity: CourseLiveActivityCoordinator
    private let demo: Bool

    init(
        api: any CampusCoreAPI, userID: String = "guest", demo: Bool = AppRuntime.isDemoSession,
        store: any DataStore = AppPersistence.migratingDefaults(),
        reminder: CourseReminderCoordinator = CourseReminderCoordinator(),
        liveActivity: CourseLiveActivityCoordinator = .shared
    ) {
        self.demo = demo
        self.reminder = reminder
        self.liveActivity = liveActivity
        let cache = UserScopedStore(store: store, userID: userID)
        repository = ScheduleRepository(remote: RustScheduleRemoteDataSource(api: api), cache: cache)
        weekRepository = ScheduleWeekRepository(api: api, cache: cache, semester: Semester.current())
    }

    private func schedule() async throws -> (courses: [Course], week: Int) {
        async let courses = repository.load(semester: Semester.current(), policy: .cacheFirst)
        let cachedWeek = await weekRepository.cached()
        let week = cachedWeek.isFallback ? try await weekRepository.refresh() : cachedWeek
        return (try await courses.courses, week.week)
    }

    func setReminders(_ enabled: Bool) async -> Bool {
        isUpdatingReminders = true
        defer { isUpdatingReminders = false }
        if demo {
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("--demo-slow-notification-update") {
                try? await Task.sleep(for: .seconds(3))
            }
            #endif
            return enabled
        }
        do {
            // Turning a reminder off must never depend on school network availability.
            if !enabled { return try await reminder.setEnabled(false, courses: [], currentWeek: 1) }
            guard try await reminder.requestPermissionIfNeeded() else {
                errorMessage = "未授予通知权限，无法开启课前提醒"
                return false
            }
            let schedule = try await schedule()
            let result = try await reminder.setEnabled(true, courses: schedule.courses, currentWeek: schedule.week)
            if !result { errorMessage = "未授予通知权限，无法开启课前提醒" }
            return result
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    func setLiveActivity(_ enabled: Bool) async -> Bool {
        isUpdatingLiveActivity = true
        defer { isUpdatingLiveActivity = false }
        if demo {
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("--demo-slow-notification-update") {
                try? await Task.sleep(for: .seconds(3))
            }
            #endif
            return enabled
        }
        do {
            if !enabled { return try await liveActivity.setEnabled(false, courses: [], currentWeek: 1) }
            guard await liveActivity.activitiesEnabled() else {
                errorMessage = "系统未允许实时活动，请在系统设置中开启"
                return false
            }
            let schedule = try await schedule()
            let result = try await liveActivity.setEnabled(true, courses: schedule.courses, currentWeek: schedule.week)
            if !result { errorMessage = "系统未允许实时活动，请在系统设置中开启" }
            return result
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }
}

private struct AndroidPreferencesView: View {
    @Environment(\.openURL) private var openURL
    @EnvironmentObject private var toastCenter: AppToastCenter
    @ObservedObject private var onboardingModel: OnboardingViewModel
    @ObservedObject private var appModel: AppModel
    @StateObject private var model: PreferencesModel
    @AppStorage(CampusHaptics.key, store: AppRuntime.sessionDefaults) private var haptics = true
    @AppStorage("notifications.course-reminders") private var reminders = false
    @AppStorage("notifications.live-activity") private var liveActivity = false
    @AppStorage("theme.color") private var themeColor = AndroidThemeColor.defaultValue
    @AppStorage("appearance.mode", store: AppRuntime.sessionDefaults) private var appearance = AppAppearance.system
    @AppStorage("appearance.componentOptimization", store: AppRuntime.sessionDefaults) private var componentOptimization = true
    @AppStorage private var prefersCMB: Bool
    @State private var showsCustomColor = false
    @State private var showsPrivacyConsent = false
    @State private var customColor = ""

    init(onboardingModel: OnboardingViewModel, appModel: AppModel) {
        _onboardingModel = ObservedObject(wrappedValue: onboardingModel)
        _appModel = ObservedObject(wrappedValue: appModel)
        let userID = if case let .authenticated(user) = appModel.sessionState {
            user.studentID
        } else {
            "guest"
        }
        _model = StateObject(wrappedValue: PreferencesModel(api: appModel.campusAPI, userID: userID, store: appModel.scheduleStore))
        _prefersCMB = AppStorage(
            wrappedValue: false,
            AccountPreferenceKey.make("payment.cmb-card-recharge-preferred", userID: userID)
        )
    }

    var body: some View {
        ComponentForm {
            Section("隐私与登录") {
                preferenceToggle(
                    title: "保存登录信息并自动续期",
                    detail: "在本机安全保存，用于自动登录",
                    isOn: Binding(get: { onboardingModel.consent.privacyDecision == .accepted }, set: { _ in changePrivacyConsent() }),
                    identifier: "preferences.privacy-consent"
                )
                Button("查看隐私政策", systemImage: "hand.raised") { showsPrivacyConsent = true }
                    .buttonStyle(PressFeedbackStyle())
                    .accessibilityIdentifier("preferences.privacy-policy")
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("preferences.privacy-section")

            Section {
                NavigationLink {
                    ShortcutsGuideView().androidDetailScreen()
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Siri 与快捷指令")
                        Text("语音打开校园码，查询课表").font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                .buttonStyle(PressFeedbackStyle())
                .accessibilityIdentifier("preferences.shortcuts")
            }

            if !appModel.isExperienceMode {
                Section("充值") {
                    preferenceToggle(title: "默认使用招商银行", detail: "校园卡充值时预选招商银行",
                                     isOn: $prefersCMB, identifier: "preferences.cmb-card-recharge")
                }
                Section("通知") {
                    if (CampusPush.shared.configured || AppRuntime.isDemoSession) && !appModel.isGraduatePreview {
                        NavigationLink("推送通知") { PushPreferencesView() }
                            .accessibilityIdentifier("preferences.push")
                    }
                    preferenceToggle(
                        title: "课前提醒", detail: "上课前 10 分钟提醒下一节课",
                        isOn: Binding(get: { reminders }, set: { enabled in
                            reminders = enabled
                            Task { reminders = await model.setReminders(enabled) }
                        }), identifier: "preferences.course-reminders"
                    )
                    .disabled(model.isUpdatingReminders)
                    if model.isUpdatingReminders { CenteredLoadingRow("正在更新提醒...").font(.footnote) }
                }
                Section {
                    preferenceToggle(
                        title: "课程倒计时岛卡", detail: "课前 10 分钟内显示，上课时结束",
                        isOn: Binding(get: { liveActivity }, set: { enabled in
                            liveActivity = enabled
                            Task { liveActivity = await model.setLiveActivity(enabled) }
                        }), identifier: "preferences.island-reminder"
                    )
                    .disabled(model.isUpdatingLiveActivity)
                    if model.isUpdatingLiveActivity { CenteredLoadingRow("正在更新实时活动...").font(.footnote) }
                    Button("管理系统实时活动权限") {
                        if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                    }
                    .buttonStyle(PressFeedbackStyle())
                } header: { Text("通知增强") }
            }

            Section("交互") {
                preferenceToggle(title: "触感反馈", detail: "操作时使用轻微触感反馈",
                                 isOn: $haptics, identifier: "preferences.haptics")
            }

            Section("外观") {
                Picker("显示模式", selection: $appearance) {
                    ForEach(AppAppearance.allCases, id: \.self) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .pickerStyle(.menu)
                .accessibilityLabel("显示模式")
                .accessibilityValue(appearance.title)
                .accessibilityIdentifier("preferences.appearance")
                if #available(iOS 26, *) {
                    preferenceToggle(title: "组件优化", detail: "使用更激进的液态玻璃效果",
                                     isOn: $componentOptimization, identifier: "preferences.component-optimization")
                }
                NavigationLink { BackgroundSettingsView() } label: {
                    Label("背景", systemImage: "photo")
                }
                .buttonStyle(PressFeedbackStyle())
                .accessibilityIdentifier("preferences.background")
            }

            Section("主题颜色") {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: 16) {
                        themeSwatch(value: customColorValue, name: "自定义", custom: true)
                        ForEach(Array(AndroidThemeColor.options.enumerated()), id: \.offset) { _, option in
                            themeSwatch(value: option.value, name: option.name)
                        }
                    }
                    .padding(.vertical, 8)
                }
            }
        }
        .appBackground()
        .navigationTitle("偏好设置")
        .navigationBarTitleDisplayMode(.inline)
        .alert("无法更新提醒", isPresented: Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })) {
            Button("确定", role: .cancel) {}
        } message: { Text(model.errorMessage ?? "") }
        .alert("自定义主题颜色", isPresented: $showsCustomColor) {
            TextField("#FF007FAC", text: $customColor)
            Button("取消", role: .cancel) {}
            Button("确定") {
                let value = customColor.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
                if value.range(of: "^#[0-9A-F]{8}$", options: .regularExpression) != nil {
                    themeColor = value
                }
            }
        } message: {
            Text("请输入 ARGB Hex 颜色代码（例如 #FF007FAC）")
        }
        .sheet(isPresented: $showsPrivacyConsent) {
            PrivacyConsentSheet(
                accept: onboardingModel.consent.privacyDecision == .accepted ? nil : {
                    Task {
                        await onboardingModel.setPrivacyDecisionAndConfirm(.accepted)
                        await appModel.prepareForRealLogin()
                        showsPrivacyConsent = false
                        toastCenter.show("已同意，请登录校园账号")
                    }
                }
            )
        }
        .accessibilityIdentifier("preferences.screen")
    }

    private func changePrivacyConsent() {
        if onboardingModel.consent.privacyDecision == .accepted {
            Task {
                await onboardingModel.setPrivacyDecisionAndConfirm(.declined)
                await appModel.enterExperienceMode()
                toastCenter.show("已切换为体验账户，仅保留课表和设置")
            }
        } else {
            showsPrivacyConsent = true
        }
    }

    private func preferenceToggle(
        title: String, detail: String, isOn: Binding<Bool>, identifier: String
    ) -> some View {
        Toggle(isOn: isOn) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                Text(detail).font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .accessibilityIdentifier(identifier)
        .campusFeedback(.selection, trigger: isOn.wrappedValue)
    }

    private var customColorValue: String {
        AndroidThemeColor.options.contains(where: { $0.value == AndroidThemeColor.canonicalValue(themeColor) }) || ["green", "purple", "orange"].contains(themeColor)
            ? "#FF007FAC"
            : themeColor
    }

    private func themeSwatch(value: String, name: String, custom: Bool = false) -> some View {
        let selected = custom
            ? !AndroidThemeColor.options.contains(where: { $0.value == AndroidThemeColor.canonicalValue(themeColor) }) && !["green", "purple", "orange"].contains(themeColor)
            : AndroidThemeColor.canonicalValue(themeColor) == value
        return Button {
            if custom {
                customColor = selected ? themeColor : ""
                showsCustomColor = true
            } else {
                themeColor = value
            }
        } label: {
            VStack(spacing: 8) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12)
                        .fill(custom && !selected ? Color.secondary.opacity(0.12) : AndroidThemeColor.color(for: value))
                        .frame(width: 48, height: 48)
                    if custom && !selected {
                        Image(systemName: "plus").foregroundStyle(.secondary)
                    } else if selected {
                        Image(systemName: "checkmark").foregroundStyle(.white)
                    }
                }
                Text(name)
                    .font(.caption)
                    .foregroundStyle(selected ? AndroidThemeColor.color(for: themeColor) : .primary)
                    .fixedSize()
            }
        }
        .buttonStyle(PressFeedbackStyle())
        .accessibilityLabel(name)
        .accessibilityValue(selected ? "已选中" : "")
        .accessibilityIdentifier("preferences.theme.\(custom ? "custom" : value)")
    }
}

private struct PrivacyConsentSheet: View {
    @Environment(\.dismiss) private var dismiss
    let accept: (() -> Void)?

    var body: some View {
        NavigationStack {
            ScrollView {
                Text(AgreementDocument.privacy.body)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(20)
            }
            .navigationTitle(AgreementDocument.privacy.title)
            .navigationBarTitleDisplayMode(.inline)
            .safeAreaInset(edge: .bottom) {
                HStack(spacing: 12) {
                    Button(accept == nil ? "关闭" : "取消") { dismiss() }
                        .componentButton()
                    if let accept {
                        Button("同意并去登录", action: accept)
                            .componentButton(prominent: true)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding()
                .background(.regularMaterial)
            }
        }
        .presentationDetents([.large])
        .accessibilityIdentifier("settings.privacy-consent-sheet")
    }
}

struct IOSLicenseEntry: Identifiable, Equatable, Sendable {
    let name: String
    let author: String
    let url: URL
    let license: String
    let bundledDocuments: [String]

    var id: String { name }
}

enum IOSLicenseCatalog {
    static let entries = [
        IOSLicenseEntry(
            name: "GuiXu (Rust rewrite)",
            author: "Delsart 与 GuiXu Rust contributors",
            url: URL(string: "https://github.com/Yukon163/GuiXu/tree/rust-rewrite")!,
            license: "Apache License 2.0",
            bundledDocuments: ["NOTICE", "LICENSE"]
        ),
        IOSLicenseEntry(
            name: "AHUTong Rust SDK",
            author: "OpenAHU contributors",
            url: URL(string: "https://github.com/OpenAHU/AHUTong-sdk")!,
            license: "GPL-3.0",
            bundledDocuments: []
        ),
        IOSLicenseEntry(
            name: "Rust dependency inventory",
            author: "各 crate 作者",
            url: URL(string: "https://github.com/OpenAHU/AHUTong-sdk/blob/master/Cargo.lock")!,
            license: "精确版本由随构建固定的 Cargo.lock 记录；各项遵循其上游许可证",
            bundledDocuments: []
        ),
        IOSLicenseEntry(
            name: "Material Icons",
            author: "The Android Open Source Project",
            url: URL(string: "https://github.com/google/material-design-icons")!,
            license: "Apache License 2.0",
            bundledDocuments: ["MaterialIcons-NOTICE.txt", "MaterialIcons-LICENSE.txt"]
        ),
        IOSLicenseEntry(
            name: "Sentry SDK 9.31.0",
            author: "Sentry",
            url: URL(string: "https://github.com/getsentry/sentry-cocoa")!,
            license: "MIT License",
            bundledDocuments: ["Sentry-LICENSE.txt"]
        ),
        IOSLicenseEntry(
            name: "ZIPFoundation 0.9.21",
            author: "Thomas Zoechling",
            url: URL(string: "https://github.com/weichsel/ZIPFoundation")!,
            license: "MIT License",
            bundledDocuments: ["ZIPFoundation-LICENSE.txt"]
        ),
        IOSLicenseEntry(
            name: "holiday-cn",
            author: "NateScarlet",
            url: URL(string: "https://github.com/NateScarlet/holiday-cn")!,
            license: "MIT License",
            bundledDocuments: ["HolidayCN-LICENSE.txt"]
        )
    ]
}

private struct ThirdPartyLicensesView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.openURL) private var openURL
    @State private var selectedEntry: IOSLicenseEntry?

    var body: some View {
        AndroidScreen {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    AndroidHeader(title: "开源许可证", large: true)
                    ForEach(IOSLicenseCatalog.entries) { entry in
                        Button {
                            if entry.bundledDocuments.isEmpty {
                                openURL(entry.url)
                            } else {
                                selectedEntry = entry
                            }
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 5) {
                                    Text(entry.name).font(.headline).foregroundStyle(.primary)
                                    Text(entry.author).foregroundStyle(.primary)
                                    Text(entry.license).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Image(systemName: entry.bundledDocuments.isEmpty ? "arrow.up.right.square" : "doc.text.magnifyingglass")
                                    .foregroundStyle(AndroidParityPalette.systemTheme)
                            }
                            .padding(16)
                            .componentSurface(16, fill: AndroidParityPalette.surface(colorScheme))
                        }
                        .buttonStyle(PressFeedbackStyle(cornerRadius: 16))
                        .padding(.horizontal, 16)
                    }
                }
            }
        }
        .sheet(item: $selectedEntry) { entry in
            NavigationStack {
                ScrollView {
                    Text(bundledText(for: entry))
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(20)
                }
                .navigationTitle(entry.name)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("关闭") { selectedEntry = nil }
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("查看源码") { openURL(entry.url) }
                    }
                }
            }
        }
    }

    private func bundledText(for entry: IOSLicenseEntry) -> String {
        entry.bundledDocuments.map { resource in
            guard let url = Bundle.main.url(forResource: resource, withExtension: nil),
                  let value = try? String(contentsOf: url, encoding: .utf8) else {
                return "无法读取 \(resource)"
            }
            return value
        }
        .joined(separator: "\n\n")
    }
}
