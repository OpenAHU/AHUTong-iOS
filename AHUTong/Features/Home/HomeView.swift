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

struct HomeCourseSummary: Equatable {
    let title: String
    let headline: String
    let detail: String
    let focusedCourseID: String?

    static func make(courses: [Course], now: Date, calendar: Calendar = .current) -> Self {
        let components = calendar.dateComponents([.hour, .minute], from: now)
        let currentMinutes = (components.hour ?? 0) * 60 + (components.minute ?? 0)
        let current = courses.first { range(for: $0).contains(currentMinutes) }
        let next = courses.first { currentMinutes < range(for: $0).lowerBound }
        let focused = current ?? next

        guard let focused else {
            return Self(title: "今日课程", headline: "已全部上完", detail: "准备您自己的安排吧", focusedCourseID: nil)
        }

        if current != nil {
            let duration = range(for: focused).upperBound - currentMinutes
            return Self(
                title: "正在上课",
                headline: focused.name,
                detail: "距下课还有 \(durationText(duration))",
                focusedCourseID: focused.courseID
            )
        }

        let duration = range(for: focused).lowerBound - currentMinutes
        return Self(
            title: "下节课是",
            headline: focused.name,
            detail: "还有 \(durationText(duration))，在 \(focused.location)",
            focusedCourseID: focused.courseID
        )
    }

    static func range(for course: Course) -> ClosedRange<Int> {
        let start = timetable[course.startPeriod]?.lowerBound ?? 0
        let end = timetable[course.endPeriod]?.upperBound ?? start
        return start...end
    }

    private static let timetable: [Int: ClosedRange<Int>] = [
        1: 480...525, 2: 530...575, 3: 590...635, 4: 640...685,
        5: 690...735, 6: 840...885, 7: 890...935, 8: 950...995,
        9: 1_000...1_045, 10: 1_050...1_095, 11: 1_140...1_185,
        12: 1_190...1_235, 13: 1_240...1_285
    ]

    private static func durationText(_ minutes: Int) -> String {
        if minutes.isMultiple(of: 60) { return "\(minutes / 60)小时整" }
        if minutes > 60 { return "\(minutes / 60)小时\(minutes % 60)分钟" }
        return "\(minutes)分钟"
    }
}

enum HomeCourseTimelineState: Equatable, Sendable {
    case completed
    case ongoing
    case upcoming
}

enum HomeCourseTimeline {
    static func states(
        for courses: [Course],
        now: Date,
        calendar: Calendar = .current
    ) -> [HomeCourseTimelineState] {
        let components = calendar.dateComponents([.hour, .minute], from: now)
        let currentMinutes = (components.hour ?? 0) * 60 + (components.minute ?? 0)
        return courses.map { course in
            let range = HomeCourseSummary.range(for: course)
            if range.contains(currentMinutes) { return .ongoing }
            if currentMinutes > range.upperBound { return .completed }
            return .upcoming
        }
    }
}

@MainActor
final class HomeViewModel: ObservableObject {
    static let automaticRefreshInterval: TimeInterval = 60
    @Published private(set) var courses: [Course] = []
    @Published private(set) var currentWeek = 1
    @Published private(set) var errorMessage: String?
    @Published private(set) var referenceDate = Date()
    private var currentWeekIsKnown = false
    private var isLoading = false
    private var lastRefreshAttempt: Date?
    private var isDemo = false

