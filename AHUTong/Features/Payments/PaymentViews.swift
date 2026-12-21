import SwiftUI
import UIKit

struct CardRechargeView: View {
    @Environment(\.openURL) private var openURL
    @AppStorage private var prefersCMB: Bool
    @StateObject private var coordinator: PaymentCoordinator
    @StateObject private var accountModel: CardRechargeAccountViewModel
    @State private var amount = ""
    @State private var selectedMethod: PaymentMethod?
    @State private var confirmation: Confirmation?
    @State private var submitting = false

    private enum Confirmation {
        case recharge(PaymentRequest)
        case resume(PendingPayment)
        case alipay
    }

    @State private var validationMessage: String?
    private let appModel: AppModel
    private let ownerID: String
    private let demo: Bool

    init(
        appModel: AppModel,
        gateway: (any PaymentGateway)? = nil,
        accountDataSource: (any CardRechargeAccountDataSource)? = nil
    ) {
        self.appModel = appModel
        let isDemo = AppRuntime.isDemoSession
        demo = isDemo
        let resolved = gateway ?? PaymentGatewayFactory.make(
            demo: isDemo,
            production: YCardProductionPaymentGateway(
                campusAPI: appModel.campusAPI
            )
        )
        let resolvedAccountDataSource: any CardRechargeAccountDataSource
        if let accountDataSource {
            resolvedAccountDataSource = accountDataSource
        } else if isDemo {
            resolvedAccountDataSource = DemoCardRechargeAccountDataSource()
        } else {
            resolvedAccountDataSource = OfficialCardRechargeAccountDataSource(
                campusAPI: appModel.campusAPI
            )
        }
        let userID = if case let .authenticated(user) = appModel.sessionState { user.studentID } else { "demo" }
        let preferenceUserID = if case let .authenticated(user) = appModel.sessionState {
            user.studentID
        } else {
            "guest"
        }
        ownerID = userID
        _prefersCMB = AppStorage(
            wrappedValue: false,
            AccountPreferenceKey.make(
                "payment.cmb-card-recharge-preferred",
                userID: preferenceUserID
            )
        )
        _coordinator = StateObject(wrappedValue: PaymentCoordinator(feature: .cardRecharge, gateway: resolved, userID: userID))
        _accountModel = StateObject(
            wrappedValue: CardRechargeAccountViewModel(
                dataSource: resolvedAccountDataSource
            )
        )
    }

