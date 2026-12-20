#if DEBUG || AHUTONG_ALPHA
import SwiftUI

struct GraduatePreview: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var previewModel: AppModel
    @State private var tab: AppTab = .home
    @State private var selectedWeek: Int
    @State private var course: Course?
    @State private var showReport = false
    private let sample: GraduateSample
    private let cardOnly: Bool
    private let online: Bool

    init(week: Int, clock: Date, cardOnly: Bool, online: Bool) {
        let data = GraduateSample(week: week, clock: clock)
        sample = data
        _previewModel = StateObject(wrappedValue: AppModel(graduatePreview: data))
        self.cardOnly = cardOnly
        self.online = online
        _selectedWeek = State(initialValue: week)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label("研究生模拟 · \(ScheduleWeekGrid.clock(sample.clockMinutes))", systemImage: "graduationcap.fill")
                    .font(.subheadline.weight(.medium))
                Spacer()
                Button("退出预览") { dismiss() }
                    .accessibilityIdentifier("debug.graduate.exit")
            }
            .padding(.horizontal, 20).frame(minHeight: 46)
            TabView(selection: $tab) {
                ForEach(AppTab.allCases) { item in
                    NavigationStack {
                        switch item {
                        case .home: home
                        case .schedule: timetable
                        case .tools: tools
                        case .settings: profile
                        }
                    }
                    .tabItem {
                        Label { Text(item.title) } icon: {
                            Image(item.iconAssetName).renderingMode(.template)
                        }
                        .accessibilityIdentifier("debug.tab." + item.rawValue)
                    }
                    .tag(item)
                }
            }
        }
        .overlay { DebugFPSOverlay() }
        .fullScreenCover(isPresented: $showReport) {
            AnnualReportView(appModel: previewModel, user: GraduateSample.user, onOpenSchedule: { tab = .schedule },
                             preview: sample.report(cardOnly: cardOnly), previewOnline: online)
        }
    }

    private var home: some View {
        let today = GraduateSample.courses.filter { $0.weekday == 1 && $0.occurs(inWeek: sample.week) }
        return AndroidScreen {
            ScrollView {
                VStack(spacing: 22) {
                    HomeDayHeader(referenceDate: sample.date, summary: .make(courses: today, now: sample.date, calendar: ScheduleCalendar.campus),
                                  refreshAnimation: 0, onOpenSchedule: { tab = .schedule }) {
                        Button { showReport = true } label: {
                            Label("年度报告", systemImage: "paperplane.fill")
                                .font(.subheadline.weight(.semibold))
                                .padding(.horizontal, 14).padding(.vertical, 10)
                                .componentCapsule(fill: .thinMaterial)
                        }
                        .accessibilityIdentifier("debug.graduate.annual")
                    }
                    if !today.isEmpty {
                        HomeDayCourses(todayCourses: today, referenceDate: sample.date) { tab = .schedule }
                    }
                    HStack {
                        Label("校园卡余额", systemImage: "creditcard")
                        Spacer()
                        Text("¥86.50").font(.title3.bold().monospacedDigit())
                    }
                    .padding(18).componentSurface(24, fill: Color(uiColor: .secondarySystemGroupedBackground))
                    .padding(.horizontal)
                    toolGrid
                }
                .padding(.vertical)
            }
        }
    }

    private var timetable: some View {
        GeometryReader { geo in
            AndroidScreen {
                ScrollView {
                    ScheduleWeekGrid(courses: GraduateSample.courses, presentation: .init(),
                                     currentDisplayWeek: sample.week, currentWeekdayIndex: 0,
                                     showAllCourses: false, selectedWeek: $selectedWeek, selectedCourse: $course) {
                        ScheduleCalendar.date(week: $1, weekday: $0, currentWeek: 1, referenceDate: GraduateSample.monday)
                    }
                }
            }
            .toolbar {
                ScheduleWeekToolbar(weekWidth: max(44, geo.size.width - 106),
                                    presentation: .init(), selectedWeek: $selectedWeek)
                ToolbarItem(placement: .topBarTrailing) {
                    Button("回到当前周", systemImage: "location") { selectedWeek = sample.week }
                }
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $course) { CourseDetailView(course: $0) }
    }

    private var toolGrid: some View {
        LazyVGrid(columns: [.init(.adaptive(minimum: 148), spacing: 12)], spacing: 12) {
            ForEach([ToolItem.grade, .attendance].filter { $0.isAvailable(postgraduate: true) }) { tool in
                NavigationLink {
                    if tool == .grade { GradeView(sample: sample) }
                    else { AttendanceView(sample: sample) }
                } label: {
                    ToolCard(title: tool.title) { ToolIcon(tool: tool) }
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("debug.graduate." + tool.rawValue)
            }
        }
        .padding(.horizontal)
    }

    private var tools: some View {
        AndroidScreen {
            ScrollView {
                toolGrid.padding(.top)
                Text("仅展示可交互的模拟教务工具。")
                    .font(.footnote).foregroundStyle(.secondary).padding()
            }
        }
        .navigationTitle("小工具")
    }

    private var profile: some View {
        ComponentForm {
            Section("研究生教务") {
                LabeledContent("姓名", value: GraduateSample.user.name)
                LabeledContent("学号", value: GraduateSample.user.studentID)
                LabeledContent("专业", value: "计算机科学与技术")
                LabeledContent("学期", value: "2026–2027 学年秋学期")
                LabeledContent("教学周", value: "第 \(sample.week) 周")
            }
            Section {
                Button("退出预览") { dismiss() }
            } footer: { Text("此处仅使用演示数据，没有切换你的账号。") }
        }
        .navigationTitle("设置")
    }
}

#endif