    private let repository: ScheduleRepository
    private let shortcutStore: ScheduleShortcutStore
    private let weekRepository: ScheduleWeekRepository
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
        weekRepository = ScheduleWeekRepository(
            api: api, cache: cache,
            semester: Semester.current(date: now(), calendar: ScheduleCalendar.campus), now: now
        )
    }

    func load(demo: Bool, refresh: Bool = false) async {
        guard !isLoading else { return }
        isLoading = true
        isDemo = demo
        lastRefreshAttempt = now()
        defer { isLoading = false }
        if demo {
            currentWeekIsKnown = true
            courses = DemoDataState.current == .normal ? ScheduleViewModel.demoCourses : []
            currentWeek = 1
            referenceDate = DemoDataState.referenceDate
            return
        }
        let semester = Semester.current(date: now(), calendar: ScheduleCalendar.campus)
        let cached = await weekRepository.cached()
        currentWeekIsKnown = !cached.isFallback
        currentWeek = cached.week
        referenceDate = cached.referenceDate
        do {
            let result = try await repository.load(semester: semester, policy: refresh ? .refresh : .cacheFirst)
            guard !Task.isCancelled else { return }
            courses = result.courses
            errorMessage = result.source == .staleCache ? "刷新失败，显示上次同步的课表" : nil
            // A valid cached week can populate the widget immediately. A slow
            // school request must not leave it empty when the app backgrounds.
            await publishWidgetIfWeekKnown()
            if let position = try? await weekRepository.refresh() {
                guard !Task.isCancelled else { return }
                currentWeekIsKnown = true
                currentWeek = position.week
                referenceDate = position.referenceDate
            }
            guard !Task.isCancelled else { return }
            await publishWidgetIfWeekKnown()
            try? await shortcutStore.record(
                courses: result.courses, semester: semester,
                currentWeek: currentWeekIsKnown ? currentWeek : nil,
                source: result.source, at: referenceDate
            )
        } catch {
            errorMessage = error.localizedDescription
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
        if let lastRefreshAttempt,
           now().timeIntervalSince(lastRefreshAttempt) < Self.automaticRefreshInterval { return }
        await load(demo: demo, refresh: true)
    }

    var todayCourses: [Course] {
        guard currentWeekIsKnown else { return [] }
        let weekday = (ScheduleCalendar.campus.component(.weekday, from: referenceDate) + 5) % 7 + 1
        return courses.filter { $0.weekday == weekday && $0.occurs(inWeek: currentWeek) }
            .sorted { $0.startPeriod < $1.startPeriod }
    }

    var summary: HomeCourseSummary {
        HomeCourseSummary.make(courses: todayCourses, now: referenceDate, calendar: ScheduleCalendar.campus)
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
    @StateObject private var weatherModel = WeatherViewModel()
    @StateObject private var model: HomeViewModel
    @State private var layout: HomeWidgetLayout
    @State private var isEditing = false
    @State private var editFeedback = 0
    @State private var isRemoveTargeted = false
    @State private var refreshAnimation = 0
    @AppStorage("home.request-edit") private var requestEdit = false
    @AppStorage("weather.show-on-home") private var showWeatherOnHome = false
    @AppStorage("weather.home.mode") private var weatherHomeMode = WeatherHomeMode.detailed.rawValue
    @AppStorage("weather.home.show-location") private var weatherHomeShowsLocation = true
    @AppStorage("weather.home.show-temperature") private var weatherHomeShowsTemperature = true
    @AppStorage("weather.home.show-condition") private var weatherHomeShowsCondition = true
    @AppStorage("weather.home.show-air-quality") private var weatherHomeShowsAirQuality = true
    @AppStorage private var prefersCMBCardRecharge: Bool
    @State private var showsCardRecharge = false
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
        _prefersCMBCardRecharge = AppStorage(
            wrappedValue: false,
            AccountPreferenceKey.make("payment.cmb-card-recharge-preferred", userID: userID)
        )
        _model = StateObject(wrappedValue: HomeViewModel(api: appModel.campusAPI, userID: userID))
        layoutStore = JSONStore(
            store: UserScopedStore(store: AppPersistence.migratingDefaults(), userID: userID),
            key: "home.widget-layout.v2"
        )
        _layout = State(initialValue: HomeWidgetLayout())
    }

    var body: some View {
        AndroidScreen {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 24) {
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
                        homeWidgetLayout.id("home.payment-code")
                    }
                    .padding(.bottom, isEditing ? 420 : 16)
                }
                .refreshable {
                    refreshAnimation += 1
                    async let schedule: Void = model.load(demo: AppRuntime.isDemoSession, refresh: true)
                    async let weather: Void = weatherModel.refresh()
                    _ = await (schedule, weather)
                    NotificationCenter.default.post(name: .homeRefreshRequested, object: nil)
                }
                .scrollIndicators(.hidden)
                .onLongPressGesture { beginEditing() }
                .overlay(alignment: .bottom) {
                    if isEditing { widgetLibrary }
                }
                .task(id: paymentCodeRequestID) {
                    guard paymentCodeRequestID != nil else { return }
                    await Task.yield()
                    proxy.scrollTo("home.payment-code", anchor: .top)
                }
            }
        }
        .toolbar(.hidden, for: .navigationBar)
        .navigationDestination(isPresented: $showsCardRecharge) {
            if prefersCMBCardRecharge {
                CMBRechargeView(appModel: appModel).androidDetailScreen()
            } else {
                CardRechargeView(appModel: appModel).androidDetailScreen()
            }
        }
        .task {
            await loadLayout()
            async let schedule: Void = model.load(demo: AppRuntime.isDemoSession)
            async let weather: Void = weatherModel.start()
            _ = await (schedule, weather)
        }
        .onChange(of: layout) { _, newValue in
            Task { try? await layoutStore.save(newValue) }
        }
        .sensoryFeedback(.impact(weight: .light, intensity: 0.6), trigger: editFeedback)
        .sensoryFeedback(.selection, trigger: isRemoveTargeted) { _, targeted in targeted }
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            while !Task.isCancelled {
                async let schedule: Void = model.refreshOnEntry(demo: AppRuntime.isDemoSession)
                async let weather: Void = refreshHomeWeatherIfNeeded()
                _ = await (schedule, weather)
                do { try await Task.sleep(for: .seconds(HomeViewModel.automaticRefreshInterval)) }
                catch { return }
            }
        }
        .onAppear {
            Task { await model.refreshOnEntry(demo: AppRuntime.isDemoSession) }
            if requestEdit {
                beginEditing()
                requestEdit = false
            }
        }
    }

    private func refreshHomeWeatherIfNeeded() async {
        if effectiveShowWeatherOnHome { await weatherModel.refreshIfNeeded() }
    }

    private var atAGlance: some View {
        TimelineView(.everyMinute) { timeline in
            overviewContent
                .onChange(of: timeline.date, initial: true) { _, _ in model.advanceDate() }
        }
    }

    private var overviewContent: some View {
        VStack(alignment: .leading, spacing: 32) {
            HStack(spacing: 12) {
                Text(Self.dateFormatter.string(from: model.referenceDate))
                    .font(.body)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if effectiveShowWeatherOnHome,
                   effectiveWeatherHomeMode == .compact,
                   case let .loaded(snapshot) = weatherModel.state {
                    NavigationLink(value: ToolItem.weather) {
                        CompactHomeWeatherCard(weather: snapshot.response)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("home.weather.compact")
                }
            }
            .padding(.leading, 32)
            .padding(.trailing, 16)
            .padding(.top, 8)
            VStack(alignment: .leading, spacing: 8) {
                Text(model.summary.title).font(.body.bold()).accessibilityIdentifier("screen.home")
                Text(model.summary.headline)
                    .font(.system(size: 40, weight: .bold)).lineLimit(2)
                    .padding(.leading, model.summary.focusedCourseID == nil ? 0 : 8)
                    .overlay(alignment: .leading) {
                        if model.summary.focusedCourseID != nil {
                            Rectangle().fill(Color(red: 100 / 255, green: 122 / 255, blue: 190 / 255)).frame(width: 4)
                        }
                    }
                Text(model.summary.detail).font(.body).lineLimit(1)
                    .nativeNumericTransition(value: model.summary.detail, countsDown: true)
                    .accessibilityIdentifier("home.course-countdown")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .phaseAnimator([false, true], trigger: refreshAnimation) { content, contracted in
                content.scaleEffect(reduceMotion || !contracted ? 1 : 0.95, anchor: .leading)
            } animation: { contracted in
                reduceMotion ? nil : .spring(response: contracted ? 0.22 : 0.4, dampingFraction: 0.75)
            }
            .padding(.horizontal, 32)
            .contentShape(Rectangle())
            .onTapGesture(perform: onOpenSchedule)
            .accessibilityHint("打开完整课表")
        }
    }

    @ViewBuilder
    private var todayCourseList: some View {
        Button(action: onOpenSchedule) {
            AndroidCard(radius: 32, background: AndroidParityPalette.surface(colorScheme)) {
                let states = HomeCourseTimeline.states(
                    for: model.todayCourses,
                    now: model.referenceDate
                )
                VStack(alignment: .leading, spacing: 0) {
                    if model.todayCourses.isEmpty {
                        Text("今天暂无课程").font(.headline)
                        Text(model.errorMessage ?? "点击课表查看完整安排")
                            .font(.body).foregroundStyle(.secondary)
                    } else {
                        ForEach(model.todayCourses.indices, id: \.self) { index in
                            let course = model.todayCourses[index]
                            let state = states[index]
                            HStack(spacing: 16) {
                                HomeCourseTimelineIndicator(
                                    state: state,
                                    isFirst: index == model.todayCourses.startIndex,
                                    isLast: index == model.todayCourses.index(before: model.todayCourses.endIndex)
                                )
                                Text("\(course.startPeriod) - \(course.endPeriod)")
                                    .frame(width: 52, alignment: .leading)
                                Text(course.name)
                                    .fontWeight(state == .ongoing ? .bold : .medium)
                                    .lineLimit(1)
                                Spacer()
                                Text(shortLocation(course.location))
                                    .foregroundStyle(state == .ongoing ? .primary : .secondary)
                                    .lineLimit(1)
                            }
                            .frame(minHeight: 40)
                            .padding(.horizontal, 8)
                            .background(
                                state == .ongoing
                                    ? AndroidParityPalette.primaryContainer(colorScheme)
                                    : .clear,
                                in: Capsule()
                            )
                        }
                    }
                }
                .padding(16)
            }
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 16)
        .accessibilityIdentifier("home.today-courses")
    }

    private var homeWidgetLayout: some View {
        VStack(spacing: 16) {
            HStack(alignment: .top, spacing: 16) {
                CampusCardPanel(
                    api: appModel.campusAPI, userID: userID, demo: demo,
                    paymentCodeRequestID: paymentCodeRequestID,
                    showsFullQRCode: $showsFullQRCode,
                    onFullQRCodeDismiss: onFullQRCodeDismiss
                ) {
                    showsCardRecharge = true
                }
                    .frame(maxWidth: .infinity)

                if isEditing || layout.slots[0] != nil || layout.slots[1] != nil {
                    VStack(spacing: 8) {
                        homeSlot(index: 0, height: 66)
                        homeSlot(index: 1, height: 66)
                    }
                    .frame(width: 132)
                }
            }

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

    @ViewBuilder
    private func homeSlot(index: Int, height: CGFloat) -> some View {
        if let id = layout.slots[index], let tool = ToolItem.allCases.first(where: { $0.homeID == id }) {
            homeToolCard(tool, height: height)
                .onDrag { startDragging(tool) }
                .dropDestination(for: String.self) { items, _ in
                    guard let id = items.first else { return false }
                    return placeTool(id, at: index)
                }
                .overlay(alignment: .topTrailing) {
                    if isEditing {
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
                        .offset(x: 12, y: -14)
                    }
                }
        } else if isEditing {
            RoundedRectangle(cornerRadius: 24)
                .strokeBorder(style: StrokeStyle(lineWidth: 1.5, dash: [8, 6]))
                .foregroundStyle(.secondary)
                .overlay { Text("拖到这里").font(.caption) }
                .frame(maxWidth: .infinity, minHeight: height, maxHeight: height)
                .dropDestination(for: String.self) { items, _ in
                    guard let id = items.first else { return false }
                    return placeTool(id, at: index)
                }
                .accessibilityLabel("空白小工具槽位 \(index + 1)")
                .accessibilityIdentifier("home.widget-slot.\(index)")
        }
    }

    private func homeToolCard(_ tool: ToolItem, height: CGFloat) -> some View {
        // Cancellation animates back to this source. Keep its identity stable
        // when a long press enters editing while the system is lifting it.
        NavigationLink(value: tool) {
            HomeTextWidgetCard(title: tool.title, isEditing: isEditing)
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
        isEditing = true
        editFeedback += 1
    }

    private func startDragging(_ tool: ToolItem) -> NSItemProvider {
        isEditing = true
        editFeedback += 1
        return NSItemProvider(object: tool.homeID as NSString)
    }

    private func placeTool(_ id: String, at index: Int) -> Bool {
        let previous = layout
        layout.place(id, at: index)
        guard layout != previous else { return false }
        editFeedback += 1
        return true
    }

    @discardableResult
    private func removeTool(_ id: String) -> Bool {
        guard let index = layout.slots.firstIndex(of: id) else { return false }
        layout.remove(at: index)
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
        showWeatherOnHome || demoForcesCompactWeather
    }

    private var effectiveWeatherHomeMode: WeatherHomeMode {
        demoForcesCompactWeather
            ? .compact
            : WeatherHomeMode.resolve(weatherHomeMode)
    }

    private var widgetLibrary: some View {
        VStack(alignment: .leading, spacing: 12) {
            Capsule().fill(.secondary).frame(width: 42, height: 4).frame(maxWidth: .infinity)
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("添加小工具").font(.title3.bold())
                        .accessibilityIdentifier("home.widget-library")
                    Text("拖动排序，点减号或拖到移除区即可移除。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("完成") { isEditing = false }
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
                } isTargeted: { isRemoveTargeted = $0 }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("home.widget-remove-target")
                .accessibilityHint("仅从首页移除，小工具页仍可使用")
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    ForEach(ToolItem.allCases.filter { !layout.slots.contains($0.homeID) }) { tool in
                        Button {
                            layout.add(tool.homeID)
                            editFeedback += 1
                        } label: { HomeWidgetCard(tool: tool) }
                            .buttonStyle(PressFeedbackStyle(cornerRadius: 18))
                            .onDrag { startDragging(tool) }
                            .disabled(!layout.slots.contains(nil))
                            .accessibilityLabel("添加\(tool.title)")
                            .accessibilityIdentifier("home.widget-add.\(tool.homeID)")
                    }
                }
            }
            .scrollIndicators(.hidden)
        }
        .padding(16)
        .background(AndroidParityPalette.raisedSurface(colorScheme), in: RoundedRectangle(cornerRadius: 32))
        .padding(.horizontal, 12)
        .padding(.bottom, 88)
    }

    private func loadLayout() async {
        if let stored = try? await layoutStore.load() {
            layout = stored
            return
        }
        let defaults = UserDefaults.standard
        if defaults.integer(forKey: "home.widget-layout-version") == 2,
           let data = defaults.data(forKey: "home.widget-layout"),
           let legacy = try? JSONDecoder().decode(HomeWidgetLayout.self, from: data) {
            layout = legacy
            try? await layoutStore.save(legacy)
            defaults.removeObject(forKey: "home.widget-layout")
            defaults.removeObject(forKey: "home.widget-layout-version")
        }
    }

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter(); formatter.locale = Locale(identifier: "zh_CN"); formatter.dateFormat = "MM-dd / EE"; return formatter
    }()
}

private struct HomeCourseTimelineIndicator: View {
    let state: HomeCourseTimelineState
    let isFirst: Bool
    let isLast: Bool

    private let active = Color(red: 100 / 255, green: 122 / 255, blue: 190 / 255)

    var body: some View {
        VStack(spacing: 0) {
            Rectangle()
                .fill(state == .upcoming ? Color.secondary.opacity(0.4) : active)
                .frame(width: state == .upcoming ? 1 : 2)
                .opacity(isFirst ? 0 : 1)
            Group {
                if state == .upcoming {
                    Circle()
                        .stroke(Color.secondary.opacity(0.65), lineWidth: 2)
                } else {
                    Circle().fill(active)
                }
            }
            .frame(width: state == .ongoing ? 10 : 8, height: state == .ongoing ? 10 : 8)
            Rectangle()
                .fill(state == .completed ? active : Color.secondary.opacity(0.4))
                .frame(width: state == .completed ? 2 : 1)
                .opacity(isLast ? 0 : 1)
        }
        .frame(width: 12, height: 40)
        .accessibilityHidden(true)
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
        .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 18))
    }
}

