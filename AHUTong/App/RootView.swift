import WidgetKit
import SwiftUI

enum AppAppearance: String, CaseIterable {
    case system, light, dark

    var title: String {
        switch self {
        case .system: "跟随系统"
        case .light: "浅色"
        case .dark: "深色"
        }
    }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
}

struct RootView: View {
    @ObservedObject private var push = CampusPush.shared
    @AppStorage("appearance.mode", store: AppRuntime.sessionDefaults) private var appearance = AppAppearance.system
    @Environment(\.openURL) private var openURL
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("theme.color", store: AppRuntime.sessionDefaults) private var themeColor = AndroidThemeColor.defaultValue
    @AppStorage("appearance.componentOptimization", store: AppRuntime.sessionDefaults) private var componentOptimization = true
    @State private var selectedTab: AppTab = .home
    @StateObject private var onboardingModel: OnboardingViewModel
    @StateObject private var appModel: AppModel
    @StateObject private var toastCenter = AppToastCenter()
    @State private var restoredConsentKey = ""
    @StateObject private var shortcutNavigation = ShortcutNavigation.shared
    @State private var homePath = NavigationPath()
    @State private var schedulePath = NavigationPath()
    @State private var settingsPath = NavigationPath()
    @State private var toolsPath = NavigationPath()
    @State private var toolsSearchText = ""
    @State private var toolsSearchPresented = false
    @State private var showsScanner = false
    @State private var showsFullQRCode = false
    @State private var paymentCodeRequestID: UUID?
    #if DEBUG || AHUTONG_ALPHA || AHUTONG_TESTFLIGHT
    @ObservedObject private var debug = DebugSession.shared
    #endif
    #if AHUTONG_TESTFLIGHT || AHUTONG_ALPHA
    @StateObject private var updateMonitor = TestFlightUpdateMonitor()
    @State private var updatePrompt: TestFlightUpdate?
    @State private var resolvingUpdate = false
    #else
    @StateObject private var updateMonitor = AppUpdateMonitor()
    @State private var updatePrompt: ActionsUpdate?
    #endif

    init(
        consentStore: any AgreementConsentStoring = AgreementConsentStore(
            store: UserDefaultsDataStore()
        )
    ) {
        let isolated = AppRuntime.usesIsolatedUITestStorage
        let testStore = UserDefaultsDataStore(suiteName: AppRuntime.uiTestDefaultsSuite)
        _onboardingModel = StateObject(
            wrappedValue: OnboardingViewModel(store: isolated
                ? AgreementConsentStore(store: testStore) : consentStore)
        )
        if isolated {
            let secureStore = InMemorySecureStore()
            _appModel = StateObject(wrappedValue: AppModel(
                sessionStore: CampusSessionStore(secureStore: secureStore),
                credentialStore: CredentialStore(secureStore: secureStore),
                experienceScheduleStore: ExperienceScheduleStore(store: testStore),
                scheduleStore: testStore,
                defaults: AppRuntime.sessionDefaults,
                accountCacheCleaner: {}
            ))
        } else {
            _appModel = StateObject(wrappedValue: AppModel())
        }
    }