    var body: some View {
        AndroidScreen {
            ScrollView {
                VStack(spacing: 24) {
                    AndroidHeader(title: "校园卡充值", large: true)
                        .accessibilityIdentifier("payment.card.screen")
                    accountCard
                    AndroidCard(radius: 16) {
                        HStack {
                            Text("充值方式").font(.headline)
                            Spacer()
                            Picker("充值方式", selection: Binding(
                                get: { method }, set: { selectedMethod = $0 }
                            )) {
                                ForEach([PaymentMethod.bankCard, .chinaMerchantsBank, .alipay], id: \.self) { option in
                                    Text(option.displayName).tag(option)
                                }
                            }
                            .labelsHidden()
                            .pickerStyle(.menu)
                            .accessibilityIdentifier("payment.card.method")
                        }
                        .padding(16)
                    }
                    .padding(.horizontal, 16)
                    .disabled(coordinator.phase != .idle || submitting)
                    if canReviewBill, sameAccount, let pending = coordinator.pendingPayment {
                        AndroidCard(radius: 16) {
                            VStack(alignment: .leading, spacing: 10) {
                                Text("请先核对这笔充值，暂勿重复支付。")
                                if let orderID = pending.orderID {
                                    LabeledContent("订单号", value: orderID)
                                        .textSelection(.enabled)
                                        .foregroundStyle(.secondary)
                                }
                                NavigationLink("查看校园卡账单") { CardBillingView(appModel: appModel) }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(16)
                        }
                        .padding(.horizontal, 16)
                    } else if method != .alipay {
                        PaymentAmountCard(title: "充值金额", amount: $amount, identifier: "payment.card.amount")
                            .disabled(coordinator.phase != .idle || submitting)
                    }
                    if case .succeeded = coordinator.phase, method == .chinaMerchantsBank {
                        Text("请刷卡将过渡余额转入校园卡。")
                            .font(.subheadline)
                            .accessibilityIdentifier("payment.card.cmb-transfer")
                    }
                    PaymentStateButton(
                        phase: coordinator.phase, identifier: "payment.card.state", fullWidth: true,
                        confirmTitle: method == .alipay ? "前往支付宝" : "确认充值"
                    ) {
                        review()
                    } continueConfirmation: {
                        if let pending = coordinator.pendingPayment, pending.stage == .orderCreated {
                            confirmation = .resume(pending)
                        } else {
                            coordinator.reset()
                        }
                    } reconcile: {
                        Task { if sameAccount { await coordinator.resumeExternalReturn() } }
                    } reset: {
                        coordinator.reset()
                    }
                    .disabled(submitting)
                }
                .padding(.bottom, 48)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .paymentKeyboardDismissal()
        .task {
            guard sameAccount else { return }
            if let pending = coordinator.pendingPayment { selectedMethod = pending.method }
            await coordinator.resumePendingOrder()
            if case .succeeded = coordinator.phase { return }
            await accountModel.load()
        }
        .onOpenURL { url in
            guard sameAccount, url.scheme == "ahutong", url.host == "payment-return" else { return }
            Task { await coordinator.resumeExternalReturn() }
        }
        .onChange(of: coordinator.phase) { _, phase in
            if case .succeeded = phase {
                amount = ""
                Task { await accountModel.load() }
            }
        }
        .alert("确认支付", isPresented: Binding(
            get: { confirmation != nil }, set: { if !$0 { confirmation = nil } }
        ), presenting: confirmation) { choice in
            Button("取消", role: .cancel) {}
            Button(method == .alipay ? "打开支付宝" : "确认支付") { submit(choice) }
        } message: { choice in
            switch choice {
            case .alipay:
                Text("将打开支付宝校园卡小程序。请在小程序中核对账户和金额并确认支付。")
            case let .recharge(request):
                Text("充值账户　\(request.accountLabel)（学号尾号 \(ownerID.suffix(4))）\n充值方式　\(request.method.displayName)\n充值金额　¥\(request.amount.text)\n确认后将从绑定的银行卡扣款。")
            case let .resume(pending):
                Text("继续使用\(pending.method.displayName)支付原订单 \(pending.orderID ?? "")。请先核对原订单金额，确认尚未扣款。")
            }
        }
        .alert("无法继续", isPresented: Binding(
            get: { validationMessage != nil },
            set: { if !$0 { validationMessage = nil } }
        )) {
            Button("知道了", role: .cancel) { validationMessage = nil }
        } message: { Text(validationMessage ?? "") }
    }

    private var accountCard: some View {
        AndroidCard(radius: 16) {
            VStack(spacing: 0) {
                switch accountModel.state {
                case .loading:
                    HStack(spacing: 12) {
                        ProgressView()
                        Text("正在查询校园卡账户…")
                            .foregroundStyle(.secondary)
                        Spacer()
                    }
                    .padding(16)
                    .accessibilityIdentifier("payment.card.account-loading")
                case let .ready(account):
                    PaymentValueRow(
                        title: "校园卡账户",
                        value: account.displayName.ifEmpty("--")
                    )
                    PaymentValueRow(
                        title: "账户余额",
                        value: "￥\(account.balance.currencyText)",
                        animatesNumbers: true
                    )
                case .empty:
                    PaymentReadOnlyStateRow(
                        title: "未查询到校园卡账户",
                        retryIdentifier: "payment.card.account-retry"
                    ) {
                        Task { await accountModel.load() }
                    }
                case let .failed(message):
                    PaymentReadOnlyStateRow(
                        title: message,
                        retryIdentifier: "payment.card.account-retry"
                    ) {
                        Task { await accountModel.load() }
                    }
                }
            }
        }
        .padding(.horizontal, 16)
        .accessibilityIdentifier("payment.card.account")
    }

    private var method: PaymentMethod {
        selectedMethod ?? (prefersCMB ? .chinaMerchantsBank : .bankCard)
    }

    private var canReviewBill: Bool {
        switch coordinator.phase {
        case .creationUnknown, .unknown: true
        default: false
        }
    }

    private var sameAccount: Bool {
        if demo { return true }
        guard case let .authenticated(user) = appModel.sessionState else { return false }
        return user.studentID == ownerID
    }

    private func review() {
        guard coordinator.phase == .idle, !submitting else { return }
        guard sameAccount else {
            validationMessage = "登录账号已切换，请重新打开校园卡充值。"
            return
        }
        if method == .alipay {
            confirmation = .alipay
            return
        }
        do {
            let account = try accountModel.requireReadyAccount()
            confirmation = .recharge(try PaymentRequest(
                feature: .cardRecharge, method: method, amount: PaymentAmount(amount),
                accountID: account.id, accountLabel: account.displayName,
                context: demo ? .demo : .card(cardType: account.type)
            ))
        } catch {
            validationMessage = error.localizedDescription
        }
    }

    private func submit(_ choice: Confirmation) {
        guard !submitting, !coordinator.phase.isBusy else { return }
        guard sameAccount else {
            validationMessage = "登录账号已切换，请重新打开校园卡充值。"
            return
        }
        submitting = true
        Task { @MainActor in
            defer { submitting = false }
            guard sameAccount else { return }
            switch choice {
            case .alipay:
                guard coordinator.phase == .idle else { return }
                if demo { validationMessage = "演示模式不会打开支付宝。" }
                else { openAlipayCampusCard() }
            case let .recharge(request):
                guard coordinator.phase == .idle,
                      request.method == method,
                      let account = try? accountModel.requireReadyAccount(),
                      account.id == request.accountID,
                      (demo || request.context == .card(cardType: account.type)) else {
                    validationMessage = "充值信息已变化，请重新确认。"
                    return
                }
                await coordinator.submit(request)
            case let .resume(pending):
                await coordinator.continuePendingOrder(expected: pending)
            }
        }
    }

    private func openAlipayCampusCard() {
        guard AlipayCampusCardHandoff.isAllowed(
            AlipayCampusCardHandoff.appURL
        ) else {
            validationMessage = "支付宝校园卡入口校验失败"
            return
        }
        if UIApplication.shared.canOpenURL(AlipayCampusCardHandoff.appURL) {
            openURL(AlipayCampusCardHandoff.appURL)
        } else if AlipayCampusCardHandoff.isAllowed(
            AlipayCampusCardHandoff.fallbackURL
        ) {
            openURL(AlipayCampusCardHandoff.fallbackURL)
        } else {
            validationMessage = "支付宝校园卡入口暂不可用"
        }
    }
}

struct BathroomPaymentView: View {
    @StateObject private var coordinator: PaymentCoordinator
    @StateObject private var accountModel: BathroomAccountViewModel
    @State private var selectedName = "竹园/龙河"
    @State private var phone = ""
    @State private var amount = ""
    @State private var passwordEntry = CampusPaymentPasswordEntry()
    @State private var showsPasswordDialog = false
    @State private var validationMessage: String?
    private let demo: Bool

    init(
        appModel: AppModel,
        gateway: (any PaymentGateway)? = nil,
        accountDataSource: (any BathroomAccountDataSource)? = nil
    ) {
        let isDemo = AppRuntime.isDemoSession
        demo = isDemo
        let userID = if case let .authenticated(user) = appModel.sessionState { user.studentID } else { "demo" }
        let resolvedAccountDataSource: any BathroomAccountDataSource
        if let accountDataSource {
            resolvedAccountDataSource = accountDataSource
        } else if isDemo {
            resolvedAccountDataSource = DemoBathroomAccountDataSource()
        } else {
            resolvedAccountDataSource = OfficialBathroomAccountDataSource(
                campusAPI: appModel.campusAPI
            )
        }
        _coordinator = StateObject(wrappedValue: PaymentCoordinator(
            feature: .bathroom,
            gateway: gateway ?? PaymentGatewayFactory.make(
                demo: isDemo,
                production: YCardProductionPaymentGateway(
                    campusAPI: appModel.campusAPI
                )
            ),
            userID: userID
        ))
        _accountModel = StateObject(
            wrappedValue: BathroomAccountViewModel(
                dataSource: resolvedAccountDataSource
            )
        )
    }

    var body: some View {
        AndroidScreen {
            ScrollView {
                VStack(spacing: 24) {
                    lookupCard
                    PaymentAmountCard(title: "缴费金额", amount: $amount, identifier: "payment.bathroom.amount")
                    PaymentStateButton(phase: coordinator.phase, identifier: "payment.bathroom.state") {
                        validateAndShowPassword()
                    } continueConfirmation: {
                        showsPasswordDialog = true
                    } reconcile: {
                        Task { await coordinator.resumePendingOrder() }
                    } reset: { resetOrContinueConfirmation() }
                }
                .padding(.bottom, 48)
            }
            .scrollDismissesKeyboard(.interactively)
            .accessibilityIdentifier("payment.bathroom.screen")

            if showsPasswordDialog {
                passwordDialog(title: "请输入校园卡密码", identifier: "payment.bathroom.password-dialog") {
                    submit()
                }
            }
        }
        .navigationTitle("浴室缴费")
        .toolbar(.visible, for: .navigationBar)
        .task {
            await coordinator.resumePendingOrder()
        }
        .onChange(of: coordinator.phase) { _, phase in
            guard case .succeeded = phase else { return }
            lookup()
        }
        .onDisappear {
            passwordEntry.reset()
            showsPasswordDialog = false
        }
        .paymentValidationAlert($validationMessage)
        .paymentKeyboardDismissal()
    }

    private var lookupCard: some View {
        AndroidCard(radius: 16) {
            VStack(spacing: 0) {
                HStack {
                    Text("选择浴室").font(.headline)
                    Spacer()
                    Menu {
                        Button("竹园/龙河") {
                            selectedName = "竹园/龙河"
                            lookup()
                        }
                        Button("桔园/蕙园") {
                            selectedName = "桔园/蕙园"
                            lookup()
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text(selectedName)
                            Image(systemName: "arrowtriangle.down.fill").font(.caption2)
                        }
                    }
                    .accessibilityIdentifier("payment.bathroom.selector")
                }
                .padding(16)

                HStack {
                    Text("手机号").font(.headline)
                    Spacer()
                    TextField("请输入手机号", text: $phone)
                        .keyboardType(.phonePad)
                        .multilineTextAlignment(.center)
                        .frame(width: 168)
                        .onSubmit { lookup() }
                        .onChange(of: phone) { _, value in
                            let normalized = String(
                                YCardReadOnlyContract.normalizedPhone(value)
                                    .prefix(11)
                            )
                            if normalized != value {
                                phone = normalized
                                return
                            }
                            if normalized.count == 11 {
                                lookup()
                            } else {
                                accountModel.reset()
                            }
                        }
                        .accessibilityIdentifier("payment.bathroom.phone")
                }
                .padding(16)
                PaymentValueRow(title: "信息", value: bathroomInformation)
                if case .loading = accountModel.state {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("正在查询浴室账户…")
                            .foregroundStyle(.secondary)
                        Spacer()
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 16)
                    .accessibilityIdentifier(
                        "payment.bathroom.account-loading"
                    )
                } else if shouldOfferBathroomRetry {
                    Button("重新查询") {
                        lookup()
                    }
                    .componentButton()
                    .padding(.horizontal, 16)
                    .padding(.bottom, 16)
                    .accessibilityIdentifier(
                        "payment.bathroom.account-retry"
                    )
                }
            }
        }
        .padding(.horizontal, 16)
    }

    private var bathroomInformation: String {
        switch accountModel.state {
        case .idle, .loading:
            return ""
        case let .ready(account):
            return "\(account.phone)\n现金金额：\(account.cashBalance.compactText)元\n赠送金额：\(account.giftBalance.compactText)元"
        case let .empty(message), let .failed(message):
            return message
        }
    }

    private var shouldOfferBathroomRetry: Bool {
        switch accountModel.state {
        case .empty, .failed:
            phone.count == 11
        default:
            false
        }
    }

    private func lookup() {
        guard phone.count == 11 else {
            accountModel.reset()
            return
        }
        Task {
            await accountModel.lookup(
                bathroomName: selectedName,
                phone: phone
            )
        }
    }

    private func resetOrContinueConfirmation() {
        coordinator.reset()
        if case .awaitingConfirmation = coordinator.phase {
            showsPasswordDialog = true
        }
    }

    private func validateAndShowPassword() {
        do {
            guard accountModel.account != nil else {
                throw PaymentValidationError.missingAccount
            }
            _ = try PaymentAmount(amount)
            showsPasswordDialog = true
        } catch { validationMessage = error.localizedDescription }
    }

    private func submit() {
        guard passwordEntry.validate() else { return }
        if case .awaitingConfirmation = coordinator.phase {
            do {
                let authorization = try TransientPaymentAuthorization(
                    digits: passwordEntry.value
                )
                passwordEntry.reset()
                showsPasswordDialog = false
                Task {
                    await coordinator.continuePendingOrder(
                        authorization: authorization
                    )
                }
            } catch {
                passwordEntry.reset()
                showsPasswordDialog = false
                validationMessage = error.localizedDescription
            }
            return
        }
        guard let account = accountModel.account else { return }
        do {
            let context: PaymentTransactionContext
            if demo {
                context = .demo
            } else {
                guard let data = accountModel.thirdPartyJSON,
                      let thirdPartyJSON = String(data: data, encoding: .utf8) else {
                    throw PaymentValidationError.invalidTransactionContext
                }
                let feeItemID = selectedName == "竹园/龙河" ? "409" : "430"
                context = .bathroom(
                    feeItemID: feeItemID,
                    thirdPartyJSON: thirdPartyJSON
                )
            }
            let request = try PaymentRequest(
                feature: .bathroom,
                method: .campusAccount,
                amount: PaymentAmount(amount),
                accountID: account.id,
                accountLabel: account.name,
                context: context
            )
            let authorization = try TransientPaymentAuthorization(
                digits: passwordEntry.value
            )
            passwordEntry.reset()
            showsPasswordDialog = false
            Task {
                await coordinator.submit(
                    request,
                    authorization: authorization
                )
            }
        } catch {
            passwordEntry.reset()
            showsPasswordDialog = false
            validationMessage = error.localizedDescription
        }
    }

    private func passwordDialog(title: String, identifier: String, submit: @escaping () -> Void) -> some View {
        AndroidPaymentDialog(title: title, identifier: identifier) {
            SecureField(
                "密码（6 位数字）",
                text: Binding(
                    get: { passwordEntry.value },
                    set: { passwordEntry.update($0) }
                )
            )
                .accessibilityIdentifier("payment.bathroom.password")
                .keyboardType(.numberPad)
                .textFieldStyle(.roundedBorder)
            if let inlineError = passwordEntry.inlineError {
                Text(inlineError)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .accessibilityIdentifier("payment.bathroom.password-error")
            }
        } actions: {
            Button("确认", action: submit)
                .accessibilityIdentifier("payment.bathroom.confirm")
            Button("取消", role: .cancel) {
                passwordEntry.reset()
                showsPasswordDialog = false
            }
        }
    }

}

struct ElectricityPaymentView: View {
    @StateObject private var coordinator: PaymentCoordinator
    @StateObject private var chargeHistory: ElectricityChargeHistoryModel
    @StateObject private var accountModel: ElectricityAccountViewModel
    @State private var amount = ""
    @State private var showsPresets = false
    @State private var editingLocation = false
    @State private var passwordEntry = CampusPaymentPasswordEntry()
    @State private var showsPasswordDialog = false
    @State private var showsChargeHistoryReset = false
    @State private var validationMessage: String?
    private let demo: Bool

    init(
        appModel: AppModel,
        gateway: (any PaymentGateway)? = nil,
        accountDataSource: (any ElectricityAccountDataSource)? = nil
    ) {
        let isDemo = AppRuntime.isDemoSession
        demo = isDemo
        let userID = if case let .authenticated(user) = appModel.sessionState { user.studentID } else { "demo" }
        let resolvedAccountDataSource: any ElectricityAccountDataSource
        if let accountDataSource {
            resolvedAccountDataSource = accountDataSource
        } else if isDemo {
            resolvedAccountDataSource = DemoElectricityAccountDataSource()
        } else {
            resolvedAccountDataSource =
                OfficialElectricityAccountDataSource(
                    campusAPI: appModel.campusAPI
                )
        }
        _coordinator = StateObject(wrappedValue: PaymentCoordinator(
            feature: .electricity,
            gateway: gateway ?? PaymentGatewayFactory.make(
                demo: isDemo,
                production: YCardProductionPaymentGateway(
                    campusAPI: appModel.campusAPI
                )
            ),
            userID: userID
        ))
        _chargeHistory = StateObject(
            wrappedValue: ElectricityChargeHistoryModel(userID: userID)
        )
        _accountModel = StateObject(
            wrappedValue: ElectricityAccountViewModel(
                dataSource: resolvedAccountDataSource,
                presetStore: ElectricityRoomPresetStore(userID: userID)
            )
        )
    }

    var body: some View {
        AndroidScreen {
            ScrollView {
                VStack(spacing: 24) {
                    locationCard
                    if let feedback = chargeHistory.feedback {
                        Text(feedback)
                            .font(.caption)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)
                            .frame(maxWidth: .infinity)
                            .background(.regularMaterial, in: Capsule())
                            .padding(.horizontal, 24)
                            .accessibilityIdentifier(
                                "payment.electricity.charge-history-message"
                            )
                            .transition(.opacity.combined(with: .move(edge: .top)))
                    }
                    PaymentAmountCard(title: "缴费金额", amount: $amount, identifier: "payment.electricity.amount")
                    PaymentStateButton(phase: coordinator.phase, identifier: "payment.electricity.state") {
                        validateAndShowPassword()
                    } continueConfirmation: {
                        showsPasswordDialog = true
                    } reconcile: {
                        Task { await coordinator.resumePendingOrder() }
                    } reset: { resetOrContinueConfirmation() }
                }
                .padding(.bottom, 48)
            }
            .scrollDismissesKeyboard(.interactively)
            .accessibilityIdentifier("payment.electricity.screen")

            if showsPasswordDialog {
                AndroidPaymentDialog(
                    title: "请输入校园卡密码",
                    identifier: "payment.electricity.password-dialog"
                ) {
                    if coordinator.phase == .idle, let room = accountModel.selectedRoom {
                        Text(room.label)
                            .font(.subheadline)
                            .fixedSize(horizontal: false, vertical: true)
                        Text("缴费金额　¥\(amount)").font(.headline)
                    }
                    SecureField(
                        "密码（6 位数字）",
                        text: Binding(
                            get: { passwordEntry.value },
                            set: { passwordEntry.update($0) }
                        )
                    )
                        .accessibilityIdentifier("payment.electricity.password")
                        .keyboardType(.numberPad)
                        .textFieldStyle(.roundedBorder)
                    if let inlineError = passwordEntry.inlineError {
                        Text(inlineError)
                            .font(.caption)
                            .foregroundStyle(.red)
                            .accessibilityIdentifier("payment.electricity.password-error")
                    }
                } actions: {
                    Button("确认") { submit() }
                        .accessibilityIdentifier("payment.electricity.confirm")
                    Button("取消", role: .cancel) {
                        passwordEntry.reset()
                        showsPasswordDialog = false
                    }
                }
            }
        }
        .navigationTitle("电控缴费")
        .toolbar(.visible, for: .navigationBar)
        .toolbar {
            if !accountModel.presets.isEmpty {
                ToolActionToolbar {
                    Button("预设房间", systemImage: "clock.arrow.circlepath") { showsPresets = true }
                        .accessibilityIdentifier("payment.electricity.presets")
                        .disabled(selectionLocked || accountModel.isLoading)
                }
            }
        }
        .sheet(isPresented: $showsPresets) { presetSheet }
        .task {
            await coordinator.resumePendingOrder()
            await accountModel.load(restoreLast: coordinator.phase == .idle)
        }
        .onChange(of: accountModel.currentPreset) { previous, _ in
            guard previous != nil else { return }
            amount = ""
            passwordEntry.reset()
            switch coordinator.phase {
            case .succeeded, .failed, .cancelled: coordinator.reset()
            default: break
            }
        }
        .onDisappear {
            passwordEntry.reset()
            showsPasswordDialog = false
            Task { await accountModel.clearCredentials() }
        }
        .onChange(of: coordinator.phase) { _, phase in
            guard case .succeeded = phase else { return }
            accountModel.retry()
        }
        .alert("确认操作", isPresented: $showsChargeHistoryReset) {
            Button("确认", role: .destructive) {
                withAnimation { chargeHistory.clear() }
                scheduleFeedbackDismissal()
            }
            .accessibilityIdentifier("payment.electricity.charge-history-reset-confirm")
            Button("取消", role: .cancel) { }
        } message: {
            Text("您确定要将累计充值金额清零吗？此操作不可撤销。")
        }
        .paymentValidationAlert($validationMessage)
        .paymentKeyboardDismissal()
    }

    private var selectionLocked: Bool {
        switch coordinator.phase {
        case .idle, .succeeded, .failed, .cancelled: showsPasswordDialog
        default: true
        }
    }

    private var presetSheet: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(accountModel.presets) { preset in
                        Button {
                            showsPresets = false
                            editingLocation = false
                            accountModel.usePreset(preset)
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(preset.room.name).font(.headline)
                                    Text(preset.location).font(.subheadline).foregroundStyle(.secondary)
                                }
                                Spacer()
                                if accountModel.selectedRoom != nil, preset == accountModel.currentPreset {
                                    Image(systemName: "checkmark").foregroundStyle(.tint)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    .onDelete { offsets in
                        let rooms = accountModel.presets
                        for index in offsets { accountModel.removePreset(rooms[index]) }
                        if accountModel.presets.isEmpty { showsPresets = false }
                    }
                } footer: {
                    Text("查询成功后自动保存最近使用的 12 个房间，仅保存在本机。")
                }
            }
            .navigationTitle("预设房间")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { EditButton() }
                ToolbarItem(placement: .confirmationAction) { Button("关闭") { showsPresets = false } }
            }
        }
        .componentSheet()
    }

    @ViewBuilder private var roomDirectory: some View {
        if !demo {
            Picker("电控入口", selection: Binding(get: { accountModel.controller }, set: { value in
                editingLocation = true
                accountModel.selectController(value)
            })) {
                ForEach(ElectricityController.allCases, id: \.self) { item in
                    Text(item.title).tag(item)
                }
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("payment.electricity.controller")
            .padding([.horizontal, .top], 16)
        }
        if accountModel.controller.requiresCampus {
            PaymentMenuRow(title: "选择校区", value: accountModel.selectedCampus?.name ?? "请选择校区",
                           options: accountModel.campuses, identifier: "payment.electricity.campus") { option in
                editingLocation = true
                accountModel.selectCampus(option)
            }
        }
        PaymentMenuRow(title: "选择楼栋", value: accountModel.selectedBuilding?.name ?? "请选择楼栋",
                       options: accountModel.buildings, identifier: "payment.electricity.building",
                       select: accountModel.selectBuilding)
        PaymentMenuRow(title: "选择楼层", value: accountModel.selectedFloor?.name ?? "请选择楼层",
                       options: accountModel.floors, identifier: "payment.electricity.floor",
                       select: accountModel.selectFloor)
        PaymentMenuRow(title: "选择房间", value: accountModel.selectedRoomOption?.name ?? "请选择房间",
                       options: accountModel.rooms, identifier: "payment.electricity.room",
                       select: accountModel.selectRoom)
        if !demo && accountModel.selectedBuilding == nil {
            Text("找不到楼栋？试试其他电控入口。")
                .font(.footnote).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16)
        }
    }

    private var locationCard: some View {
        AndroidCard(radius: 16) {
            VStack(spacing: 0) {
                if let preset = accountModel.displayedPreset, !editingLocation {
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(preset.room.name).font(.title2.bold())
                                .accessibilityIdentifier("payment.electricity.current-room")
                            Text(preset.location).font(.subheadline).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("更换") { editingLocation = true }
                            .frame(minWidth: 44, minHeight: 44)
                            .foregroundStyle(.primary)
                            .accessibilityIdentifier("payment.electricity.change")
                    }
                    .padding(16)
                } else {
                    roomDirectory
                }
                let meters = accountModel.meterOptions
                if !meters.isEmpty, let room = accountModel.selectedRoomOption {
                    Picker("用电类型", selection: Binding(
                        get: { room },
                        set: accountModel.selectRoom
                    )) {
                        ForEach(meters, id: \.title) { meter in
                            Text(meter.title).tag(meter.option)
                        }
                    }
                    .pickerStyle(.segmented)
                    .padding(.horizontal, 16)
                    .accessibilityIdentifier("payment.electricity.meters")
                }
                if let notice = accountModel.presetNotice {
                    Text(notice).font(.subheadline).foregroundStyle(.secondary)
                }
                PaymentValueRow(title: showsBalanceOnly ? "当前余量" : "信息", value: electricityInformation)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        withAnimation { chargeHistory.revealInfo() }
                        scheduleFeedbackDismissal()
                    }
                    .onLongPressGesture {
                        showsChargeHistoryReset = true
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("信息")
                    .accessibilityValue(electricityInformation)
                    .accessibilityHint("连续点击五次查看累计充值记录，长按清空记录")
                    .accessibilityAddTraits(.isButton)
                    .accessibilityIdentifier("payment.electricity.info")
                if accountModel.isLoading {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("正在查询电控账户…")
                            .foregroundStyle(.secondary)
                        Spacer()
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 16)
                    .accessibilityIdentifier(
                        "payment.electricity.account-loading"
                    )
                }
                if let message = accountModel.errorMessage {
                    PaymentReadOnlyStateRow(
                        title: message,
                        retryIdentifier: "payment.electricity.account-retry"
                    ) {
                        accountModel.retry()
                    }
                } else if let message = accountModel.emptyMessage {
                    PaymentReadOnlyStateRow(
                        title: message,
                        retryIdentifier: "payment.electricity.account-retry"
                    ) {
                        accountModel.retry()
                    }
                }
            }
        }
        .padding(.horizontal, 16)
        .disabled(selectionLocked)
    }

    private var showsBalanceOnly: Bool {
        !editingLocation && accountModel.selectedRoom != nil && accountModel.selectedRoom?.information == nil
    }

    private var electricityInformation: String {
        guard let selectedRoom = accountModel.selectedRoom else { return "" }
        if let information = selectedRoom.information {
            return selectedRoom.balance == nil
                ? "\(information)\n当前余量：未获取"
                : information
        }
        let amount = selectedRoom.balance.map { "￥\($0.currencyText)" }
            ?? "未获取"
        if showsBalanceOnly { return amount }
        return "房间：\(selectedRoom.campus) \(selectedRoom.building) \(selectedRoom.floor) \(selectedRoom.room)\n当前余量：\(amount)"
    }

    private func validateAndShowPassword() {
        do {
            guard accountModel.selectedRoom != nil else {
                throw PaymentValidationError.missingAccount
            }
            _ = try PaymentAmount(amount)
            showsPasswordDialog = true
        } catch { validationMessage = error.localizedDescription }
    }

    private func resetOrContinueConfirmation() {
        coordinator.reset()
        if case .awaitingConfirmation = coordinator.phase {
            showsPasswordDialog = true
        }
    }

    private func submit() {
        guard passwordEntry.validate() else { return }
        if case .awaitingConfirmation = coordinator.phase {
            do {
                let authorization = try TransientPaymentAuthorization(
                    digits: passwordEntry.value
                )
                passwordEntry.reset()
                showsPasswordDialog = false
                Task {
                    await coordinator.continuePendingOrder(
                        authorization: authorization
                    )
                }
            } catch {
                passwordEntry.reset()
                showsPasswordDialog = false
                validationMessage = error.localizedDescription
            }
            return
        }
        guard let selectedRoom = accountModel.selectedRoom else { return }
        do {
            let context: PaymentTransactionContext
            if demo {
                context = .demo
            } else {
                guard let data = accountModel.selectedRoomThirdPartyJSON,
                      let thirdPartyJSON = String(data: data, encoding: .utf8) else {
                    throw PaymentValidationError.invalidTransactionContext
                }
                context = .electricity(thirdPartyJSON: thirdPartyJSON, controller: accountModel.controller)
            }
            let paymentAmount = try PaymentAmount(amount)
            let request = try PaymentRequest(
                feature: .electricity,
                method: .campusAccount,
                amount: paymentAmount,
                accountID: selectedRoom.id,
                accountLabel: selectedRoom.label,
                context: context
            )
            let authorization = try TransientPaymentAuthorization(
                digits: passwordEntry.value
            )
            passwordEntry.reset()
            showsPasswordDialog = false
            Task { @MainActor in
                await coordinator.submit(
                    request,
                    authorization: authorization
                )
                chargeHistory.record(
                    amount: paymentAmount,
                    after: coordinator.phase
                )
            }
        } catch {
            passwordEntry.reset()
            showsPasswordDialog = false
            validationMessage = error.localizedDescription
        }
    }

    private func scheduleFeedbackDismissal() {
        guard let message = chargeHistory.feedback else { return }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(4))
            withAnimation {
                chargeHistory.dismissFeedback(ifMatching: message)
            }
        }
    }

}