private struct HomeTextWidgetCard: View {
    @Environment(\.colorScheme) private var colorScheme
    let title: String
    let isEditing: Bool

    var body: some View {
        Text(title)
            .font(.headline.bold())
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.horizontal, 16)
            .background(AndroidParityPalette.surface(colorScheme), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            .rotationEffect(.degrees(isEditing ? -0.7 : 0))
    }
}

private struct HomeWeatherCard: View {
    @Environment(\.colorScheme) private var colorScheme
    let weather: WeatherResponse
    let configuration: WeatherHomeConfiguration

    var body: some View {
        AndroidCard(radius: 20, background: AndroidParityPalette.primaryContainer(colorScheme)) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    if configuration.showLocation {
                        Text(weather.locationName).font(.caption).foregroundStyle(.secondary)
                    }
                    HStack(alignment: .bottom, spacing: 8) {
                        if configuration.showTemperature {
                            Text(weather.temperature.map { "\(Int($0.rounded()))°" } ?? "--")
                                .font(.system(size: 32, weight: .light))
                                .nativeNumericTransition(value: weather.temperature)
                        }
                        if configuration.showCondition {
                            Text(weather.weather ?? "").font(.body)
                        }
                    }
                    Text(HomeWeatherPresentation.detail(
                        weather: weather,
                        showsAirQuality: configuration.showAirQuality
                    ))
                        .font(.caption2).foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "cloud.sun.fill").font(.system(size: 34)).foregroundStyle(.orange)
            }
            .padding(16)
        }
        .padding(.horizontal, 16)
    }
}

