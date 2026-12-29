import SwiftUI
import UIKit

struct LockerOpenedOrder: Equatable, Sendable {
    let order: LockerOrder
    let mealCode: String
    let mid: String
}

enum LockerStep: Equatable, Sendable {
    case none
    case needBackup(digits: Int, candidates: [LockerOrder], code: String)
    case choose(candidates: [LockerOrder], code: String)
    case confirmOpen(order: LockerOrder, code: String)
}

@MainActor
final class LockerViewModel: ObservableObject {
    @Published private(set) var loadingConfig = true
    @Published private(set) var enabled = true
    @Published private(set) var multiEnabled = true
    @Published private(set) var cabinets: [LockerCabinet] = []
    @Published private(set) var selection: LockerSelection?
    @Published var code = "" {
        didSet {
            let filtered = String(code.filter { $0.isASCII && $0.isNumber }.prefix(4))
            if code != filtered { code = filtered }
        }
    }
    @Published var backupInput = "" {
        didSet {
            let filtered = String(backupInput.filter { $0.isASCII && $0.isNumber }.prefix(6))
            if backupInput != filtered { backupInput = filtered }
        }
    }
    @Published private(set) var submitStatus = ""
    @Published private(set) var submitError = false
    @Published private(set) var submitting = false
    @Published private(set) var statusText = ""
    @Published private(set) var isError = false
    @Published private(set) var busy = false
    @Published var step: LockerStep = .none
    @Published private(set) var upgradeRequired = false
    @Published private(set) var privacyAccepted = false
    @Published private(set) var identityMode: LockerIdentityMode = .selfMode
    @Published var showPrivacyDialog = false
    @Published private(set) var selfIdConfigured = false
    @Published var selfIdInput = "" {
        didSet {
            let filtered = String(selfIdInput.filter { $0.isASCII && $0.isNumber }.prefix(15))
            if selfIdInput != filtered { selfIdInput = filtered }
            if !selfIdStatus.isEmpty {
                selfIdStatus = ""
                selfIdError = false
            }
        }
    }
    @Published private(set) var selfIdStatus = ""
    @Published private(set) var selfIdError = false
    @Published private(set) var lastOpened: LockerOpenedOrder?
    @Published private(set) var copyHint = ""

    let studentId: String
    let demo: Bool
    private let service: any LockerServiceProtocol
    private var openTask: Task<Void, Never>?
    private var started = false

    init(
        studentId: String,
        demo: Bool = false,
        service: any LockerServiceProtocol = LockerService()
    ) {
        self.studentId = studentId
        self.demo = demo
        self.service = service

        let accepted = service.privacyConsentVersion() >= LockerProtocol.privacyVersion
        let storedMode = service.loadIdentityMode()
        if !accepted && storedMode != .selfMode {
            service.saveIdentityMode(.selfMode)
        }
        privacyAccepted = accepted
        identityMode = accepted ? storedMode : .selfMode

        if demo {
            applyCatalog(Self.demoCatalog, preferSaved: false)
            loadingConfig = false
        } else if let cached = service.cachedCatalog() {
            applyCatalog(cached, preferSaved: true)
            loadingConfig = false
        }
    }

    var catalog: LockerCatalog {
        LockerCatalog(enabled: enabled, multiCabinetEnabled: multiEnabled, cabinets: cabinets)
    }

    var selectionSubtitle: String {
        if upgradeRequired { return Self.upgradeMessage }
        if !enabled { return Self.disabledMessage }
        if cabinets.isEmpty { return loadingConfig ? "正在加载柜机列表" : "暂无柜机，可点击下方扫码反馈" }
        return LockerProtocol.selectionLabel(selection: selection, catalog: catalog)
    }

    func startIfNeeded() async {
        guard !started else { return }
        started = true
        if demo {
            selfIdConfigured = false
            return
        }
        selfIdConfigured = await service.hasSelfServiceId(studentId: studentId)
        if privacyAccepted {
            Task { await service.flushOpenReports() }
        }
        await refresh()
    }

    func refresh() async {
        if demo {
            applyCatalog(Self.demoCatalog, preferSaved: false)
            loadingConfig = false
            return
        }
        loadingConfig = true
        do {
            let fresh = try await service.fetchCatalog()
            applyCatalog(fresh, preferSaved: false)
            loadingConfig = false
        } catch {
            loadingConfig = false
            statusText = cabinets.isEmpty ? "柜机列表获取失败，请检查网络后重试" : "柜机列表更新失败，当前显示缓存列表"
            isError = cabinets.isEmpty
        }
    }

