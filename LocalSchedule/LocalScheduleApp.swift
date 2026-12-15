import SwiftUI

enum AppRuntime {
    static let testDirectory: URL? = {
        #if DEBUG
        let environment = ProcessInfo.processInfo.environment
        let id = environment["SCHEDULE_TEST_ID"].flatMap(UUID.init(uuidString:))
        if id != nil || environment["XCTestConfigurationFilePath"] != nil {
            return URL.temporaryDirectory.appending(path: (id ?? UUID()).uuidString)
        }
        #endif
        return nil
    }()
    static var usesIsolatedUITestStorage: Bool { testDirectory != nil }

    @MainActor static let sessionDefaults = testDirectory.flatMap {
        UserDefaults(suiteName: "local-schedule." + $0.lastPathComponent)
    } ?? .standard
}

@main
struct LocalScheduleApp: App {
    @State private var library = ScheduleLibrary.current()
    @State private var weather = CityWeather.current()
    @State private var tab = AppTab.home
    @State private var today = Date()
    @State private var openCurrentWeek = UUID()
    @AppStorage("theme.color", store: AppRuntime.sessionDefaults) private var theme = AndroidThemeColor.defaultValue
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some Scene {
        WindowGroup {
            Group {
                if library.loaded {
                    TabView(selection: $tab) {
                        ForEach(AppTab.allCases) { item in
                            NavigationStack { screen(item) }
                                .tabItem {
                                    Label {
                                        Text(item.title)
                                    } icon: {
                                        Image(item.iconAssetName).renderingMode(.template)
                                    }
                                    .accessibilityIdentifier("tab.\(item.rawValue)")
                                }
                                .tag(item)
                        }
                    }
                } else if library.error != nil {
                    ContentUnavailableView {
                        Label("课表尚未载入", systemImage: "calendar.badge.exclamationmark")
                    } description: {
                        Text("请稍后重试。原文件已保留。")
                    } actions: { Button("重新读取") { library.load() } }
                } else {
                    ProgressView()
                }
            }
            .defaultAppStorage(AppRuntime.sessionDefaults)
            .environment(\.timeZone, ScheduleCalendar.campus.timeZone)
            .tint(AndroidThemeColor.color(for: theme))
            .task { if !library.loaded { library.load() } }
            .task(id: library.loaded ? library.plan : nil) { await library.syncWidget() }
            .onChange(of: ScheduleCalendar.monday(containing: today)) {
                if library.loaded { Task { await library.syncWidget() } }
            }
            .onOpenURL { url in
                if url.scheme == "ahutong-local", url.host == "schedule" { showSchedule() }
            }
            .onChange(of: phase) { _, value in
                if value == .active { today = Date() }
            }
            .onReceive(Timer.publish(every: 60, on: .main, in: .common).autoconnect()) { today = $0 }
        }
    }

    private func showSchedule() {
        openCurrentWeek = UUID()
        withAnimation(reduceMotion ? nil : .smooth(duration: 0.3)) { tab = .schedule }
    }

    @ViewBuilder private func screen(_ tab: AppTab) -> some View {
        switch tab {
        case .home:
            LocalHome(plan: library.plan, today: today, weather: weather, showSchedule: showSchedule)
        case .schedule:
            TimetableView(library: library, today: today, openCurrentWeek: openCurrentWeek)
        case .tools:
            LocalTools(library: library, weather: weather)
        case .settings:
            LocalSettings(library: library, weather: weather, theme: $theme)
        }
    }
}

private struct LocalHome: View {
    let plan: LocalTimetable
    let today: Date
    let weather: CityWeather
    let showSchedule: () -> Void
    @AppStorage("weather.show-on-home") private var showWeather = false
    @AppStorage("weather.home.mode") private var weatherMode = WeatherHomeMode.detailed.rawValue
    @AppStorage("weather.home.show-location") private var showLocation = true
    @AppStorage("weather.home.show-temperature") private var showTemperature = true
    @AppStorage("weather.home.show-condition") private var showCondition = true
    @AppStorage("weather.home.show-air-quality") private var showAirQuality = true

    private var recentWeather: CityForecast? {
        guard let cached = weather.forecast, today.timeIntervalSince(cached.savedAt) <= 3600 else { return nil }
        return cached
    }

    private var todayCourses: [Course] {
        let day = (ScheduleCalendar.campus.component(.weekday, from: today) + 5) % 7 + 1
        return plan.courses(in: plan.week(on: today), day: day)
    }

