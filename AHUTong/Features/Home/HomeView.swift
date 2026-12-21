import Combine
import SwiftUI
import WidgetKit

struct HomeWidgetLayout: Codable, Equatable, Sendable {
    static let slotCount = 8
    private(set) var slots: [String?]

    init(slots: [String?] = ["bathroom", "electricity", nil, nil, nil, nil, nil, nil]) {
        let known = Set(ToolItem.allCases.map(\.homeID))
        var seen: Set<String> = []
        self.slots = (0..<Self.slotCount).map { index in
            guard let value = slots[safe: index] ?? nil,
                  known.contains(value), seen.insert(value).inserted else { return nil }
            return value
        }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(slots: try container.decode([String?].self, forKey: .slots))
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(slots, forKey: .slots)
    }

    private enum CodingKeys: String, CodingKey {
        case slots
    }

    func available(postgraduate: Bool) -> Self {
        guard postgraduate else { return self }
        let hidden = Set(ToolItem.allCases.filter { !$0.isAvailable(postgraduate: true) }.map(\.homeID))
        return Self(slots: slots.map { $0.flatMap { hidden.contains($0) ? nil : $0 } })
    }

    mutating func add(_ id: String) {
        guard ToolItem.allCases.contains(where: { $0.homeID == id }), !slots.contains(id),
              let index = slots.firstIndex(where: { $0 == nil }) else { return }
        slots[index] = id
    }

    mutating func remove(at index: Int) {
        guard slots.indices.contains(index) else { return }
        slots[index] = nil
    }

    mutating func move(from source: Int, to destination: Int) {
        guard slots.indices.contains(source), slots.indices.contains(destination) else { return }
        slots.swapAt(source, destination)
    }

    mutating func place(_ id: String, at destination: Int) {
        guard slots.indices.contains(destination),
              ToolItem.allCases.contains(where: { $0.homeID == id }) else { return }
        if let source = slots.firstIndex(where: { $0 == id }) {
            move(from: source, to: destination)
        } else if slots[destination] == nil {
            slots[destination] = id
        }
    }
}

@MainActor
final class HomeViewModel: ObservableObject {
    static let automaticRefreshInterval = ScheduleSync.interval
    static let foregroundCheckInterval: TimeInterval = 60
    @Published private(set) var courses: [Course] = []
    @Published private(set) var currentWeek = 1
    @Published private(set) var errorMessage: String?
    @Published private(set) var referenceDate = Date()
    @Published private var currentWeekIsKnown = false
    @Published private var hasCourseList = false
    @Published private var isLoading = false
    private var loadID = UUID()
    private var nextRefresh: Date?
    private var loadedSemester: Semester?
    private var isDemo = false

    private let repository: ScheduleRepository
    private let shortcutStore: ScheduleShortcutStore
    private let api: any CampusCoreAPI
    private var observations = Set<AnyCancellable>()
    private let cache: UserScopedStore
    private let now: @Sendable () -> Date
    private let widgetStore: ScheduleWidgetSnapshotStore

    init(
        api: any CampusCoreAPI, userID: String,
        store: any DataStore = AppPersistence.migratingDefaults(),
        widgetStore: ScheduleWidgetSnapshotStore = AppRuntime.widgetSnapshotStore,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        shortcutStore = ScheduleShortcutStore(userID: userID, dataStore: store)
        self.now = now
        self.widgetStore = widgetStore
        let cache = UserScopedStore(store: store, userID: userID)
        repository = ScheduleRepository(
            remote: RustScheduleRemoteDataSource(api: api),
            cache: cache
        )
        self.api = api
        self.cache = cache
        ScheduleSync.courses.updates.sink { [weak self] update in
            guard let self, !isDemo, let semester = loadedSemester,
                  semester == Semester.current(date: now()), update.key == ScheduleKey(cache, semester) else { return }
            courses = update.value
            hasCourseList = true
            errorMessage = nil
            nextRefresh = update.date.addingTimeInterval(needsScheduleData ? 15 : Self.automaticRefreshInterval)
        }.store(in: &observations)
        ScheduleSync.weeks.updates.sink { [weak self] update in
            guard let self, !isDemo, let semester = loadedSemester,
                  semester == Semester.current(date: now()), update.key == ScheduleKey(cache, semester) else { return }
            let week = update.value.resolved(at: now())
            currentWeekIsKnown = !week.isFallback
            currentWeek = week.week
            referenceDate = week.referenceDate
            if hasCourseList && currentWeekIsKnown {
                nextRefresh = update.date.addingTimeInterval(Self.automaticRefreshInterval)
            }
        }.store(in: &observations)
    }