private struct PaymentReadOnlyStateRow: View {
    let title: String
    let retryIdentifier: String
    let retry: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(title, systemImage: "exclamationmark.triangle")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Button("重试", action: retry)
                .componentButton()
                .accessibilityIdentifier(retryIdentifier)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
    }
}

private struct PaymentAmountCard: View {
    let title: String
    @Binding var amount: String
    let identifier: String

    var body: some View {
        AndroidCard(radius: 16) {
            VStack(alignment: .leading, spacing: 0) {
                Text(title).font(.headline).padding(16)
                TextField("请输入金额", text: $amount)
                    .accessibilityIdentifier(identifier)
                    .keyboardType(.decimalPad)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 16)
                    .onChange(of: amount) { _, value in
                        let filtered = value.filter { $0.isNumber || $0 == "." }
                        if filtered != value { amount = filtered }
                    }
            }
        }
        .padding(.horizontal, 16)
    }
}

private struct PaymentValueRow: View {
    let title: String
    let value: String
    var animatesNumbers = false

    var body: some View {
        HStack(alignment: .top) {
            Text(title).font(.headline)
            Spacer(minLength: 16)
            Group {
                if animatesNumbers {
                    Text(value).nativeNumericTransition(value: value)
                } else {
                    Text(value)
                }
            }
            .multilineTextAlignment(.trailing)
        }
        .padding(16)
    }
}