    var body: some View {
        Group {
            if !onboardingModel.isLoaded {
                AppSplashView()
            } else if !onboardingModel.consent.isComplete {
                NavigationStack {
                    OnboardingView(model: onboardingModel)
                }
            } else if appModel.sessionState == .loading {
                AppSplashView()
            } else if appModel.sessionState == .signedOut {
                LoginView(appModel: appModel, onboardingModel: onboardingModel)
            } else {
                TabView(selection: tabSelection) {
                    ForEach(availableTabs) { tab in
                        NavigationStack(path: navigationPath(for: tab)) {
                            destination(for: tab)
                                .navigationDestination(for: ToolItem.self) { tool in
                                    ToolDestination(tool: tool, appModel: appModel)
                                }
                                .navigationDestination(for: NoticeChannel.self) { channel in
                                    CampusNoticeView(demo: false, initial: channel)
                                        .navigationTitle("校园通知")
                                        .navigationBarTitleDisplayMode(.inline)
                                        .appBackground()
                                }
                                .toolbar { rootToolbar(for: tab) }
                                .task(id: selectedTab == tab && canPresentUpdate) {
                                    guard selectedTab == tab, canPresentUpdate else { return }
                                    await checkForUpdate()
                                }
                        }
                        .tabItem {
                            Label {
                                Text(tab.title)
                            } icon: {
                                Image(tab.iconAssetName).renderingMode(.template)
                            }
                                .accessibilityIdentifier("tab.\(tab.rawValue)")
                        }
                        .tag(tab)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(AndroidParityRootBackground())
            }
        }
        .environmentObject(toastCenter)
        .fullScreenCover(isPresented: $showsScanner, onDismiss: handleShortcutRequest) { ScanView() }
        .defaultAppStorage(AppRuntime.sessionDefaults)
        .environment(\.componentGlass, componentOptimization)
        .scrollIndicators(.hidden, axes: .vertical)
        .preferredColorScheme(appearance.colorScheme)
        .overlay { AppToastOverlay(center: toastCenter) }
        .task {
            let isolated = AppRuntime.usesIsolatedUITestStorage
            if isolated && ProcessInfo.processInfo.arguments.contains("--reset-onboarding") {
                AppRuntime.sessionDefaults.removeObject(forKey: AppModel.experienceEnabledKey)
            }
            await onboardingModel.load(
                resetForUITesting: isolated && ProcessInfo.processInfo.arguments.contains("--reset-onboarding"),
                acceptForUITesting: isolated && ProcessInfo.processInfo.arguments.contains("--demo-consent")
            )
            await restoreForCurrentConsent()
            restoreCampusPush()
        }
        #if DEBUG || AHUTONG_ALPHA || AHUTONG_TESTFLIGHT
        .overlay { DebugFPSOverlay() }
        .modifier(TestFlightPrompt(update: $debug.prompt))
        #endif
        #if AHUTONG_TESTFLIGHT || AHUTONG_ALPHA
        .modifier(TestFlightPrompt(update: $updatePrompt, acknowledged: updateMonitor.markPresented))
        #else
        .alert("有可用更新", isPresented: Binding(
            get: { updatePrompt != nil }, set: { if !$0 { updatePrompt = nil } }
        )) {
            if let update = updatePrompt {
                Button("查看下载") { openURL(update.destination) }
            }
            Button("暂不更新", role: .cancel) { updatePrompt = nil }
        } message: { Text(updatePrompt?.message ?? "") }
        #endif
        .onChange(of: onboardingModel.consent) { _, consent in
            if !consent.isComplete { restoredConsentKey = "" }
            AppDiagnostics.shared.updateConsent(consent)
            restoreCampusPush()
            Task {
                await restoreForCurrentConsent()
                handleShortcutRequest()
            }
        }
        .onOpenURL { url in
            if let destination = ShortcutDestination(url: url) {
                shortcutNavigation.request(destination)
                return
            }
            guard url.scheme == "ahutong" else { return }
            if url.host == "schedule" {
                selectedTab = .schedule
            }
        }
        .tint(themeTint)
        .onChange(of: WidgetTheme(tint: themeColor, appearance: appearance.rawValue), initial: true) { _, theme in
            guard !AppRuntime.usesIsolatedUITestStorage else { return }
            do {
                if try theme.publish(in: ScheduleWidgetSnapshotStore.sharedContainerURL) {
                    WidgetCenter.shared.reloadTimelines(ofKind: "AHUTongScheduleWidget")
                }
            } catch {
                AppDiagnostics.shared.report(.widgetWriteFailed, stage: .widgetPublish, error: error)
            }
        }
        .retryOnReconnect {
            if push.feedback != nil && !push.updating { restoreCampusPush() }
        }
        .onChange(of: push.route, initial: true) { _, _ in openNoticeIfReady() }
        #if AHUTONG_TESTFLIGHT || AHUTONG_ALPHA
        .onChange(of: push.permitsUpdateChecks) { _, permitted in
            if !permitted { updatePrompt = nil }
        }
        .onChange(of: push.foregroundUpdate) { _, number in
            guard let number else { return }
            push.foregroundUpdate = nil
            if canPresentUpdate { resolveUpdate(number, userTapped: false) }
        }
        #endif
        .onChange(of: selectedTab) { previous, current in
            AppDiagnostics.shared.page(current.rawValue, dark: colorScheme == .dark, wallpaper: AppBackgroundStore.shared.image != nil)
            // Discard a departing utility/settings stack even when selection
            // changes through a deep link instead of the system tab binding.
            if previous == .tools || previous == .settings { resetNavigationRoot(previous) }
        }
        .onChange(of: appModel.sessionState) { _, state in
            restoreCampusPush()
            switch state {
            case .authenticated: break
            default:
                paymentCodeRequestID = nil
                showsFullQRCode = false
                homePath = NavigationPath()
                schedulePath = NavigationPath()
                resetNavigationRoot(.tools)
                resetNavigationRoot(.settings)
            }
            if case .experience = state, !availableTabs.contains(selectedTab) {
                selectedTab = .schedule
            }
            handleShortcutRequest()
            Task {
                await rescheduleCourseRemindersIfNeeded()
            }
        }
        .onChange(of: shortcutNavigation.pendingRequest, initial: true) { _, _ in
            handleShortcutRequest()
        }
        .onReceive(NotificationCenter.default.publisher(for: .campusCredentialsRejected)) { _ in
            guard !AppRuntime.isDemoSession else { return }
            Task { await appModel.handleCredentialsRejected() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .campusReauthenticationRequired)) { _ in
            guard !AppRuntime.isDemoSession else { return }
            Task { await appModel.requireReauthentication() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange)) { _ in
            Task { await rescheduleCourseRemindersIfNeeded() }
        }
        .onChange(of: scenePhase) { _, phase in
            Task {
                if phase == .active {
                    AppDiagnostics.shared.foreground()
                    restoreCampusPush()
                    await SystemCourseLiveActivityManager.shared.sceneChanged(isActive: true)
                    await rescheduleCourseRemindersIfNeeded()
                } else if phase == .background {
                    AppDiagnostics.shared.log(.runtime, "app.background")
                    await SystemCourseLiveActivityManager.shared.sceneChanged(isActive: false)
                }
            }
        }
    }

    // The tab root's task is cancelled when a destination (including payment) covers it.
    private func checkForUpdate() async {
        await updateMonitor.check()
        guard canPresentUpdate, !Task.isCancelled, updatePrompt == nil,
              let update = updateMonitor.available else { return }
        updatePrompt = update
        #if !AHUTONG_TESTFLIGHT && !AHUTONG_ALPHA
        updateMonitor.markPresented(update)
        #endif
    }

    private var canPresentUpdate: Bool {
        #if DEBUG || AHUTONG_ALPHA || AHUTONG_TESTFLIGHT
        if debug.prompt != nil { return false }
        #endif
        #if AHUTONG_TESTFLIGHT || AHUTONG_ALPHA
        guard push.permitsUpdateChecks, onboardingModel.consent.privacyDecision == .accepted,
              !toolsSearchPresented, !resolvingUpdate else { return false }
        #endif
        guard !AppRuntime.usesIsolatedUITestStorage, onboardingModel.consent.isComplete,
              scenePhase == .active, !showsScanner, !showsFullQRCode, shortcutNavigation.pendingRequest == nil,
              paymentCodeRequestID == nil, homePath.isEmpty, schedulePath.isEmpty,
              toolsPath.isEmpty, settingsPath.isEmpty else { return false }
        switch appModel.sessionState {
        case .authenticated, .experience: return true
        case .loading, .signedOut: return false
        }
    }

    private var tabSelection: Binding<AppTab> {
        Binding(get: { selectedTab }, set: { tab in
            withAnimation(reduceMotion ? nil : .smooth(duration: 0.3)) {
                if tab == .tools || tab == .settings { resetNavigationRoot(tab) }
                selectedTab = tab
            }
        })
    }

    @ToolbarContentBuilder
    private func rootToolbar(for tab: AppTab) -> some ToolbarContent {
        if tab == .tools, selectedTab == .tools, toolsPath.isEmpty {
            ToolActionToolbar {
                Button("扫一扫", systemImage: "qrcode.viewfinder") { showsScanner = true }
                    .accessibilityIdentifier("tools.scan")
                Button("编辑首页", systemImage: "square.grid.2x2") {
                    AppRuntime.sessionDefaults.set(true, forKey: "home.request-edit")
                    selectedTab = .home
                }
                .accessibilityIdentifier("tools.edit-home")
            }
        }
    }

    private func resetNavigationRoot(_ tab: AppTab) {
        switch tab {
        case .tools:
            toolsPath = NavigationPath()
            toolsSearchPresented = false
            toolsSearchText = ""
        case .settings: settingsPath = NavigationPath()
        case .home: homePath = NavigationPath()
        default: break
        }
    }

    private func navigationPath(for tab: AppTab) -> Binding<NavigationPath> {
        switch tab {
        case .home: $homePath
        case .schedule: $schedulePath
        case .settings: $settingsPath
        case .tools: $toolsPath
        }
    }

    @ViewBuilder
    private func destination(for tab: AppTab) -> some View {
        switch tab {
        case .home:
            HomeView(
                appModel: appModel,
                paymentCodeRequestID: paymentCodeRequestID,
                showsFullQRCode: $showsFullQRCode,
                onFullQRCodeDismiss: {
                    paymentCodeRequestID = nil
                    handleShortcutRequest()
                }
            ) {
                selectedTab = .schedule
            }
        case .schedule:
            ScheduleView(appModel: appModel)
        case .tools:
            ToolsView(appModel: appModel, searchText: $toolsSearchText, searchPresented: $toolsSearchPresented, onOpenSchedule: {
                selectedTab = .schedule
            })
        case .settings:
            SettingsView(onboardingModel: onboardingModel, appModel: appModel)
        }
    }

    private func handleShortcutRequest() {
        guard onboardingModel.consent.isComplete,
              let request = shortcutNavigation.pendingRequest else { return }
        if request.destination == .scanner {
            guard appModel.sessionState != .loading else { return }
            guard onboardingModel.consent.privacyDecision == .accepted else {
                toastCenter.show("请先在偏好设置中同意隐私政策，再使用扫一扫")
                shortcutNavigation.consume(request)
                return
            }
            paymentCodeRequestID = nil
            if showsFullQRCode {
                showsFullQRCode = false
                return // Present after the existing cover has finished dismissing.
            }
            showsScanner = true
            shortcutNavigation.consume(request)
            return
        }
        if showsScanner {
            showsScanner = false
            return
        }
        switch appModel.sessionState {
        case .loading, .signedOut:
            // Keep a cold-start request until setup and a real login finish.
            return
        case .experience:
            resetNavigationRoot(.settings)
            selectedTab = .settings
            toastCenter.show("付款码需要登录真实校园账号，请先登录")
        case .authenticated:
            paymentCodeRequestID = request.id
            resetNavigationRoot(.home)
            selectedTab = .home
        }
        shortcutNavigation.consume(request)
    }

    private var themeTint: Color {
        AndroidThemeColor.color(for: themeColor)
    }

    private func restoreCampusPush() {
        guard onboardingModel.isLoaded, appModel.sessionState != .loading else { return }
        if case .authenticated = appModel.sessionState, onboardingModel.consent.privacyDecision == .accepted {
            push.restore(allowed: true, postgraduate: appModel.isPostgraduate)
            openNoticeIfReady()
        } else { push.restore(allowed: false) }
    }

    private func openNoticeIfReady() {
        guard let route = push.route, case .authenticated = appModel.sessionState,
              scenePhase == .active, onboardingModel.consent.privacyDecision == .accepted else { return }
        push.route = nil
        guard push.accepts(route) else { return }
        switch route {
        case let .notice(channel, article):
            if let article { openURL(article); return }
            resetNavigationRoot(.tools)
            selectedTab = .tools
            toolsPath.append(channel)
        case let .testFlight(number):
            #if AHUTONG_TESTFLIGHT || AHUTONG_ALPHA
            resolveUpdate(number, userTapped: true)
            #else
            break
            #endif
        }
    }

    #if AHUTONG_TESTFLIGHT || AHUTONG_ALPHA
    private func resolveUpdate(_ number: [Int], userTapped: Bool) {
        guard !resolvingUpdate, push.enabled, push.selection.updates else { return }
        resolvingUpdate = true
        Task {
            defer { resolvingUpdate = false }
            do {
                let update = try await updateMonitor.resolvePush(number, userTapped: userTapped)
                guard push.enabled, push.selection.updates, scenePhase == .active,
                      onboardingModel.consent.privacyDecision == .accepted else { return }
                guard let update else {
                    if userTapped { toastCenter.show("当前没有可安装的新版本") }
                    return
                }
                if userTapped {
                    updatePrompt = nil
                    openURL(update.destination) { opened in
                        if opened { updateMonitor.markPresented(update) }
                        else { toastCenter.show("无法打开 TestFlight") }
                    }
                } else if updatePrompt == nil { updatePrompt = update }
            } catch {
                if userTapped { toastCenter.show("暂时无法核实新版本，请稍后重试") }
            }
        }
    }
    #endif

    private var availableTabs: [AppTab] {
        if case .experience = appModel.sessionState {
            return [.schedule, .settings]
        }
        return AppTab.allCases
    }

    private func restoreForCurrentConsent() async {
        AppDiagnostics.shared.updateConsent(onboardingModel.consent)
        guard onboardingModel.isLoaded, onboardingModel.consent.isComplete else { return }
        let key = "\(onboardingModel.consent.confirmedVersion ?? 0)-\(onboardingModel.consent.privacyDecision.rawValue)-\(AppRuntime.isDemoSession)"
        guard key != restoredConsentKey else { return }
        restoredConsentKey = key
        guard appModel.sessionState == .loading || appModel.sessionState == .signedOut else {
            return
        }
        await appModel.restore(
            privacyDecision: onboardingModel.consent.privacyDecision,
            demoSession: AppRuntime.isDemoSession
        )
    }

    private func rescheduleCourseRemindersIfNeeded() async {
        guard !AppRuntime.isDemoSession else { return }
        let liveActivityEnabled = UserDefaults.standard.bool(forKey: "notifications.live-activity")
        guard case let .authenticated(user) = appModel.sessionState else {
            _ = try? await CourseLiveActivityCoordinator.shared.setEnabled(false, courses: [], currentWeek: 1)
            return
        }
        guard CourseReminderMaintenancePolicy.shouldRefresh(
            isDemoSession: AppRuntime.isDemoSession,
            remindersEnabled: UserDefaults.standard.bool(forKey: "notifications.course-reminders"),
            isAuthenticated: true,
            liveActivityEnabled: liveActivityEnabled
        ) else {
            _ = try? await CourseLiveActivityCoordinator.shared.setEnabled(false, courses: [], currentWeek: 1)
            return
        }
        guard let schedule = await appModel.cachedSchedule(for: user),
              case let .authenticated(currentUser) = appModel.sessionState,
              currentUser.studentID == user.studentID else { return }
        await CourseReminderMaintenancePolicy.update(courses: schedule.courses, week: schedule.week)
    }
}

enum CourseReminderMaintenancePolicy {
    @MainActor
    static func update(courses: [Course], week: Int) async {
        guard !AppRuntime.usesIsolatedUITestStorage, !AppRuntime.isDemoSession else { return }
        if UserDefaults.standard.bool(forKey: "notifications.course-reminders") {
            _ = try? await CourseReminderCoordinator().setEnabled(true, courses: courses, currentWeek: week)
        }
        if UserDefaults.standard.bool(forKey: "notifications.live-activity") {
            _ = try? await CourseLiveActivityCoordinator.shared.setEnabled(true, courses: courses, currentWeek: week)
        }
    }

    static func shouldRefresh(
        isDemoSession: Bool,
        remindersEnabled: Bool,
        isAuthenticated: Bool,
        liveActivityEnabled: Bool = false
    ) -> Bool {
        !isDemoSession && (remindersEnabled || liveActivityEnabled) && isAuthenticated
    }
}

private struct AndroidParityRootBackground: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        AndroidParityPalette.background(colorScheme).ignoresSafeArea()
    }
}

struct AppSplashView: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(spacing: 24) {
            Image("AppMark")
                .resizable()
                .scaledToFit()
                .frame(width: 136, height: 136)
                .clipShape(RoundedRectangle(cornerRadius: 30, style: .continuous))
                .padding(4)
                .accessibilityLabel("安大通应用图标")
                .accessibilityIdentifier("splash.app-icon")

            Text("安大通")
                .font(.largeTitle)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(AndroidParityPalette.background(colorScheme).ignoresSafeArea())
        .accessibilityIdentifier("splash.android-parity")
    }
}
#Preview {
    RootView()
}

#Preview("开屏") {
    AppSplashView()
}
