import SwiftUI

struct LoginView: View {
    @EnvironmentObject private var toastCenter: AppToastCenter
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject var appModel: AppModel
    @ObservedObject var onboardingModel: OnboardingViewModel

    private enum Portal: Int, Identifiable {
        case automatic, graduate
        var id: Int { rawValue }
    }
    private enum LoginState: Equatable {
        case idle
        case working
        case failed(String)
    }

    @State private var portal = Portal.automatic
    @State private var webPortal: Portal?
    @State private var state: LoginState = .idle
    @State private var account = ""
    @State private var password = ""
    @State private var revealsPassword = false
    @State private var task: Task<Void, Never>?
    @State private var focus: LoginField?

    private var privacyAccepted: Bool { onboardingModel.consent.privacyDecision == .accepted }
    private var isWorking: Bool { state == .working }
    private var studentID: String { StudentIDCanonicalizer.canonical(account) }

    var body: some View {
        AndroidScreen {
            GeometryReader { geometry in
                ScrollView {
                    VStack(spacing: 0) {
                        heading
                        Spacer(minLength: 28)
                        if privacyAccepted {
                            credentialsForm
                        } else {
                            ContentUnavailableView("安大通体验用户", systemImage: "calendar",
                                description: Text("未同意保存登录信息，将只启用课表和设置。"))
                        }
                        status
                        Spacer(minLength: 24)
                        actions
                    }
                    .padding(.horizontal, 24)
                    .padding(.vertical, 24)
                    .frame(maxWidth: 540, minHeight: geometry.size.height)
                    .frame(maxWidth: .infinity)
                }
                .scrollBounceBehavior(.basedOnSize)
                .scrollDismissesKeyboard(.interactively)
            }
        }
        .toolbar(.hidden, for: .navigationBar)
        .fullScreenCover(item: $webPortal) { selection in
            CampusWebLoginScreen(mode: selection == .graduate ? .visibleGraduate : .visibleAcademic,
                                 title: "校园账号登录", onCompletion: handleWebResult)
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { revealsPassword = false }
        }
        .onDisappear { task?.cancel(); password = ""; revealsPassword = false }
        .task {
            let arguments = ProcessInfo.processInfo.arguments
            if arguments.contains("--demo-login-state=working") {
                state = .working
            } else if arguments.contains("--demo-login-state=error") {
                state = .failed("账号或密码错误")
            }
        }
    }