    func selectCabinet(_ sn: String) {
        guard cabinets.contains(where: { $0.sn == sn }) else { return }
        let next = LockerSelection.cabinet(sn)
        selection = next
        if !demo { service.saveSelection(next) }
        openTask?.cancel()
        step = .none
        busy = false
        statusText = ""
        isError = false
        lastOpened = nil
    }

    func selectGroup(_ key: String) {
        guard cabinets.contains(where: { LockerProtocol.siteKey(campus: $0.campus, group: $0.group) == key }) else { return }
        let next = LockerSelection.group(key)
        selection = next
        if !demo { service.saveSelection(next) }
        openTask?.cancel()
        step = .none
        busy = false
        statusText = ""
        isError = false
        lastOpened = nil
    }

    func selectIdentityMode(_ mode: LockerIdentityMode) {
        if mode == .cloud && !privacyAccepted {
            showPrivacyDialog = true
            return
        }
        identityMode = mode
        if !demo { service.saveIdentityMode(mode) }
        showPrivacyDialog = false
        selfIdStatus = ""
        selfIdError = false
        lastOpened = nil
    }

    func acceptPrivacy() {
        privacyAccepted = true
        identityMode = .cloud
        showPrivacyDialog = false
        lastOpened = nil
        if !demo {
            service.acceptPrivacy(version: LockerProtocol.privacyVersion)
            service.saveIdentityMode(.cloud)
            Task { await service.flushOpenReports() }
        }
    }

    func declinePrivacy() {
        identityMode = .selfMode
        showPrivacyDialog = false
        lastOpened = nil
        if !demo { service.saveIdentityMode(.selfMode) }
    }

    func saveSelfId() async {
        let raw = selfIdInput.trimmingCharacters(in: .whitespacesAndNewlines)
        if raw.isEmpty && selfIdConfigured {
            selfIdInput = ""
            selfIdStatus = "已沿用当前保存的取餐号"
            selfIdError = false
            return
        }
        guard LockerProtocol.isValidSelfId(raw) else {
            selfIdStatus = "取餐号应为 15 位数字"
            selfIdError = true
            return
        }
        if demo {
            selfIdConfigured = true
            selfIdInput = ""
            selfIdStatus = "已保存（演示模式）"
            selfIdError = false
            return
        }
        do {
            try await service.saveSelfServiceId(raw, studentId: studentId)
            service.saveIdentityMode(.selfMode)
            identityMode = .selfMode
            selfIdConfigured = true
            selfIdInput = ""
            selfIdStatus = "已保存到本机钥匙串"
            selfIdError = false
            lastOpened = nil
        } catch {
            selfIdStatus = error.localizedDescription
            selfIdError = true
        }
    }

    func copyGuideURL() {
        UIPasteboard.general.string = LockerProtocol.selfIdGuideURL
        copyHint = "已复制网页链接，请在电脑浏览器打开"
    }

    func startOpen() {
        guard !busy else { return }
        if upgradeRequired { fail(Self.upgradeMessage); return }
        if !enabled { fail(Self.disabledMessage); return }
        lastOpened = nil
        guard LockerProtocol.isValidMealCode(code) else {
            fail("请输入 4 位取餐码")
            return
        }
        let targets = LockerProtocol.targetCabinets(selection: selection, catalog: catalog)
        guard !targets.isEmpty else {
            fail("请先选择柜机")
            return
        }
        let mealCode = code
        let groupMode = multiEnabled && isGroupSelection
        if demo {
            let order = Self.demoOrder(cabinet: targets[0])
            step = .confirmOpen(order: order, code: mealCode)
            statusText = ""
            isError = false
            return
        }
        let mode = identityMode
        let account = studentId
        openTask?.cancel()
        openTask = Task { [weak self] in
            guard let self else { return }
            busy = true
            step = .none
            isError = false
            statusText = "正在查询订单…"
            defer { busy = false }
            let serviceId: String
            do {
                serviceId = try await service.fetchServiceId(mode: mode, studentId: account)
            } catch LockerError.upgradeRequired {
                upgradeRequired = true
                fail(Self.upgradeMessage)
                return
            } catch let error as LockerError {
                fail(error.localizedDescription)
                return
            } catch {
                fail("服务暂不可用，请稍后重试")
                return
            }
            guard !Task.isCancelled else { return }
            let results = await service.queryOnCabinets(cabinets: targets, mealCode: mealCode, serviceId: serviceId)
            guard !Task.isCancelled else { return }
            switch LockerProtocol.decideQuery(results: results) {
            case let .confirm(order):
                step = .confirmOpen(order: order, code: mealCode)
                statusText = ""
                isError = false
            case let .needBackup(orders, digits):
                step = .needBackup(digits: digits, candidates: orders, code: mealCode)
                backupInput = ""
                statusText = ""
                isError = false
            case .needPay:
                fail("该订单需支付超期费，请前往小程序处理")
            case let .empty(_, triedCount, _):
                if groupMode {
                    fail("“\(targets.first?.group ?? "")”内的\(triedCount)个柜机均未查询到该笔订单")
                } else {
                    fail("未查询到该取餐码对应的订单")
                }
            }
        }
    }

