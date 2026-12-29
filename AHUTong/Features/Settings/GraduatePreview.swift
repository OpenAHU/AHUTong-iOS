#if DEBUG || AHUTONG_ALPHA || AHUTONG_TESTFLIGHT
import SwiftUI

struct GraduatePreview: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var previewModel: AppModel
    @State private var tab: AppTab = .home
    @State private var selectedWeek: Int
    @State private var course: Course?
    @State private var showCode = false
    @State private var search = ""
    @State private var searching = false
    private let sample: GraduateSample

    init(week: Int, clock: Date, online: Bool) {
        let data = GraduateSample(week: week, clock: clock, online: online)
        sample = data
        _previewModel = StateObject(wrappedValue: AppModel(graduatePreview: data))
        _selectedWeek = State(initialValue: week)
    }

    var body: some View {
        TabView(selection: $tab) {
            ForEach(AppTab.allCases) { item in
                NavigationStack {
                    Group {
                        switch item {
                        case .home:
                            HomeView(appModel: previewModel, showsFullQRCode: $showCode, onFullQRCodeDismiss: {}) {
                                tab = .schedule
                            }
                        case .schedule: timetable
                        case .tools:
                            ToolsView(appModel: previewModel, searchText: $search, searchPresented: $searching)
                        case .settings: profile
                        }
                    }
                    .navigationDestination(for: ToolItem.self) { tool in
                        destination(tool)
                            .navigationTitle(tool.title)
                            .navigationBarTitleDisplayMode(.inline)
                            .toolbar(.visible, for: .navigationBar)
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
        .overlay { PreviewControl(clock: ScheduleWeekGrid.clock(sample.clockMinutes)) { dismiss() } }
        .overlay { DebugFPSOverlay() }
    }

    @ViewBuilder
    private func destination(_ tool: ToolItem) -> some View {
        switch tool {
        case .grade: GradeView(sample: sample)
        case .attendance: AttendanceView(sample: sample)
        case .studentMail: StudentMailView(appModel: previewModel)
        case .lostFound: LostFoundView(appModel: previewModel)
        case .cardBilling: CardBillingView(appModel: previewModel)
        case .laundry: LaundryView(userID: "graduate-preview", demo: true)
        case .locker: LockerView(appModel: previewModel)
        case .campusNotices: CampusNoticeView(demo: true)
        case .fitness: FitnessView()
        case .schoolBus: SchoolBusView(appModel: previewModel)
        case .identityCode, .pddIdentityCode, .phoneBook, .schoolCalendar, .studyRepository, .weather, .canteen:
            if sample.online || tool == .phoneBook {
                ToolDestination(tool: tool, appModel: previewModel)
            } else {
                ContentUnavailableView("请先同意隐私政策", systemImage: "hand.raised")
            }
        case .bathroom, .electricity, .networkRecharge:
            ContentUnavailableView("模拟模式不支持缴费", systemImage: "creditcard")
        case .exam, .programCompletion, .freeClassroom, .evaluation:
            ContentUnavailableView("研究生教务暂不支持", systemImage: "graduationcap")
        }
    }

    private var timetable: some View {
        GeometryReader { geo in
            AndroidScreen {
                ScrollView {
                    ScheduleWeekGrid(courses: GraduateSample.courses, presentation: .init(),
                                     currentDisplayWeek: sample.week, currentWeekdayIndex: 0,
                                     showAllCourses: false,
                                     preview: .init(minute: sample.clockMinutes, enabled: true),
                                     selectedWeek: $selectedWeek, selectedCourse: $course) {
                        ScheduleCalendar.date(week: $1, weekday: $0, currentWeek: 1, referenceDate: GraduateSample.monday)
                    }
                }
            }
            .toolbar {
                ScheduleWeekToolbar(weekWidth: max(44, geo.size.width - 106),
                                    presentation: .init(), selectedWeek: $selectedWeek)
                ToolActionToolbar {
                    Button("回到当前周", systemImage: "location") { selectedWeek = sample.week }
                }
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $course) { CourseDetailView(course: $0) }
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
            } footer: { Text("模拟数据，不影响真实账号。") }
        }
        .navigationTitle("设置")
    }
}

private struct PreviewControl: View {
    let clock: String
    let exit: () -> Void
    @State private var position = UnitPoint.bottomLeading
    @GestureState private var movement = CGSize.zero
    @State private var size = CGSize(width: 134, height: 44)

    var body: some View {
        GeometryReader { geometry in
            let width = max(0, geometry.size.width - size.width - 24)
            let height = max(0, geometry.size.height - size.height - 88)
            HStack(spacing: 0) {
                Label("模拟 \(clock)", systemImage: "graduationcap.fill")
                    .font(.caption.weight(.medium).monospacedDigit())
                    .padding(.leading, 12)
                Button(action: exit) {
                    Image(systemName: "xmark").font(.caption.bold()).frame(width: 44, height: 44)
                }
                .accessibilityLabel("退出预览")
                .accessibilityIdentifier("debug.graduate.exit")
            }
            .fixedSize()
            .componentCapsule(fill: .regularMaterial)
            .shadow(color: .black.opacity(0.1), radius: 5, y: 2)
            .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
            .offset(x: 12 + min(width, max(0, position.x * width + movement.width)),
                    y: 6 + min(height, max(0, position.y * height + movement.height)))
            .simultaneousGesture(DragGesture(minimumDistance: 6, coordinateSpace: .global)
                .updating($movement) { value, delta, _ in delta = value.translation }
                .onEnded { value in
                    position = UnitPoint(x: min(1, max(0, position.x + value.translation.width / max(1, width))),
                                         y: min(1, max(0, position.y + value.translation.height / max(1, height))))
                })
        }
    }
}
#endif