private struct CompactHomeWeatherCard: View {
    let weather: WeatherResponse

    var body: some View {
        HStack(spacing: 6) {
            Text(HomeWeatherPresentation.glyph(weather))
                .font(.system(size: 19))
            VStack(alignment: .leading, spacing: 0) {
                Text(weather.temperature.map { "\(Int($0.rounded()))°" } ?? "--°")
                    .font(.system(size: 17, weight: .bold))
                    .nativeNumericTransition(value: weather.temperature)
                Text(weather.weather ?? "天气")
                    .font(.caption2)
                    .lineLimit(1)
            }
            VStack(alignment: .trailing, spacing: 0) {
                ForEach(HomeWeatherPresentation.metricLines(weather), id: \.self) {
                    Text($0).font(.system(size: 10, weight: .medium)).lineLimit(1)
                }
            }
        }
        .padding(.horizontal, 10)
        .frame(minWidth: 154, maxWidth: 178, minHeight: 44, maxHeight: 44)
        .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 18))
    }
}

enum HomeWeatherPresentation {
    static func detail(weather: WeatherResponse, showsAirQuality: Bool) -> String {
        let wind = "\(weather.windDirection ?? "") \(weather.windPower ?? "")"
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard showsAirQuality else { return wind }
        return "\(wind)\(wind.isEmpty ? "" : " · ")空气\(weather.aqi.map(String.init) ?? "--")"
    }