    private var needsScheduleData: Bool {
        !hasCourseList || (!currentWeekIsKnown && currentWeek < 20)
    }

    var nextCheckInterval: TimeInterval {
        min(Self.foregroundCheckInterval, max(1, nextRefresh?.timeIntervalSince(now()) ?? Self.foregroundCheckInterval))
    }

    func recoverIfNeeded() async {
        guard !isDemo, !isLoading, needsScheduleData else { return }
        await load(demo: false)
    }

    func load(demo: Bool, refresh: Bool = false) async {
        guard !isLoading || (refresh && !SessionRefreshCoordinator.isPassive) else { return }
        let id = UUID()
        loadID = id
        isLoading = true
        isDemo = demo
        nextRefresh = now().addingTimeInterval(Self.automaticRefreshInterval)
        defer {
            if id == loadID {
                isLoading = false
                if Task.isCancelled && needsScheduleData { nextRefresh = now() }
            }
        }
        #if DEBUG || AHUTONG_ALPHA || AHUTONG_TESTFLIGHT
        if let sample = api as? GraduateSample {
            isDemo = true
            hasCourseList = true
            currentWeekIsKnown = true
            courses = sample.schedule()
            currentWeek = sample.week
            referenceDate = sample.date
            return
        }
        #endif
        if demo {
            hasCourseList = true
            currentWeekIsKnown = true
            courses = DemoDataState.current == .normal ? ScheduleViewModel.demoCourses : []
            currentWeek = 1
            referenceDate = DemoDataState.referenceDate
            return
        }
        let semester = Semester.current(date: now(), calendar: ScheduleCalendar.campus)
        let weekRepository = ScheduleWeekRepository(api: api, cache: cache, semester: semester, now: now)
        if let loadedSemester, loadedSemester != semester {
            courses = []
            hasCourseList = false
            currentWeekIsKnown = false
        }
        loadedSemester = semester
        let cached = await weekRepository.cached()
        guard loadID == id, !Task.isCancelled else { return }
        if !cached.isFallback || !currentWeekIsKnown {
            currentWeekIsKnown = !cached.isFallback
            currentWeek = cached.week
            referenceDate = cached.referenceDate
        } else {
            advanceDate()
        }
        do {
            let result = try await repository.load(semester: semester, policy: refresh ? .refresh : .cacheFirst, at: now())
            guard loadID == id, !Task.isCancelled else { return }
            courses = result.courses
            hasCourseList = true
            errorMessage = result.source == .staleCache && !SessionRefreshCoordinator.isPassive
                ? "刷新失败，显示上次同步的课表" : nil
            // A valid cached week can populate the widget immediately. A slow
            // school request must not leave it empty when the app backgrounds.
            await publishWidgetIfWeekKnown()
            guard loadID == id, courses == result.courses, !Task.isCancelled else { return }
            if result.needsWeekRefresh(known: currentWeekIsKnown),
               let position = try? await weekRepository.refresh(courseSource: result.source) {
                guard loadID == id, !Task.isCancelled else { return }
                currentWeekIsKnown = true
                currentWeek = position.week
                referenceDate = position.referenceDate
                await publishWidgetIfWeekKnown()
            }
            guard loadID == id, !Task.isCancelled, courses == result.courses else { return }
            try? await shortcutStore.record(
                courses: result.courses, semester: semester,
                currentWeek: currentWeekIsKnown ? currentWeek : nil,
                source: result.source, at: referenceDate
            )
            if currentWeekIsKnown && (result.source == .remote || cached.isFallback) {
                await CourseReminderMaintenancePolicy.update(courses: courses, week: currentWeek)
            }
        } catch is CancellationError {
            // A manual refresh on the other tab may have superseded this read.
            // Keep listening for its result even when cancellation is immediate.
            if id == loadID && needsScheduleData { nextRefresh = now().addingTimeInterval(15) }
            return
        } catch {
            guard loadID == id else { return }
            errorMessage = error.localizedDescription
        }
        guard loadID == id else { return }
        if needsScheduleData {
            let sync = ScheduleSync(cache: cache, semester: semester, week: hasCourseList)
            nextRefresh = await sync.nextAttempt(hasCache: false) ?? now().addingTimeInterval(15)
        } else if let next = await ScheduleSync(cache: cache, semester: semester).nextAttempt() {
            nextRefresh = min(next, now().addingTimeInterval(Self.automaticRefreshInterval))
        } else if currentWeekIsKnown {
            let sync = try? await shortcutStore.load()
            var updated = sync?.semester == semester ? sync?.updatedAt : nil
            if updated == nil { updated = await weekRepository.lastValidationDate() }
            nextRefresh = min(updated ?? now(), now()).addingTimeInterval(Self.automaticRefreshInterval)
        }
    }