    func submitBackup() {
        guard case let .needBackup(_, candidates, mealCode) = step, !busy else { return }
        switch LockerProtocol.decideBackup(orders: candidates, backupCode: backupInput) {
        case .none:
            fail("备用取件码错误，请核对后重试")
        case let .confirm(order):
            step = .confirmOpen(order: order, code: mealCode)
            backupInput = ""
            statusText = ""
            isError = false
        case let .choose(matches):
            step = .choose(candidates: matches, code: mealCode)
            statusText = ""
            isError = false
        }
    }

    func pickCandidate(_ order: LockerOrder, code mealCode: String) {
        guard !busy else { return }
        step = .confirmOpen(order: order, code: mealCode)
        backupInput = ""
        statusText = ""
        isError = false
    }

    func confirmOpenDoor() {
        guard case let .confirmOpen(order, mealCode) = step, !busy else { return }
        executeOpen(order: order, mealCode: mealCode, repeatOpen: false, mid: "")
    }

    func repeatOpen() {
        guard let last = lastOpened, !busy else { return }
        if upgradeRequired { fail(Self.upgradeMessage); return }
        if !enabled { fail(Self.disabledMessage); return }
        executeOpen(order: last.order, mealCode: last.mealCode, repeatOpen: true, mid: last.mid)
    }

    func cancelStep() {
        openTask?.cancel()
        step = .none
        busy = false
        backupInput = ""
        statusText = ""
        isError = false
    }

    func onFeedbackScanned(_ raw: String) {
        guard let sn = LockerProtocol.extractFeedbackSn(raw) else {
            submitStatus = "该二维码不属于小煌柜，未提交反馈"
            submitError = true
            return
        }
        guard !submitting else { return }
        if demo {
            submitStatus = "演示模式不提交真实反馈（已识别 \(sn)）"
            submitError = false
            return
        }
        submitting = true
        submitStatus = "正在提交反馈…"
        submitError = false
        Task { [weak self] in
            guard let self else { return }
            let result = await service.submitCabinet(input: sn)
            submitting = false
            switch result {
            case let .success(message):
                submitStatus = message
                submitError = false
                await refresh()
            case let .failure(error):
                submitStatus = error.localizedDescription
                submitError = true
            }
        }
    }

    private func executeOpen(order: LockerOrder, mealCode: String, repeatOpen: Bool, mid: String) {
        if demo {
            step = .none
            code = ""
            backupInput = ""
            let cell = LockerProtocol.cellLabel(for: order)
            statusText = repeatOpen
                ? "再次开门成功（演示）：\(order.cabinetLabel) 格口 \(cell)"
                : "开门成功（演示）：\(order.cabinetLabel) 格口 \(cell)"
            isError = false
            lastOpened = LockerOpenedOrder(order: order, mealCode: mealCode, mid: "DEMO-MID")
            return
        }
        let mode = identityMode
        let account = studentId
        openTask?.cancel()
        openTask = Task { [weak self] in
            guard let self else { return }
            step = .none
            busy = true
            statusText = "正在开门…"
            isError = false
            defer { busy = false }
            let serviceId: String
            do {
                serviceId = try await service.fetchServiceId(mode: mode, studentId: account)
            } catch LockerError.upgradeRequired {
                upgradeRequired = true
                fail(Self.upgradeMessage)
                return
            } catch let error as LockerError {
                fail(error.localizedDescription)
                return
            } catch {
                fail("服务暂不可用，请稍后重试")
                return
            }
            do {
                let outcome = try await service.codeTake(
                    order: order,
                    mealCode: mealCode,
                    serviceId: serviceId,
                    repeatOpen: repeatOpen,
                    mid: mid
                )
                recordOpenAudit(order: order, opened: outcome.isOpen, orderId: outcome.orderId, mid: outcome.mid)
                if outcome.isOpen {
                    await service.reportOpenResult(order: order, mid: outcome.mid, orderId: outcome.orderId, opened: true)
                    let cell = LockerProtocol.cellLabel(for: order)
                    code = ""
                    backupInput = ""
                    statusText = "开门成功：\(order.cabinetLabel) 格口 \(cell)"
                    isError = false
                    lastOpened = LockerOpenedOrder(order: order, mealCode: mealCode, mid: outcome.mid)
                } else {
                    fail(outcome.message.isEmpty ? "开门失败，请稍后重试" : outcome.message)
                }
            } catch {
                fail("网络异常，请先确认格口状态后再重试")
            }
        }
    }