    static func metricLines(_ weather: WeatherResponse) -> [String] {
        let nextSix = Array((weather.hourlyForecast ?? []).prefix(6))
        let probability = nextSix.compactMap(\.probabilityOfPrecipitation).max()
        let rainWords = ["雨", "雪", "雹"]
        let hasRain = [weather.weather, weather.forecast?.first?.weatherDay, weather.forecast?.first?.weatherNight]
            .compactMap { $0 }
            .contains { value in rainWords.contains { value.contains($0) } }
            || nextSix.contains { hour in
                guard let value = hour.weather else { return false }
                return rainWords.contains { value.contains($0) }
        }
        let rain = probability.map { "雨 \($0)%" } ?? (hasRain ? "雨 --" : nil)
        let ultraviolet: String?
        if let currentValue = weather.ultraviolet {
            ultraviolet = "UV \(Int(currentValue.rounded()))"
        } else if let hourlyValue = weather.hourlyForecast?.first?.ultravioletIndex {
            ultraviolet = "UV \(hourlyValue)"
        } else if let dailyValue = weather.forecast?.first?.ultravioletIndex {
            ultraviolet = "UV \(dailyValue)"
        } else {
            ultraviolet = nil
        }
        let fallback = weather.humidity.map { "湿 \($0)%" } ?? weather.windPower.map { "风 \($0)" }
        return [rain, ultraviolet, fallback].compactMap { $0 }.prefix(2).map { $0 }
    }