    private func publishWidgetIfWeekKnown() async {
        guard currentWeekIsKnown else { return }
        do {
            try await widgetStore.save(.make(
                courses: courses, currentWeek: currentWeek, updatedAt: referenceDate
            ))
        } catch {
            AppDiagnostics.shared.report(.widgetWriteFailed, stage: .widgetPublish, error: error)
        }
        if !AppRuntime.usesIsolatedUITestStorage {
            WidgetCenter.shared.reloadTimelines(ofKind: "AHUTongScheduleWidget")
        }
    }

    func refreshOnEntry(demo: Bool) async {
        advanceDate()
        guard !isLoading else { return }
        if demo {
            if !isDemo { await load(demo: true) }
            return
        }
        let semester = Semester.current(date: now())
        await SessionRefreshCoordinator.$isPassive.withValue(true) {
            if loadedSemester != semester {
                await load(demo: demo)
            }
            guard !Task.isCancelled, let nextRefresh, now() >= nextRefresh else { return }
            await load(demo: demo, refresh: currentWeekIsKnown)
        }
    }

    var todayCourses: [Course] {
        guard currentWeekIsKnown else { return [] }
        let weekday = (ScheduleCalendar.campus.component(.weekday, from: referenceDate) + 5) % 7 + 1
        return courses.filter { $0.weekday == weekday && $0.occurs(inWeek: currentWeek) }
            .sorted { $0.startPeriod < $1.startPeriod }
    }

    var summary: HomeCourseSummary {
        guard hasCourseList && currentWeekIsKnown else {
            if hasCourseList && currentWeek == ScheduleWeekNavigation.validWeeks.upperBound {
                return HomeCourseSummary(title: "今日课程", headline: "已过第 20 教学周",
                                         detail: "仍可在课表页查看本学期课程", focusedCourseID: nil)
            }
            let pending = isLoading || loadedSemester == nil
            return HomeCourseSummary(
                title: "今日课程", headline: pending ? "正在读取课表" : "课表待同步",
                detail: pending ? "" : "联网同步后即可查看今日课程", focusedCourseID: nil
            )
        }
        return HomeCourseSummary.make(courses: todayCourses, now: referenceDate, calendar: ScheduleCalendar.campus)
    }

    func advanceDate() {
        guard !isDemo else { return }
        let date = now()
        if currentWeekIsKnown {
            let position = ScheduleWeekSnapshot(week: currentWeek, referenceDate: referenceDate).resolved(at: date)
            currentWeekIsKnown = !position.isFallback
            currentWeek = position.week
        }
        referenceDate = date
    }
}