private struct PaymentMenuRow: View {
    let title: String
    let value: String
    let options: [YCardSelectionOption]
    let identifier: String
    let select: (YCardSelectionOption) -> Void

    var body: some View {
        HStack {
            Text(title).font(.headline)
            Spacer()
            Menu {
                ForEach(options) { option in
                    Button(option.name) { select(option) }
                }
            } label: {
                HStack(spacing: 4) {
                    Text(value)
                    Image(systemName: "arrowtriangle.down.fill").font(.caption2)
                }
            }
            .disabled(options.isEmpty)
            .accessibilityIdentifier(identifier)
        }
        .padding(16)
    }
}

struct PaymentStateButton: View {
    let fullWidth: Bool
    let phase: PaymentPhase
    let identifier: String
    let confirmTitle: String
    let confirm: () -> Void
    let continueConfirmation: () -> Void
    let reconcile: () -> Void
    let reset: () -> Void

    init(
        phase: PaymentPhase,
        identifier: String,
        fullWidth: Bool = false,
        confirmTitle: String = "确认",
        confirm: @escaping () -> Void,
        continueConfirmation: (() -> Void)? = nil,
        reconcile: @escaping () -> Void,
        reset: @escaping () -> Void
    ) {
        self.phase = phase
        self.identifier = identifier
        self.fullWidth = fullWidth
        self.confirmTitle = confirmTitle
        self.confirm = confirm
        self.continueConfirmation = continueConfirmation ?? confirm
        self.reconcile = reconcile
        self.reset = reset
    }