    static func glyph(_ weather: WeatherResponse) -> String {
        let code = Int(weather.weatherCode ?? weather.weatherIcon ?? "")
        let text = weather.weather ?? ""
        if (code.map { [100, 150].contains($0) } ?? false) || text.contains("晴") { return "☀" }
        if (code.map { (101...103).contains($0) || (151...153).contains($0) } ?? false)
            || ["多云", "少云", "云"].contains(where: text.contains) { return "⛅" }
        if (code.map { [104, 154].contains($0) } ?? false) || text.contains("阴") { return "☁" }
        if (code.map { (300...399).contains($0) } ?? false)
            || ["雨", "雹"].contains(where: text.contains) { return "☔" }
        if (code.map { (400...499).contains($0) } ?? false) || text.contains("雪") { return "❄" }
        if (code.map { (500...515).contains($0) } ?? false)
            || ["雾", "霾", "沙", "尘"].contains(where: text.contains) { return "≋" }
        if (code.map { (200...213).contains($0) } ?? false) || text.contains("风") { return "↝" }
        return "☁"
    }
}

private func shortLocation(_ value: String) -> String {
    value.replacingOccurrences(of: "博学北楼", with: "博北")
        .replacingOccurrences(of: "博学南楼", with: "博南")
        .replacingOccurrences(of: "笃行北楼", with: "笃北")
        .replacingOccurrences(of: "笃行南楼", with: "笃南")
        .replacingOccurrences(of: "互联大楼", with: "互楼")
}

private extension Array {
    subscript(safe index: Index) -> Element? { indices.contains(index) ? self[index] : nil }
}

private extension Color {
    init(hex: UInt) {
        self.init(red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }
}