    private var heading: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(privacyAccepted ? "登录安大通" : "登录")
                .font(.largeTitle.bold())
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("login.title")
            if privacyAccepted {
                Text(portal == .automatic ? "使用智慧安大账号登录" : "使用智慧安大账号登录研究生教务")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var credentialsForm: some View {
        VStack(spacing: 0) {
            LoginMascot(coveringEyes: focus == .password)
                .accessibilityHidden(true)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: focus)
            VStack(spacing: 0) {
                HStack(spacing: 14) {
                    fieldIcon("person", .account)
                    LoginCredentialField(kind: .account, text: $account, focus: $focus) { focus = .password }
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(minHeight: 44)
                }
                .frame(minHeight: 60)
                .contentShape(Rectangle())
                .onTapGesture { focus = .account }
                Divider().padding(.leading, 38)
                HStack(spacing: 14) {
                    fieldIcon("lock", .password)
                    LoginCredentialField(kind: .password, text: $password, focus: $focus,
                                         revealed: revealsPassword, submit: login)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(minHeight: 44)
                    Button {
                        revealsPassword.toggle()
                        focus = .password
                    } label: {
                        Image(systemName: revealsPassword ? "eye.slash" : "eye")
                            .foregroundStyle(.secondary)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(revealsPassword ? "隐藏密码" : "显示密码")
                    .accessibilityIdentifier("login.visibility")
                }
                .frame(minHeight: 60)
            }
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .privacySensitive()
            .padding(.leading, 18)
            .padding(.trailing, 8)
            .componentSurface(22, fill: Color(uiColor: .secondarySystemGroupedBackground))
            .disabled(isWorking)
            HStack {
                Button {
                    portal = portal == .automatic ? .graduate : .automatic
                    state = .idle
                    focus = studentID.isEmpty ? .account : .password
                } label: {
                    Text(portal == .automatic ? "研究生登录" : "切回自动识别")
                        .frame(minHeight: 44).contentShape(Rectangle())
                }
                .accessibilityIdentifier("login.graduate")
                Spacer(minLength: 10)
                Button {
                    focus = nil
                    revealsPassword = false
                    password = ""
                    state = .idle
                    webPortal = portal
                } label: {
                    Text("校方网页登录").frame(minHeight: 44).contentShape(Rectangle())
                }
                .accessibilityIdentifier("login.web")
            }
            .font(.subheadline.weight(.medium))
            .buttonStyle(.plain)
            .foregroundStyle(AndroidParityPalette.brand)
            .brightness(colorScheme == .dark ? 0.23 : 0)
            .frame(minHeight: 48)
            .padding(.horizontal, 6)
            .disabled(isWorking)
        }
        .onChange(of: account) { _, _ in clearError() }
        .onChange(of: password) { _, _ in clearError() }
    }

    private func fieldIcon(_ symbol: String, _ field: LoginField) -> some View {
        Image(systemName: symbol)
            .font(.body.weight(.medium))
            .foregroundStyle(focus == field ? AndroidParityPalette.brand : Color.secondary)
            .brightness(colorScheme == .dark && focus == field ? 0.23 : 0)
            .frame(width: 24)
            .accessibilityHidden(true)
    }

    @ViewBuilder private var status: some View {
        if case let .failed(message) = state {
            Text(message)
                .font(.subheadline)
                .foregroundStyle(AndroidParityPalette.error)
                .multilineTextAlignment(.center)
                .accessibilityIdentifier("login.error")
        } else if let message = appModel.reauthenticationMessage {
            Text(message)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("login.reauthentication-message")
        }
    }

    private var actions: some View {
        VStack(spacing: 12) {
            if privacyAccepted {
                Label("登录信息仅保存在本机钥匙串", systemImage: "lock.shield")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Button(action: login) {
                HStack(spacing: 9) {
                    if isWorking { ProgressView().tint(.white) }
                    Text(isWorking ? "请稍候" : (privacyAccepted ? (portal == .graduate ? "登录研究生教务" : "登录") : "使用体验账户"))
                }
                .font(.headline)
                .frame(maxWidth: .infinity, minHeight: 42)
            }
            .controlSize(.large)
            .buttonBorderShape(.capsule)
            .componentButton(prominent: true)
            .tint(AndroidParityPalette.brand)
            .disabled(isWorking)
            .accessibilityIdentifier("login.submit")
            if privacyAccepted {
                Button("暂不登录，使用体验账户", action: enterExperienceMode)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(minHeight: 44)
                    .disabled(isWorking)
                    .accessibilityIdentifier("login.experience")
            }
        }
    }

    private func clearError() {
        if case .failed = state { state = .idle }
    }

    private func login() {
        guard !isWorking else { return }
        guard privacyAccepted else { return enterExperienceMode() }
        guard !studentID.isEmpty else { focus = .account; state = .failed("请输入学号"); return }
        guard !password.isEmpty else { focus = .password; state = .failed("请输入密码"); return }
        let credentials = LoginCredentials(studentID: studentID, password: password)
        let selected = portal
        focus = nil
        revealsPassword = false
        state = .working
        task = Task {
            do {
                let session = try await AcademicSSOClient().signIn(credentials,
                    target: selected == .graduate ? .graduate : .undergraduate,
                    detectGraduate: selected == .automatic)
                try Task.checkCancellation()
                try await appModel.completeAcademicLogin(session)
                password = ""
                state = .idle
            } catch {
                guard !Task.isCancelled else { return }
                switch error as? CampusWebAuthenticationError {
                case .credentialsRejected: state = .failed("账号或密码错误")
                case .interactionRequired, .academicFormUnavailable:
                    state = .failed("需要校方验证，请使用「校方网页登录」")
                default: state = .failed(error.localizedDescription)
                }
            }
        }
    }

    private func enterExperienceMode() {
        guard !isWorking else { return }
        focus = nil
        password = ""
        state = .working
        task = Task {
            await appModel.enterExperienceMode()
            state = .idle
            toastCenter.show("已进入安大通体验账户")
        }
    }

    private func handleWebResult(_ result: Result<CampusWebAuthenticationResult, Error>) {
        switch result {
        case let .success(authentication):
            state = .working
            task = Task {
                do {
                    try await appModel.completeAcademicLogin(authentication)
                    state = .idle
                } catch { state = .failed(error.localizedDescription) }
            }
        case let .failure(error):
            state = error as? CampusWebAuthenticationError == .cancelled ? .idle : .failed(error.localizedDescription)
        }
    }
}

private enum LoginField { case account, password }

/// Keep one password field alive across visibility changes. Removing a filled
/// password field can prompt iOS to save a credential before sign-in.
private struct LoginCredentialField: UIViewRepresentable {
    let kind: LoginField
    @Binding var text: String
    @Binding var focus: LoginField?
    var revealed = false
    let submit: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UITextField {
        let field = UITextField()
        field.delegate = context.coordinator
        field.textContentType = kind == .password ? .password : .username
        field.isSecureTextEntry = kind == .password
        field.keyboardType = kind == .account ? .asciiCapable : .default
        field.placeholder = kind == .password ? "密码" : "学号"
        field.accessibilityIdentifier = kind == .password ? "login.password" : "login.account"
        field.autocapitalizationType = .none
        field.autocorrectionType = .no
        field.smartQuotesType = .no
        field.smartDashesType = .no
        field.spellCheckingType = .no
        field.returnKeyType = kind == .account ? .next : .go
        field.font = .preferredFont(forTextStyle: .body)
        field.adjustsFontForContentSizeCategory = true
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.addTarget(context.coordinator, action: #selector(Coordinator.changed), for: .editingChanged)
        return field
    }

    func updateUIView(_ field: UITextField, context: Context) {
        context.coordinator.parent = self
        field.isEnabled = context.environment.isEnabled
        if kind == .password && field.isSecureTextEntry == revealed {
            let range = field.selectedTextRange.map {
                (field.offset(from: field.beginningOfDocument, to: $0.start),
                 field.offset(from: field.beginningOfDocument, to: $0.end))
            }
            field.isSecureTextEntry = !revealed
            // UIKit otherwise discards the previous secure value on the next keystroke.
            if !revealed, field.isFirstResponder, !text.isEmpty {
                field.text = ""
                field.insertText(text)
            }
            if let range, let start = field.position(from: field.beginningOfDocument, offset: range.0),
               let end = field.position(from: field.beginningOfDocument, offset: range.1) {
                field.selectedTextRange = field.textRange(from: start, to: end)
            }
        }
        if field.text != text { field.text = text }
        if focus == kind && !field.isFirstResponder && field.window != nil {
            field.becomeFirstResponder()
        } else if focus == nil && field.isFirstResponder {
            field.resignFirstResponder()
        }
    }

    final class Coordinator: NSObject, UITextFieldDelegate {
        var parent: LoginCredentialField
        init(_ parent: LoginCredentialField) { self.parent = parent }

        @objc func changed(_ field: UITextField) {
            let value = field.text ?? ""
            if parent.text != value { parent.text = value }
        }

        func textFieldDidBeginEditing(_ textField: UITextField) {
            if parent.focus != parent.kind { parent.focus = parent.kind }
        }

        func textFieldDidEndEditing(_ textField: UITextField) {
            // UIKit ends editing of the old field before notifying the new responder.
            // Wait for that handoff so an old delegate cannot clear the new focus.
            Task { @MainActor [weak self, weak textField] in
                guard let self, textField?.isFirstResponder == false, parent.focus == parent.kind else { return }
                parent.focus = nil
            }
        }

        func textFieldShouldReturn(_ textField: UITextField) -> Bool {
            parent.submit()
            return false
        }
    }
}

private struct LoginMascot: View {
    let coveringEyes: Bool

    var body: some View {
        ZStack(alignment: .bottom) {
            Image(coveringEyes ? "LoginPassword" : "LoginAccount")
                .resizable().scaledToFit().frame(height: 128)
            if coveringEyes {
                HStack(spacing: -2) {
                    Image("LoginLeftHand").resizable().scaledToFit()
                    Image("LoginRightHand").resizable().scaledToFit()
                }
                .frame(height: 104)
                .offset(x: -7, y: 36)
                .transition(.opacity.combined(with: .offset(y: 24)))
            }
        }
        .frame(height: 128, alignment: .bottom)
        .clipped()
    }
}