    var body: some View {
        HStack {
            if !fullWidth { Spacer() }
            action
                .componentButton(prominent: true)
                .buttonBorderShape(.capsule)
                .controlSize(.large)
                .tint(phaseTint)
                .frame(minHeight: 50)
                .accessibilityIdentifier(identifier)
        }
        .padding(.horizontal, 16)
    }

    @ViewBuilder private var action: some View {
        switch phase {
        case .idle:
            Button(action: confirm) {
                Text(confirmTitle).frame(maxWidth: fullWidth ? .infinity : nil)
            }
        case .creating, .confirming, .reconciling:
            HStack(spacing: 12) { ProgressView(); Text("支付中...").fontWeight(.bold) }
        case .awaitingConfirmation:
            Button("继续确认支付", action: continueConfirmation)
        case .awaitingExternal:
            Button("核验支付结果", action: reconcile)
        case let .succeeded(orderID, _):
            Button { reset() } label: { Label("支付成功！订单号：\(orderID)", systemImage: "checkmark") }
        case let .failed(message):
            Button { reset() } label: { Label("支付失败！\(message)", systemImage: "xmark") }
        case .cancelled:
            Button { reset() } label: { Label("支付已取消", systemImage: "xmark") }
        case let .unknown(_, message):
            Button(action: reconcile) { Label("结果待确认：\(message)", systemImage: "questionmark") }
        case let .creationUnknown(message):
            Label("建单待确认：\(message)", systemImage: "questionmark")
        }
    }

