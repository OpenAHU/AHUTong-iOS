import SwiftUI
import Photos

struct AnnualReportView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @ObservedObject var appModel: AppModel
    let user: User
    let onOpenSchedule: () -> Void
    #if DEBUG || AHUTONG_ALPHA || AHUTONG_TESTFLIGHT
    private var preview: GraduateSample? { appModel.campusAPI as? GraduateSample }
    #endif

    @State private var preparing = true
    @State private var page: AnnualReportResources.Page?
    @State private var fallback = false
    @State private var generation = 0
    @State private var progress = ReportProgress()
    @State private var checkpoint: AnnualReportBuilder?
    @State private var offerPartial = false
    @State private var payload: AnnualReportPayload?
    @State private var encoded: String?
    @State private var error: String?
    @State private var message: String?
    @State private var share: ReportImage?
    @State private var tool: ToolItem?
    @State private var login = false

    var body: some View {
        NavigationStack {
            Group {
                if preparing {
                    ProgressView("正在准备年度报告...")
                } else if let page, !fallback, error == nil {
                    ZStack(alignment: .topLeading) {
                        AnnualReportWebView(page: page, progress: progress, encoded: encoded, generation: generation,
                                            active: phase == .active && tool == nil && !login && share == nil,
                                            onEvent: handle, onFailure: { fallback = true }, isPostgraduate: user.isPostgraduate)
                            .ignoresSafeArea(.container)
                        closeButton
                    }
                    .toolbar(.hidden, for: .navigationBar)
                    .statusBarHidden()
                } else if let error {
                    ContentUnavailableView {
                        Label("报告生成失败", systemImage: "exclamationmark.circle")
                    } description: { Text(error) } actions: { Button("重试", action: refresh) }
                } else if let payload {
                    AnnualReportSummary(report: payload, progress: progress, open: open)
                } else {
                    List(progress.stages) { stage in
                        HStack {
                            Text(stage.label)
                            Spacer()
                            switch stage.state {
                            case .pending: Text("等待").foregroundStyle(.secondary)
                            case .running: ProgressView()
                            case .failed: Text(stage.reason ?? "暂时无法获取").foregroundStyle(.secondary)
                            case .done: Image(systemName: "checkmark").foregroundStyle(.green)
                            }
                        }
                    }
                }
            }
            .overlay(alignment: .topTrailing) {
                if offerPartial, let checkpoint, payload == nil, error == nil {
                    Button("先看已有数据") {
                        guard appModel.sessionState == .authenticated(user) else { dismiss(); return }
                        do { try show(checkpoint.build()) }
                        catch { self.error = "无法完成统计，请稍后重试" }
                    }
                    .font(.subheadline.weight(.medium))
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(.capsule)
                    .padding(.trailing, 16)
                    .padding(.top, 6)
                    .accessibilityIdentifier("annual.show-partial")
                }
            }
            .navigationTitle("\(String(page?.year ?? 2026)) 年度报告")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭", systemImage: "xmark") { dismiss() }.accessibilityIdentifier("annual.close")
                }
                if !preparing && (fallback || page == nil) {
                    ToolbarItem(placement: .primaryAction) {
                        Button("刷新", systemImage: "arrow.clockwise", action: refresh)
                    }
                }
            }
            .navigationDestination(item: $tool) { ToolDestination(tool: $0, appModel: appModel) }
        }
        .task(id: payload == nil ? generation : nil) {
            if payload == nil { await load(generation) }
        }
        .task(id: checkpoint != nil && payload == nil) {
            guard checkpoint != nil, payload == nil else { return }
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
            if !Task.isCancelled { offerPartial = true }
        }
        .onChange(of: appModel.sessionState) { _, state in
            if state != .authenticated(user) { dismiss() }
        }
        .onDisappear {
            if let directory = page?.directory { try? FileManager.default.removeItem(at: directory) }
        }
        .sheet(item: $share) { card in
            ReportShareView(card: card) { result in
                share = nil
                message = result
            }
        }
        .confirmationDialog("重新登录校园账号？", isPresented: $login, titleVisibility: .visible) {
            Button("重新登录") { Task { await appModel.requireReauthentication() } }
        }
        .alert("年度报告", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("好") { message = nil }
        } message: { Text(message ?? "") }
    }

    private var closeButton: some View {
        Button { dismiss() } label: {
            Image(systemName: "xmark")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.primary)
                .frame(width: 32, height: 32)
                .background(.regularMaterial, in: Circle())
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("关闭年度报告")
        .accessibilityIdentifier("annual.close")
        .padding(.leading, 10)
    }

    private func refresh() {
        fallback = false
        checkpoint = nil
        offerPartial = false
        payload = nil
        encoded = nil
        error = nil
        progress = ReportProgress(postgraduate: user.isPostgraduate)
        generation += 1
    }

    private func handle(_ event: ReportEvent) {
        switch event.type {
        case .refresh: refresh()
        case .openSource: if let source = event.sourceId { open(source) }
        case .shareImage:
            guard let text = event.base64, let payload else { return }
            let current = generation
            Task {
                guard let data = await ReportEvent.image(text), let image = UIImage(data: data) else {
                    message = "分享图生成失败"
                    return
                }
                guard current == generation else { return }
                share = ReportImage(data: data, image: image, year: payload.year)
            }
        default: break
        }
    }

    private func open(_ source: ReportEvent.Source) {
        #if DEBUG || AHUTONG_ALPHA || AHUTONG_TESTFLIGHT
        if preview != nil && source != .timetable {
            message = "预览模式不会绑定账号或请求真实数据。"
            return
        }
        #endif
        switch source {
        case .card: tool = .cardBilling
        case .exam: if !user.isPostgraduate { tool = .exam }
        case .attendance: tool = .attendance
        case .timetable: dismiss(); onOpenSchedule()
        case .persona: tool = .grade
        case .login: login = true
        }
    }

    private func show(_ report: AnnualReportPayload) throws {
        let data = try JSONEncoder().encode(report)
        progress.finish(with: report)
        checkpoint = nil
        offerPartial = false
        payload = report
        if !report.hasData { fallback = true }
        encoded = data.base64EncodedString()
    }

    private func load(_ id: Int) async {
        guard appModel.sessionState == .authenticated(user) else { dismiss(); return }
        progress = ReportProgress(postgraduate: user.isPostgraduate)
        #if DEBUG || AHUTONG_ALPHA || AHUTONG_TESTFLIGHT
        let localReport = preview?.report() ?? (AppRuntime.isDemoSession ? Self.exampleBuilder(postgraduate: user.isPostgraduate).build() : nil)
        let loadPage = preview.map { $0.online && !AppRuntime.usesIsolatedUITestStorage } ?? !AppRuntime.isDemoSession
        #else
        let localReport: AnnualReportPayload? = nil
        let loadPage = true
        #endif
        if page == nil && loadPage {
            let result = try? await AnnualReportResources.shared.resolve()
            guard !Task.isCancelled else {
                if let directory = result?.directory { try? FileManager.default.removeItem(at: directory) }
                return
            }
            page = result
        }
        guard appModel.sessionState == .authenticated(user), !Task.isCancelled, id == generation else { return }
        preparing = false
        do {
            let report: AnnualReportPayload
            if let localReport {
                #if DEBUG
                if AppRuntime.usesIsolatedUITestStorage && ProcessInfo.processInfo.arguments.contains("--demo-annual-slow") {
                    checkpoint = Self.exampleBuilder(postgraduate: user.isPostgraduate, cardOnly: true)
                    try await Task.sleep(for: .seconds(30))
                }
                #endif
                report = localReport
            } else {
                let repository = AnnualReportRepository(api: appModel.campusAPI, user: user, scheduleStore: appModel.scheduleStore)
                report = try await repository.load(year: page?.year ?? 2026, force: id > 0, onCheckpoint: { value in
                    await MainActor.run {
                        if id == generation, !Task.isCancelled, payload == nil,
                           appModel.sessionState == .authenticated(user) { checkpoint = value }
                    }
                }) { value in
                    await MainActor.run { if id == generation, payload == nil { progress = value } }
                }
            }
            try Task.checkCancellation()
            guard id == generation, payload == nil, appModel.sessionState == .authenticated(user) else { return }
            try show(report)
        } catch {
            if id == generation && !Task.isCancelled && payload == nil { self.error = "无法完成统计，请稍后重试" }
        }
    }

    private static func exampleBuilder(postgraduate: Bool, cardOnly: Bool = false) -> AnnualReportBuilder {
        var builder = AnnualReportBuilder(year: 2026, postgraduate: postgraduate)
        builder.markCardAvailable()
        if let date = ReportDates.timestamp("2026-03-02 11:53:00") {
            builder.addCardRecord(.init(time: date, amountFen: 1250, kind: .meal, balanceAfterFen: 8000,
                                        terminal: "demo", canteen: "榴园食堂", location: "榴园一楼", name: "榴园食堂"))
        }
        if cardOnly { return builder }
        if !postgraduate {
            builder.setExams([])
            builder.setTimetable([])
        }
        builder.setAttendance([])
        return builder
    }
}

