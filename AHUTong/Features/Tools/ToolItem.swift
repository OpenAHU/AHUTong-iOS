import SwiftUI

enum ToolCategory: String, CaseIterable {
    case payment = "缴费充值", academic = "学业教务", campus = "校园生活", learning = "学习工具"
}

enum ToolItem: String, CaseIterable, Identifiable, Sendable {
    case bathroom, electricity, networkRecharge = "network-recharge"
    case campusNotices = "campus-notices", grade, evaluation, exam, schoolCalendar = "school-calendar", programCompletion = "program-completion"
    case freeClassroom = "free-classroom", attendance
    case lostFound = "lost-found", weather, studentMail = "student-mail", phoneBook = "phone-book"
    case schoolBus = "school-bus", laundry, locker, canteen, cardBilling = "card-billing"
    case identityCode = "identity-code", pddIdentityCode = "pdd-identity-code"
    case fitness, studyRepository = "study-repository"

    var id: String { rawValue }
    // Keep identifiers already stored in home.widget-layout.v2.
    var homeID: String {
        self == .studyRepository ? "repository" : rawValue.replacingOccurrences(of: "-", with: "_")
    }
    func isAvailable(postgraduate: Bool) -> Bool {
        !postgraduate || ![.exam, .evaluation, .freeClassroom, .programCompletion].contains(self)
    }

    var title: String { presentation.title }
    var symbol: String { presentation.symbol }
    var tint: Color { presentation.tint }
    var category: ToolCategory { presentation.category }

    private var presentation: (title: String, symbol: String, tint: Color, category: ToolCategory) {
        switch self {
        case .campusNotices: ("校园通知", "megaphone.fill", .orange, .academic)
        case .fitness: ("体测计算器", "figure.run", .green, .learning)
        case .laundry: ("洗衣房", "washer.fill", .cyan, .campus)
        case .locker: ("外卖取餐", "takeoutbag.and.cup.and.straw.fill", .orange, .campus)
        case .schoolBus: ("校车", "bus.fill", .indigo, .campus)
        case .bathroom: ("浴室缴费", "shower.fill", .teal, .payment)
        case .electricity: ("电控缴费", "bolt.fill", .orange, .payment)
        case .networkRecharge: ("网费充值", "network", .blue, .payment)
        case .grade: ("成绩单", "chart.bar.doc.horizontal", .orange, .academic)
        case .attendance: ("教务考勤", "checkmark.rectangle", .mint, .academic)
        case .canteen: ("必吃榜", "fork.knife", .orange, .campus)
        case .evaluation: ("教评", "checklist", .teal, .academic)
        case .exam: ("考试安排", "mappin.and.ellipse", .green, .academic)
        case .schoolCalendar: ("校历", "square.grid.2x2", .purple, .academic)
        case .programCompletion: ("培养方案", "graduationcap", .indigo, .academic)
        case .freeClassroom: ("空闲教室", "building.2", .cyan, .academic)
        case .phoneBook: ("电话本", "person.crop.rectangle.stack", .teal, .campus)
        case .studentMail: ("校园邮箱", "envelope", .blue, .campus)
        case .lostFound: ("失物招领", AndroidParitySymbol.lostAndFoundBag, .blue, .campus)
        case .weather: ("天气", "sun.max.fill", .orange, .campus)
        case .cardBilling: ("校园卡账单", "list.bullet.rectangle", .teal, .campus)
        case .pddIdentityCode: ("多身份码", "barcode.viewfinder", .red, .campus)
        case .identityCode: ("淘身份码", "qrcode", .orange, .campus)
        case .studyRepository: ("学习资料", "doc.on.doc", .brown, .learning)
        }
    }
}

struct ToolDestination: View {
    @Environment(\.colorScheme) private var colorScheme
    let tool: ToolItem
    let appModel: AppModel

    var body: some View {
        Group {
            if tool.isAvailable(postgraduate: appModel.isPostgraduate) {
                content
            } else {
                ContentUnavailableView("研究生教务暂不支持此功能", systemImage: "graduationcap")
            }
        }
            .navigationTitle(tool.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(.visible, for: .navigationBar)
            .toolbar(.visible, for: .tabBar)
            .background(NativeNavigationGestureBridge())
            .appBackground()
            .onAppear { AppDiagnostics.shared.page("tools.\(tool.rawValue)", dark: colorScheme == .dark, wallpaper: AppBackgroundStore.shared.image != nil) }
    }

    @ViewBuilder
    private var content: some View {
        switch tool {
        case .campusNotices: CampusNoticeView(demo: AppRuntime.isDemoSession || appModel.isGraduatePreview)
        case .fitness: FitnessView()
        case .laundry:
            LaundryView(userID: appModel.isGraduatePreview ? "graduate-preview" : accountID,
                        demo: AppRuntime.isDemoSession || appModel.isGraduatePreview).id(accountID)
        case .locker: LockerView(appModel: appModel).id(accountID)
        case .schoolBus: SchoolBusView(appModel: appModel)
        case .bathroom: BathroomPaymentView(appModel: appModel)
        case .electricity: ElectricityPaymentView(appModel: appModel)
        case .networkRecharge: NetworkRechargeView(appModel: appModel)
        case .grade: GradeView(appModel: appModel)
        case .evaluation: EvaluationView(appModel: appModel).id(accountID)
        case .exam: ExamView(appModel: appModel).id(accountID)
        case .schoolCalendar: SchoolCalendarView()
        case .programCompletion: ProgramCompletionView(appModel: appModel)
        case .freeClassroom: FreeClassroomView(appModel: appModel).id(accountID)
        case .attendance: AttendanceView(appModel: appModel).id(accountID)
        case .lostFound: LostFoundView(appModel: appModel).id(accountID)
        case .weather: WeatherView()
        case .studentMail: StudentMailView(appModel: appModel)
        case .phoneBook: PhoneBookView()
        case .canteen: CanteenRankingView(appModel: appModel).id(accountID)
        case .cardBilling: CardBillingView(appModel: appModel)
        case .identityCode: IdentityCodeView()
        case .pddIdentityCode: IdentityCodeView(provider: .pinduoduo)
        case .studyRepository: StudyRepositoryView()
        }
    }

    private var accountID: String {
        if case let .authenticated(user) = appModel.sessionState { user.studentID } else { "guest" }
    }
}

struct ToolIcon: View {
    let tool: ToolItem

    var body: some View {
        Image(systemName: tool.symbol)
            .foregroundStyle(tool.tint)
            .overlay {
                if tool == .lostFound {
                    Image(systemName: AndroidParitySymbol.lostAndFoundQuestion)
                        .font(.system(size: 8, weight: .semibold))
                        .foregroundStyle(tool.tint)
                }
            }
            .accessibilityHidden(true)
    }
}