    private var phaseTint: Color {
        switch phase {
        case .failed: .red
        case .unknown, .creationUnknown: .orange
        default: .accentColor
        }
    }
}

struct AndroidPaymentDialog<Content: View, Actions: View>: View {
    @Environment(\.colorScheme) private var colorScheme
    let title: String
    let identifier: String
    let content: Content
    let actions: Actions

    init(
        title: String,
        identifier: String,
        @ViewBuilder content: () -> Content,
        @ViewBuilder actions: () -> Actions
    ) {
        self.title = title
        self.identifier = identifier
        self.content = content()
        self.actions = actions()
    }

    var body: some View {
        ZStack {
            Color.black.opacity(0.34).ignoresSafeArea()
            VStack(alignment: .leading, spacing: 20) {
                Text(title)
                    .font(.title3.bold())
                    .accessibilityIdentifier(identifier)
                content
                HStack(spacing: 18) {
                    Spacer()
                    actions
                }
                .buttonStyle(.plain)
                .foregroundStyle(.tint)
            }
            .padding(24)
            .frame(maxWidth: 350)
            .componentSurface(28, fill: AndroidParityPalette.surface(colorScheme))
            .padding(24)
        }
    }
}

private struct PaymentKeyboardDismissal: ViewModifier {
    @State private var visible = false