    private func recordOpenAudit(order: LockerOrder, opened: Bool, orderId: String, mid: String) {
        guard identityMode == .cloud, privacyAccepted else { return }
        let trimmed = studentId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !demo else { return }
        let report = LockerProtocol.buildOpenReport(
            studentId: trimmed,
            order: order,
            opened: opened,
            orderId: orderId,
            mid: mid,
            timestampMs: Int64(Date().timeIntervalSince1970 * 1000)
        )
        service.enqueueOpenReport(report)
        Task { await service.flushOpenReports() }
    }

    private func applyCatalog(_ catalog: LockerCatalog, preferSaved: Bool) {
        enabled = catalog.enabled
        multiEnabled = catalog.multiCabinetEnabled
        cabinets = catalog.cabinets
        upgradeRequired = LockerProtocol.requiresUpgrade(minClientVersion: catalog.minClientVersion)
        selection = resolveSelection(in: catalog, preferSaved: preferSaved)
        if upgradeRequired {
            statusText = Self.upgradeMessage
            isError = true
        } else if !catalog.enabled {
            statusText = Self.disabledMessage
            isError = true
        }
    }

    private func resolveSelection(in catalog: LockerCatalog, preferSaved: Bool) -> LockerSelection? {
        func valid(_ sel: LockerSelection?) -> LockerSelection? {
            switch sel {
            case let .group(key) where catalog.multiCabinetEnabled:
                return catalog.cabinets.contains { LockerProtocol.siteKey(campus: $0.campus, group: $0.group) == key } ? sel : nil
            case let .cabinet(sn):
                return catalog.cabinets.contains { $0.sn == sn } ? sel : nil
            default:
                return nil
            }
        }
        if !preferSaved, let current = valid(selection) {
            return current
        }
        if let saved = valid(demo ? nil : service.loadSelection()) {
            return saved
        }
        if let current = valid(selection) {
            return current
        }
        return LockerProtocol.defaultSelection(catalog: catalog)
    }

    private var isGroupSelection: Bool {
        if case .group = selection { return true }
        return false
    }

    private func fail(_ message: String) {
        busy = false
        statusText = message
        isError = true
    }

    static let upgradeMessage = "请升级到最新版本后使用"
    static let disabledMessage = "外卖取餐服务暂停使用"

    static let demoCatalog = LockerCatalog(
        enabled: true,
        multiCabinetEnabled: true,
        cabinets: [
            LockerCabinet(sn: "DEMO00000001", deviceGroupSn: "DEMO00000001", name: "榴园1号", group: "榴园", campus: "磬苑", cabinetNo: "1"),
            LockerCabinet(sn: "DEMO00000002", deviceGroupSn: "DEMO00000002", name: "榴园2号", group: "榴园", campus: "磬苑", cabinetNo: "2"),
            LockerCabinet(sn: "DEMO00000003", deviceGroupSn: "DEMO00000003", name: "枣园", group: "枣园", campus: "磬苑"),
            LockerCabinet(sn: "DEMO00000004", deviceGroupSn: "DEMO00000004", name: "东门取餐柜", group: "东门", campus: "龙河")
        ]
    )