private struct ReportImage: Identifiable {
    let id = UUID()
    let data: Data
    let image: UIImage
    let year: Int
}

private struct ReportShareView: View {
    let card: ReportImage
    let complete: (String) -> Void
    @State private var saving = false
    var body: some View {
        VStack(spacing: 16) {
            Image(uiImage: card.image).resizable().scaledToFit().accessibilityLabel("年度报告分享图")
            HStack(spacing: 24) {
                Button("保存到相册", systemImage: "square.and.arrow.down") {
                    saving = true
                    Task { @MainActor in
                        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
                        guard status == .authorized || status == .limited else { complete("请允许添加照片后重试"); return }
                        let data = card.data
                        do {
                            // PhotoKit runs this block on its own queue, outside the view's main actor.
                            try await PHPhotoLibrary.shared().performChanges { @Sendable [data] in
                                PHAssetCreationRequest.forAsset().addResource(with: .photo, data: data, options: nil)
                            }
                            complete("已保存到相册")
                        } catch { complete("保存失败，请重试") }
                    }
                }.disabled(saving)
                ShareLink(item: Image(uiImage: card.image), preview: SharePreview("\(String(card.year)) 年度报告", image: Image(uiImage: card.image))) {
                    Label("分享", systemImage: "square.and.arrow.up")
                }
            }.buttonStyle(.bordered)
        }
        .padding(24)
        .presentationDragIndicator(.visible)
    }
}