    func body(content: Content) -> some View {
        content
            .safeAreaInset(edge: .bottom, alignment: .trailing, spacing: 0) {
                if visible {
                    Button("完成") {
                        UIApplication.shared.sendAction(
                            #selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil
                        )
                    }
                    .componentButton()
                    .accessibilityIdentifier("payment.keyboard.done")
                    .padding(.trailing, 16)
                    .padding(.vertical, 4)
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in visible = true }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in visible = false }
            .onDisappear { visible = false }
    }
}

extension View {
    func paymentKeyboardDismissal() -> some View {
        modifier(PaymentKeyboardDismissal())
    }
}

private extension View {
    func paymentValidationAlert(_ message: Binding<String?>) -> some View {
        alert("无法继续", isPresented: Binding(
            get: { message.wrappedValue != nil },
            set: { if !$0 { message.wrappedValue = nil } }
        )) {
            Button("知道了", role: .cancel) { message.wrappedValue = nil }
        } message: { Text(message.wrappedValue ?? "") }
    }
}

private extension Decimal {
    var currencyText: String { String(format: "%.2f", NSDecimalNumber(decimal: self).doubleValue) }
    var compactText: String {
        let value = NSDecimalNumber(decimal: self).doubleValue
        return value.rounded() == value ? String(format: "%.1f", value) : String(format: "%.2f", value)
    }
}

private extension String {
    func ifEmpty(_ fallback: String) -> String { isEmpty ? fallback : self }
}