struct HomeView: View {
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @StateObject private var weatherModel = WeatherViewModel()
    @StateObject private var model: HomeViewModel
    @State private var layout: HomeWidgetLayout
    @State private var isEditing = false
    @State private var editFeedback = 0
    @State private var isRemoveTargeted = false
    @State private var targetedSlot: Int?
    @State private var draggedID: String?
    @State private var refreshAnimation = 0
    @AppStorage("home.request-edit") private var requestEdit = false
    @AppStorage("weather.show-on-home") private var showWeatherOnHome = false
    @AppStorage("weather.home.mode") private var weatherHomeMode = WeatherHomeMode.detailed.rawValue
    @AppStorage("weather.home.show-location") private var weatherHomeShowsLocation = true
    @AppStorage("weather.home.show-temperature") private var weatherHomeShowsTemperature = true
    @AppStorage("weather.home.show-condition") private var weatherHomeShowsCondition = true
    @AppStorage("weather.home.show-air-quality") private var weatherHomeShowsAirQuality = true
    @State private var showsCardRecharge = false
    @State private var previewRecharge = false
    @State private var annualEntry = false
    @State private var annualConsent = false
    @State private var annualUser: User?
    private let appModel: AppModel
    private let layoutStore: JSONStore<HomeWidgetLayout>
    private let onOpenSchedule: () -> Void
    private let paymentCodeRequestID: UUID?
    @Binding private var showsFullQRCode: Bool
    private let onFullQRCodeDismiss: () -> Void

    init(
        appModel: AppModel,
        paymentCodeRequestID: UUID? = nil,
        showsFullQRCode: Binding<Bool>,
        onFullQRCodeDismiss: @escaping () -> Void,
        onOpenSchedule: @escaping () -> Void = {}
    ) {
        self.appModel = appModel
        self.paymentCodeRequestID = paymentCodeRequestID
        _showsFullQRCode = showsFullQRCode
        self.onFullQRCodeDismiss = onFullQRCodeDismiss
        self.onOpenSchedule = onOpenSchedule
        let userID: String
        if case let .authenticated(user) = appModel.sessionState { userID = user.studentID } else { userID = "guest" }
        _model = StateObject(wrappedValue: HomeViewModel(api: appModel.campusAPI, userID: userID, store: appModel.scheduleStore))
        layoutStore = JSONStore(
            store: UserScopedStore(store: appModel.scheduleStore, userID: userID),
            key: "home.widget-layout.v2"
        )
        _layout = State(initialValue: HomeWidgetLayout())
    }