private struct AnnualReportSummary: View {
    let report: AnnualReportPayload
    let progress: ReportProgress
    let open: (ReportEvent.Source) -> Void

    var body: some View {
        List {
            if let persona = report.persona, let days = persona.daysSinceAdmission {
                Section("我的安大") { LabeledContent("入学至今", value: "\(days) 天") }
            }
            if let bill = report.bill {
                Section("校园卡") {
                    LabeledContent("全年支出", value: CardBill.money(bill.totalExpenseFen))
                    LabeledContent("食堂消费", value: CardBill.money(bill.canteenFen))
                    LabeledContent("消费天数", value: "\(bill.activeDays) 天")
                    if let rate = report.breakfast?.rate { LabeledContent("早餐率", value: rate.formatted(.percent.precision(.fractionLength(1)))) }
                    if let name = report.window?.top?.windowName { LabeledContent("常去窗口", value: name) }
                }
            }
            if let timetable = report.timetable {
                Section("上课") {
                    LabeledContent("统计学期", value: report.coverage.timetable.semesters.joined(separator: "、"))
                    LabeledContent("课程", value: "\(timetable.courseCount) 门 · \(timetable.sessionCount) 次")
                    LabeledContent("总时长", value: "\(timetable.totalMinutes) 分钟")
                    LabeledContent("早八", value: "\(timetable.earlyEightCount) 次")
                    LabeledContent("周末上课", value: "\(timetable.weekendSessionCount) 次")
                }
            }
            if let exam = report.exam {
                Section("考试") {
                    LabeledContent("考试", value: "\(exam.count) 场")
                    if let seat = exam.luckySeat { LabeledContent("幸运座位", value: seat.seatNum) }
                    if let hardest = exam.hardestDay { LabeledContent("最忙的一天", value: hardest.date) }
                }
            }
            if let attendance = report.attendance {
                Section("打卡") {
                    LabeledContent("考勤率", value: attendance.rate.formatted(.percent.precision(.fractionLength(1))))
                    LabeledContent("正常打卡", value: "\(attendance.normal) 次")
                    if let day = report.activity { LabeledContent("最长连续在校", value: "\(day.longestStreak) 天") }
                }
            }
            if !report.missingSources.isEmpty {
                Section("暂未获取") {
                    ForEach(report.missingSources, id: \.id) { item in
                        if let source = ReportEvent.Source(rawValue: item.id) {
                            Button { open(source) } label: {
                                LabeledContent(item.label, value: progress.stages.first { $0.id == item.id }?.reason ?? item.action)
                            }
                        }
                    }
                    if progress.stages.contains(where: { $0.reason?.contains("登录") == true }) {
                        Button("重新登录") { open(.login) }
                    }
                }
            }
        }
        .accessibilityIdentifier("annual.summary")
    }
}