    static func demoOrder(cabinet: LockerCabinet) -> LockerOrder {
        LockerOrder(
            cabinetSn: cabinet.sn,
            cabinetGroupSn: cabinet.deviceGroupSn,
            cabinetLabel: cabinet.name,
            backupDigits: cabinet.setThreeDigit,
            showCellSnType: cabinet.showCellSnType,
            deviceBoxId: "1001",
            deviceOrderId: "9000000000001",
            cellSn: "A12",
            deviceName: cabinet.name,
            boxCode: "A12",
            userMobile: "13800001234",
            mustBackup: false,
            needPay: false
        )
    }
}

struct LockerView: View {
    @StateObject private var model: LockerViewModel
    @State private var privacyTicked = false
    @State private var showsFeedbackScanner = false

    init(appModel: AppModel) {
        let userID: String
        if case let .authenticated(user) = appModel.sessionState { userID = user.studentID }
        else { userID = "" }
        _model = StateObject(
            wrappedValue: LockerViewModel(
                studentId: userID,
                demo: AppRuntime.isDemoSession || appModel.isGraduatePreview,
                service: LockerService(defaults: AppRuntime.sessionDefaults)
            )
        )
    }

    var body: some View {
        ComponentForm {
            Section("取餐身份") {
                Picker("取餐身份", selection: Binding(
                    get: { model.identityMode },
                    set: { model.selectIdentityMode($0) }
                )) {
                    ForEach(LockerIdentityMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("locker.identity")

                if model.identityMode == .selfMode {
                    TextField(
                        model.selfIdConfigured ? "已保存，留空以沿用当前身份" : "请输入 15 位取餐号",
                        text: $model.selfIdInput
                    )
                    .keyboardType(.numberPad)
                    .accessibilityIdentifier("locker.self-id")

                    Button("保存") {
                        Task { await model.saveSelfId() }
                    }
                    .frame(maxWidth: .infinity)
                    .accessibilityIdentifier("locker.self-id-save")

                    if !model.selfIdStatus.isEmpty {
                        Text(model.selfIdStatus)
                            .font(.caption)
                            .foregroundStyle(model.selfIdError ? .red : .secondary)
                    }

                    HStack(spacing: 4) {
                        Spacer()
                        Text("PC 访问")
                        Button("网页链接") { model.copyGuideURL() }
                            .underline()
                        Text("获取工具")
                        Spacer()
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)

                    if !model.copyHint.isEmpty {
                        Text(model.copyHint)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .center)
                    }
                }
            }

            Section {
                NavigationLink {
                    LockerSelectView(model: model)
                } label: {
                    HStack {
                        Text("选择柜机")
                        Spacer()
                        Text(model.selectionSubtitle)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .accessibilityIdentifier("locker.cabinet")
            }

            Section {
                TextField("请输入 4 位取餐码", text: $model.code)
                    .keyboardType(.numberPad)
                    .disabled(model.busy || !model.enabled || model.upgradeRequired)
                    .accessibilityIdentifier("locker.code")

                Button {
                    model.startOpen()
                } label: {
                    HStack {
                        Spacer()
                        if model.busy { ProgressView().controlSize(.small) }
                        Text(model.busy ? "请稍候" : "查询并取餐")
                        Spacer()
                    }
                }
                .disabled(model.busy || !model.enabled || model.upgradeRequired || model.cabinets.isEmpty || model.code.count != 4)
                .accessibilityIdentifier("locker.submit")
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    if model.identityMode == .cloud {
                        Text("本次代开会记入你的学号流水（仅用于争议追溯与安全审计，保存 30 天）")
                    }
                    if !model.statusText.isEmpty {
                        HStack(spacing: 6) {
                            Text(model.statusText)
                                .foregroundStyle(model.isError ? .red : .primary)
                            if model.lastOpened != nil && !model.busy {
                                Button("再次开门") { model.repeatOpen() }
                                    .underline()
                                    .accessibilityIdentifier("locker.repeat-open")
                            }
                        }
                    }
                }
            }

            Section {
                Button {
                    showsFeedbackScanner = true
                } label: {
                    Label(model.submitting ? "正在提交反馈…" : "没有需要的柜机？扫码反馈", systemImage: "qrcode.viewfinder")
                }
                .disabled(model.submitting)
                .accessibilityIdentifier("locker.feedback")
            } footer: {
                if !model.submitStatus.isEmpty {
                    Text(model.submitStatus)
                        .foregroundStyle(model.submitError ? .red : .secondary)
                }
            }
        }
        .navigationTitle("外卖取餐")
        .accessibilityIdentifier("locker.screen")
        .task { await model.startIfNeeded() }
        .refreshable { await model.refresh() }
        .sheet(isPresented: $model.showPrivacyDialog) {
            privacySheet
        }
        .sheet(isPresented: $showsFeedbackScanner) {
            LockerFeedbackScanSheet { raw in
                showsFeedbackScanner = false
                model.onFeedbackScanned(raw)
            }
        }
        .sheet(isPresented: isStepActive) {
            stepSheet
        }
    }

    private var isStepActive: Binding<Bool> {
        Binding(
            get: { model.step != .none },
            set: { if !$0 { model.cancelStep() } }
        )
    }

    private var privacySheet: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("""
安大通免扫码取餐采用云端代开逻辑。为了在发生错拿、失窃等争议时能够追溯，云端代开模式下您每次开柜都会向安大通服务器发送学号、柜机编号、格口、开门时间与开门结果。这些记录仅用于争议追溯与安全审计，在云端保存 30 天后自动删除。详情请见软件完整隐私政策。

若您有隐私顾虑，请选择「自己填写」取餐身份。您可以按指引自行在 PC 端获取自己的小煌柜身份字段。该模式下，请求将直接发往小煌柜服务器，不再经过安大通中转。
""")
                    .font(.body)
                    .foregroundStyle(.secondary)

                    Toggle(isOn: $privacyTicked) {
                        Text("我已阅读并同意《外卖取餐隐私说明》")
                            .font(.subheadline)
                    }
                    .accessibilityIdentifier("locker.privacy-toggle")

                    Button("同意并使用云端代开") {
                        privacyTicked = false
                        model.acceptPrivacy()
                    }
                    .buttonStyle(.borderedProminent)
                    .frame(maxWidth: .infinity)
                    .disabled(!privacyTicked)
                    .accessibilityIdentifier("locker.privacy-accept")

                    Button("仅使用自己填写") {
                        privacyTicked = false
                        model.declinePrivacy()
                    }
                    .buttonStyle(.bordered)
                    .frame(maxWidth: .infinity)
                }
                .padding()
            }
            .navigationTitle("外卖取餐隐私说明")
            .navigationBarTitleDisplayMode(.inline)
            .interactiveDismissDisabled()
        }
        .presentationDetents([.medium, .large])
    }

    @ViewBuilder
    private var stepSheet: some View {
        NavigationStack {
            switch model.step {
            case .none:
                EmptyView()
            case let .needBackup(digits, _, _):
                ComponentForm {
                    Section {
                        TextField("请输入 \(digits) 位备用取件码", text: $model.backupInput)
                            .keyboardType(.numberPad)
                        Button("校验") { model.submitBackup() }
                            .disabled(model.busy || model.backupInput.count < 2)
                    } header: {
                        Text("该取餐码对应多笔订单，请输入手机号前 \(digits) 位备用取件码")
                    }
                    if model.isError && !model.statusText.isEmpty {
                        Section {
                            Text(model.statusText).foregroundStyle(.red)
                        }
                    }
                }
                .navigationTitle("输入备用取件码")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("取消") { model.cancelStep() }
                    }
                }
            case let .choose(candidates, mealCode):
                ComponentList {
                    Section("该取餐码对应多个格口，请选择要开启的格口") {
                        ForEach(candidates) { order in
                            Button {
                                model.pickCandidate(order, code: mealCode)
                            } label: {
                                HStack {
                                    Text("\(order.cabinetLabel)  格口 \(LockerProtocol.cellLabel(for: order))")
                                    Spacer()
                                    Text("选择").foregroundStyle(.tint)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .navigationTitle("选择格口")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("取消") { model.cancelStep() }
                    }
                }
            case let .confirmOpen(order, _):
                ComponentForm {
                    Section {
                        LabeledContent("柜机", value: order.cabinetLabel)
                        LabeledContent("格口", value: LockerProtocol.cellLabel(for: order))
                    }
                    Section {
                        Button("确认开门") { model.confirmOpenDoor() }
                            .frame(maxWidth: .infinity)
                            .accessibilityIdentifier("locker.confirm-open")
                    }
                }
                .navigationTitle("确认开门")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("取消") { model.cancelStep() }
                    }
                }
            }
        }
        .presentationDetents([.medium])
    }
}