    private var summary: HomeCourseSummary {
        if plan.courses.isEmpty {
            return .init(title: "今日课程", headline: "还没有课表", detail: "轻点添加课程或导入课表", focusedCourseID: nil)
        }
        if !LocalTimetable.weeks.contains(plan.week(on: today)) {
            return .init(title: "今日课程", headline: "请校准教学周", detail: "在课表设置中选择当前周", focusedCourseID: nil)
        }
        if todayCourses.isEmpty {
            return .init(title: "今日课程", headline: "今天没有课", detail: "轻点查看本周安排", focusedCourseID: nil)
        }
        return HomeCourseSummary.make(courses: todayCourses, now: today, calendar: ScheduleCalendar.campus)
    }

    var body: some View {
        AndroidScreen {
            ScrollView {
                LazyVStack(spacing: 24) {
                    HomeDayHeader(referenceDate: today, summary: summary, refreshAnimation: 0,
                                  onOpenSchedule: showSchedule) {
                        if showWeather, weatherMode == "compact", let cached = recentWeather {
                            NavigationLink { CityWeatherView(model: weather) } label: {
                                CompactHomeWeatherCard(weather: cached.response)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    if !todayCourses.isEmpty {
                        HomeDayCourses(todayCourses: todayCourses, referenceDate: today,
                                       onOpenSchedule: showSchedule)
                    }
                    if showWeather, weatherMode != "compact", let cached = recentWeather {
                        NavigationLink { CityWeatherView(model: weather) } label: {
                            HomeWeatherCard(weather: cached.response, configuration: .init(
                                showLocation: showLocation, showTemperature: showTemperature,
                                showCondition: showCondition, showAirQuality: showAirQuality))
                        }
                        .buttonStyle(.plain)
                    }
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
                        Button(action: showSchedule) { tile(plan.courses.isEmpty ? "添加课程" : "本周课表") }
                        NavigationLink { CityWeatherView(model: weather) } label: { tile("天气") }
                        NavigationLink { PeriodList() } label: { tile("作息时间") }
                        NavigationLink { PhoneBookView() } label: { tile("电话本") }
                    }
                    .buttonStyle(PressFeedbackStyle(cornerRadius: 24))
                    .padding(.horizontal, 16)
                }
                .padding(.bottom, 16)
            }
            .scrollIndicators(.hidden)
        }
        .toolbar(.hidden, for: .navigationBar)
    }

    private func tile(_ name: String) -> some View {
        HomeTextWidgetCard(title: name, isEditing: false).frame(height: 94)
    }
}

private struct LocalTools: View {
    let library: ScheduleLibrary
    let weather: CityWeather
    @State private var search = ""
    @State private var showGuide = false

    private enum Tool: String, CaseIterable {
        case periods = "作息时间", weather = "天气", phone = "电话本"
    }

    var body: some View {
        let matches = Tool.allCases.filter { search.isEmpty || $0.rawValue.localizedStandardContains(search) }
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                ForEach(["学业教务", "校园生活"], id: \.self) { category in
                    let tools = matches.filter { ($0 == .periods) == (category == "学业教务") }
                    if !tools.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(category).font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                                .padding(.horizontal, 4).accessibilityAddTraits(.isHeader)
                            LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible())], spacing: 10) {
                                ForEach(tools, id: \.self) { tool in
                                    NavigationLink {
                                        switch tool {
                                        case .periods: PeriodList()
                                        case .weather: CityWeatherView(model: weather)
                                        case .phone: PhoneBookView()
                                        }
                                    } label: {
                                        ToolCard(title: tool.rawValue) {
                                            switch tool {
                                            case .periods: Image(systemName: "clock").foregroundStyle(.indigo)
                                            case .weather: Image(systemName: "sun.max.fill").foregroundStyle(.orange)
                                            case .phone: Image(systemName: "person.crop.rectangle.stack").foregroundStyle(.teal)
                                            }
                                        }
                                    }
                                    .buttonStyle(PressFeedbackStyle(cornerRadius: 18))
                                    .accessibilityLabel(tool.rawValue)
                                }
                            }
                        }
                    }
                }
                if search.isEmpty {
                    Button { showGuide = true } label: {
                        Label("添加课表小组件", systemImage: "rectangle.grid.2x2")
                            .font(.subheadline).frame(maxWidth: .infinity, minHeight: 36)
                    }
                    .buttonStyle(.bordered).buttonBorderShape(.roundedRectangle(radius: 16))
                }
            }
            .padding(16)
        }
        .appBackground()
        .overlay { if matches.isEmpty { ContentUnavailableView.search(text: search) } }
        .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "搜索小工具")
        .navigationTitle("小工具")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showGuide) {
            NavigationStack {
                WidgetGuide(library: library)
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { showGuide = false } } }
            }
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
    }
}

private struct PeriodList: View {
    var body: some View {
        List(1...13, id: \.self) { period in
            LabeledContent("第 \(period) 节") {
                Text("\(periodTime(period)) – \(periodTime(period, end: true))").monospacedDigit()
            }
        }
        .appBackground().navigationTitle("作息时间").navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
    }
}