    var body: some View {
        AndroidScreen {
            ScrollViewReader { proxy in
                VStack(spacing: 0) {
                    ScrollView {
                        AdaptiveHomeContent(editing: isEditing) {
                            overview
                        } cards: {
                            homeWidgetLayout.id("home.payment-code")
                        }
                    }
                    .refreshable {
                        refreshAnimation += 1
                        if appModel.isGraduatePreview {
                            await model.load(demo: true, refresh: true)
                            return
                        }
                        NotificationCenter.default.post(name: .homeRefreshRequested, object: nil)
                        async let schedule: Void = model.load(demo: AppRuntime.isDemoSession, refresh: true)
                        async let weather: Void = weatherModel.refresh()
                        _ = await (schedule, weather)
                    }
                    .scrollIndicators(.hidden)
                    .onLongPressGesture { beginEditing() }
                    .task(id: paymentCodeRequestID) {
                        guard paymentCodeRequestID != nil else { return }
                        await Task.yield()
                        proxy.scrollTo("home.payment-code", anchor: .top)
                    }
                    if isEditing {
                        widgetLibrary.transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                    }
                }
            }
        }
        .toolbar(.hidden, for: .navigationBar)
        .alert("模拟模式不支持充值", isPresented: $previewRecharge) {
            Button("好", role: .cancel) {}
        }
        .alert("2026 年度报告", isPresented: $annualConsent) {
            Button("取消", role: .cancel) {}
            Button("进入") {
                if case let .authenticated(user) = appModel.sessionState { annualUser = user }
            }
        } message: {
            if appModel.isPostgraduate {
                Text("消费、课表和考勤仅在本机统计。课表只统计能确认教学周的学期，缺少的数据会跳过。页面会播放音乐，请留意音量。")
            } else {
                Text("学籍、消费、课表、考试和考勤数据仅在本机统计。页面会播放音乐，请留意音量。")
            }
        }
        .fullScreenCover(item: $annualUser) { user in
            AnnualReportView(appModel: appModel, user: user, onOpenSchedule: onOpenSchedule)
        }
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            #if DEBUG || AHUTONG_ALPHA || AHUTONG_TESTFLIGHT
            if let sample = appModel.campusAPI as? GraduateSample, !sample.online {
                annualEntry = false
                return
            }
            #endif
            if AppRuntime.usesIsolatedUITestStorage {
                annualEntry = demo && ProcessInfo.processInfo.arguments.contains("--demo-annual")
            } else if case .authenticated = appModel.sessionState {
                annualEntry = await AnnualReportResources.shared.entryEnabled()
            } else {
                annualEntry = false
            }
        }
        .navigationDestination(isPresented: $showsCardRecharge) {
            CardRechargeView(appModel: appModel).androidDetailScreen()
        }
        .task {
            if !appModel.isGraduatePreview {
                await loadLayout()
                await weatherModel.start()
            }
        }
        .retryOnReconnect {
            guard !appModel.isGraduatePreview else { return }
            await model.recoverIfNeeded()
            if effectiveShowWeatherOnHome { await weatherModel.recoverIfNeeded() }
        }
        .onChange(of: layout) { _, newValue in
            Task { try? await layoutStore.save(newValue) }
        }
        .campusFeedback(.impact(weight: .light, intensity: 0.6), trigger: editFeedback)
        .campusFeedback(.selection, trigger: isRemoveTargeted) { _, targeted in targeted }
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            if appModel.isGraduatePreview {
                await model.load(demo: true)
                return
            }
            while !Task.isCancelled {
                async let schedule: Void = model.refreshOnEntry(demo: AppRuntime.isDemoSession)
                async let weather: Void = refreshHomeWeatherIfNeeded()
                _ = await (schedule, weather)
                do { try await Task.sleep(for: .seconds(model.nextCheckInterval)) }
                catch { return }
            }
        }
        .onAppear {
            if requestEdit && !appModel.isGraduatePreview {
                beginEditing()
                requestEdit = false
            }
        }
    }

    private func refreshHomeWeatherIfNeeded() async {
        if effectiveShowWeatherOnHome { await weatherModel.refreshIfNeeded() }
    }

    @ViewBuilder private var overview: some View {
        VStack(spacing: 24) {
            atAGlance
            if !model.todayCourses.isEmpty { todayCourseList }
            if effectiveShowWeatherOnHome,
               effectiveWeatherHomeMode == .detailed,
               case let .loaded(snapshot) = weatherModel.state {
                NavigationLink(value: ToolItem.weather) {
                    HomeWeatherCard(weather: snapshot.response, configuration: weatherHomeConfiguration)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("home.weather")
            }
        }
    }

    private var atAGlance: some View {
        TimelineView(.everyMinute) { timeline in
            overviewContent
                .onChange(of: timeline.date, initial: true) { _, _ in model.advanceDate() }
        }
    }

    private var overviewContent: some View {
        HomeDayHeader(referenceDate: model.referenceDate, summary: model.summary,
                      refreshAnimation: refreshAnimation, onOpenSchedule: onOpenSchedule) {
            if annualEntry, case .authenticated = appModel.sessionState {
                Button { annualConsent = true } label: {
                    Label("年度报告", systemImage: "paperplane.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.tint)
                        .lineLimit(1)
                        .padding(.horizontal, 14)
                        .frame(minHeight: 40)
                        .componentCapsule(fill: .thinMaterial)
                        .frame(minHeight: 44)
                        .contentShape(Capsule())
                }
                .buttonStyle(PressFeedbackStyle(cornerRadius: 22))
                .accessibilityIdentifier("home.annual")
            } else if effectiveShowWeatherOnHome,
               effectiveWeatherHomeMode == .compact,
               case let .loaded(snapshot) = weatherModel.state {
                NavigationLink(value: ToolItem.weather) {
                    CompactHomeWeatherCard(weather: snapshot.response)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("home.weather.compact")
            }
        }
    }

    private var todayCourseList: some View {
        HomeDayCourses(todayCourses: model.todayCourses, referenceDate: model.referenceDate,
                       onOpenSchedule: onOpenSchedule)
    }

    @State private var cardRowWidth: CGFloat = 0

    private var homeWidgetLayout: some View {
        VStack(spacing: 16) {
            let stack = typeSize.isAccessibilitySize || (cardRowWidth > 0 && cardRowWidth < 314)
            let row = stack ? AnyLayout(VStackLayout(spacing: 12)) : AnyLayout(HStackLayout(alignment: .top, spacing: 16))
            row {
                CampusCardPanel(
                    api: appModel.campusAPI, userID: userID, demo: demo && !appModel.isGraduatePreview,
                    preview: appModel.isGraduatePreview, paymentCodeRequestID: paymentCodeRequestID,
                    showsFullQRCode: $showsFullQRCode,
                    onFullQRCodeDismiss: onFullQRCodeDismiss
                ) {
                    if appModel.isGraduatePreview { previewRecharge = true }
                    else { showsCardRecharge = true }
                }
                    .frame(maxWidth: .infinity)

                if isEditing || layout.slots[0] != nil || layout.slots[1] != nil {
                    let slots = stack ? AnyLayout(HStackLayout(spacing: 12)) : AnyLayout(VStackLayout(spacing: 8))
                    slots {
                        homeSlot(index: 0, height: 66)
                        homeSlot(index: 1, height: 66)
                    }
                    .frame(width: stack ? nil : 132)
                }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { cardRowWidth = $0 }

            ForEach([2, 4, 6], id: \.self) { index in
                if isEditing || layout.slots[index] != nil || layout.slots[index + 1] != nil {
                    HStack(spacing: 16) {
                        homeSlot(index: index, height: 76)
                        homeSlot(index: index + 1, height: 76)
                    }
                }
            }
        }
        .padding(.horizontal, 16)
    }

    private var editAnimation: Animation? {
        reduceMotion ? nil : .snappy(duration: 0.28)
    }

    private func homeSlot(index: Int, height: CGFloat) -> some View {
        let tool = ToolItem.allCases.first { $0.homeID == layout.slots[index] }
        let targeted = targetedSlot == index
        let shape = RoundedRectangle(cornerRadius: 24, style: .continuous)
        return Group {
            if let tool {
                homeToolCard(tool, height: height)
                    .onDrag { startDragging(tool) }
            } else if isEditing {
                shape.fill(Color(uiColor: .secondarySystemGroupedBackground).opacity(0.6))
                    .overlay { shape.strokeBorder(.secondary, style: StrokeStyle(lineWidth: 1.5, dash: [7, 5])) }
                    .overlay {
                        Label(targeted ? "松开添加" : "拖到这里", systemImage: targeted ? "plus.circle.fill" : "plus")
                            .font(.subheadline.weight(.medium))
                    }
                    .frame(maxWidth: .infinity, minHeight: height, maxHeight: height)
                    .contentShape(Rectangle())
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("空白小工具槽位 \(index + 1)")
                    .accessibilityIdentifier("home.widget-slot.\(index)")
            }
        }
        .overlay {
            if targeted {
                shape.fill(.tint.opacity(0.18))
                    .overlay { shape.strokeBorder(.tint, lineWidth: 2) }
                    .allowsHitTesting(false)
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: targeted)
        .dropDestination(for: String.self) { items, _ in
            targetedSlot = nil
            guard isEditing, let id = items.first else { return false }
            return placeTool(id, at: index)
        } isTargeted: { active in
            if active, let draggedID, layout.slots[index] != draggedID,
               tool == nil || layout.slots.contains(draggedID) {
                targetedSlot = index
            } else if targetedSlot == index {
                targetedSlot = nil
            }
        }
        .overlay(alignment: .topTrailing) {
            if isEditing, let tool {
                Button(role: .destructive) { removeTool(tool.homeID) } label: {
                    Image(systemName: "minus.circle.fill")
                        .font(.title2)
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, .red)
                        .frame(width: 44, height: 44)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("从首页移除\(tool.title)")
                .accessibilityIdentifier("home.widget-remove.\(tool.homeID)")
                .offset(x: 10, y: -11)
            }
        }
    }

    private func homeToolCard(_ tool: ToolItem, height: CGFloat) -> some View {
        // Cancellation animates back to this source. Keep its identity stable
        // when a long press enters editing while the system is lifting it.
        NavigationLink(value: tool) {
            HomeTextWidgetCard(title: tool.title)
        }
        .buttonStyle(PressFeedbackStyle(cornerRadius: 24))
        .disabled(isEditing)
        .accessibilityIdentifier(
            tool == .bathroom || tool == .electricity
                ? "home.payment.\(tool.homeID)" : "home.widget.\(tool.homeID)"
        )
        .frame(maxWidth: .infinity, minHeight: height, maxHeight: height)
    }

    private func beginEditing() {
        guard !isEditing else { return }
        withAnimation(editAnimation) { isEditing = true }
        editFeedback += 1
    }

    private func startDragging(_ tool: ToolItem) -> NSItemProvider {
        draggedID = tool.homeID
        beginEditing()
        return NSItemProvider(object: tool.homeID as NSString)
    }

    private func placeTool(_ id: String, at index: Int) -> Bool {
        let previous = layout
        withAnimation(editAnimation) { layout.place(id, at: index) }
        guard layout != previous else { return false }
        editFeedback += 1
        return true
    }

    @discardableResult
    private func removeTool(_ id: String) -> Bool {
        guard let index = layout.slots.firstIndex(of: id) else { return false }
        withAnimation(editAnimation) { layout.remove(at: index) }
        editFeedback += 1
        return true
    }

    private var userID: String {
        if case let .authenticated(user) = appModel.sessionState { return user.studentID }
        return "guest"
    }

    private var demo: Bool { AppRuntime.isDemoSession }

    private var weatherHomeConfiguration: WeatherHomeConfiguration {
        WeatherHomeConfiguration(
            showOnHome: effectiveShowWeatherOnHome,
            mode: effectiveWeatherHomeMode,
            showLocation: weatherHomeShowsLocation,
            showTemperature: weatherHomeShowsTemperature,
            showCondition: weatherHomeShowsCondition,
            showAirQuality: weatherHomeShowsAirQuality
        )
    }

    private var demoForcesCompactWeather: Bool {
        AppRuntime.isDemoSession
            && ProcessInfo.processInfo.arguments.contains("--demo-weather-compact")
    }

    private var effectiveShowWeatherOnHome: Bool {
        !appModel.isGraduatePreview && (showWeatherOnHome || demoForcesCompactWeather)
    }

    private var effectiveWeatherHomeMode: WeatherHomeMode {
        demoForcesCompactWeather
            ? .compact
            : WeatherHomeMode.resolve(weatherHomeMode)
    }

    private var widgetLibrary: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("添加小工具").font(.title3.bold())
                        .accessibilityIdentifier("home.widget-library")
                    Text(layout.slots.contains(nil) ? "轻点添加，或拖到空位。拖动已添加的工具可换位。" : "已放满，移除小工具后可继续添加。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("完成") {
                    targetedSlot = nil
                    draggedID = nil
                    isRemoveTargeted = false
                    withAnimation(editAnimation) { isEditing = false }
                }
                .fontWeight(.medium)
                .foregroundStyle(.primary)
                .fixedSize()
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
                .accessibilityIdentifier("home.widget-edit.done")
            }
            Label("拖到这里移除", systemImage: "trash")
                .font(.subheadline.weight(.medium))
                .frame(maxWidth: .infinity, minHeight: 44)
                .foregroundStyle(isRemoveTargeted ? .white : .red)
                .background(isRemoveTargeted ? Color.red : Color.red.opacity(0.08),
                            in: RoundedRectangle(cornerRadius: 14))
                .contentShape(RoundedRectangle(cornerRadius: 14))
                .dropDestination(for: String.self) { items, _ in
                    guard let id = items.first else { return false }
                    return removeTool(id)
                } isTargeted: { active in
                    isRemoveTargeted = active && draggedID.map { layout.slots.contains($0) } == true
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("home.widget-remove-target")
                .accessibilityHint("仅从首页移除，小工具页仍可使用")
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    ForEach(ToolItem.allCases.filter {
                        $0.isAvailable(postgraduate: appModel.isPostgraduate) && !layout.slots.contains($0.homeID)
                    }) { tool in
                        Button {
                            withAnimation(editAnimation) { layout.add(tool.homeID) }
                            editFeedback += 1
                        } label: { HomeWidgetCard(tool: tool) }
                            .buttonStyle(PressFeedbackStyle(cornerRadius: 18))
                            .contentShape(.dragPreview, RoundedRectangle(cornerRadius: 18, style: .continuous))
                            .onDrag { startDragging(tool) } preview: {
                                ToolIcon(tool: tool)
                                    .font(.system(size: 26, weight: .medium))
                                    .frame(width: 52, height: 52)
                                    .background(Color(uiColor: .secondarySystemGroupedBackground),
                                                in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                            }
                            .disabled(!layout.slots.contains(nil))
                            .accessibilityLabel("添加\(tool.title)")
                            .accessibilityIdentifier("home.widget-add.\(tool.homeID)")
                    }
                }
            }
            .scrollIndicators(.hidden)
        }
        .padding(16)
        .componentSurface(32, fill: AndroidParityPalette.raisedSurface(colorScheme))
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
    }

    private func loadLayout() async {
        if let stored = try? await layoutStore.load() {
            layout = stored.available(postgraduate: appModel.isPostgraduate)
            return
        }
        let defaults = UserDefaults.standard
        if defaults.integer(forKey: "home.widget-layout-version") == 2,
           let data = defaults.data(forKey: "home.widget-layout"),
           let legacy = try? JSONDecoder().decode(HomeWidgetLayout.self, from: data) {
            layout = legacy.available(postgraduate: appModel.isPostgraduate)
            try? await layoutStore.save(legacy)
            defaults.removeObject(forKey: "home.widget-layout")
            defaults.removeObject(forKey: "home.widget-layout-version")
        }
    }
}

private struct HomeWidgetCard: View {
    let tool: ToolItem

    var body: some View {
        VStack(spacing: 8) {
            ToolIcon(tool: tool).font(.system(size: 28))
            Text(tool.title).font(.footnote.weight(.medium)).multilineTextAlignment(.center)
        }
        .padding(8)
        .frame(width: 96, height: 88)
        .componentSurface(18, fill: Color.primary.opacity(0.055))
    }
}

private extension Array {
    subscript(safe index: Index) -> Element? { indices.contains(index) ? self[index] : nil }
}

private extension Color {
    init(hex: UInt) {
        self.init(red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }
}

struct AdaptiveHomeContent<Overview: View, Cards: View>: View {
    @Environment(\.horizontalSizeClass) private var width
    @Environment(\.dynamicTypeSize) private var type
    @State private var available: CGFloat = 0
    let editing: Bool
    @ViewBuilder let overview: Overview
    @ViewBuilder let cards: Cards

    var body: some View {
        let columns = AdaptiveHomeContentLayout.sideBySide(width: width, type: type, editing: editing, available: available)
        let layout = columns ? AnyLayout(HStackLayout(alignment: .top, spacing: 0))
                             : AnyLayout(VStackLayout(spacing: 24))
        layout {
            if !editing { overview.frame(maxWidth: .infinity) }
            cards.frame(maxWidth: .infinity)
        }
        .frame(maxWidth: columns ? 1150 : 640)
        .frame(maxWidth: .infinity)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { available = $0 }
        .padding(.top, editing ? 12 : columns ? 18 : 0)
        .padding(.bottom, 16)
    }
}

enum AdaptiveHomeContentLayout {
    static func sideBySide(width: UserInterfaceSizeClass?, type: DynamicTypeSize, editing: Bool, available: CGFloat = .infinity) -> Bool {
        width == .regular && available >= 640 && !type.isAccessibilitySize && !editing
    }
}
