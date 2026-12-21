import CoreImage.CIFilterBuiltins
import CryptoKit
import SwiftUI

extension Notification.Name {
    static let homeRefreshRequested = Notification.Name("AHUTong.homeRefreshRequested")
}
import UIKit

@MainActor
final class CampusCardViewModel: ObservableObject {
    static let balanceRefreshInterval: TimeInterval = 30
    enum BalanceState: Equatable {
        case idle
        case loading(Double?)
        case loaded(Double)
        case failed(String, Double?)
    }

    enum QRState: Equatable {
        case idle
        case loading
        case loaded(String)
        case failed(String)
    }

    @Published private(set) var balanceState: BalanceState = .idle
    @Published private(set) var qrState: QRState = .idle

    private let api: any CampusCoreAPI
    private let cacheKey: String
    private var updatedKey: String { cacheKey + ".updatedAt" }
    private let defaults: UserDefaults?
    private let now: @Sendable () -> Date
    // The API does not supply an expiry time. Reuse a prefetched code only briefly.
    private static let maximumQRCodeAge: TimeInterval = 15
    private var qrLoadedAt: Date?
    @Published private(set) var nextCodeCheck: Date?
    private var qrRetryCount = 0
    #if DEBUG
    private var demoQRRequests = 0
    #endif
    private var qrRequestTask: Task<String, Error>?
    private var balanceRequestTask: Task<Double, Error>?
    private var latestQRRequestID: UUID?
    private var openingDuringPrefetch: UUID?
    private var latestBalanceRequestID: UUID?
    private var lastBalanceAttempt: Date?

    init(
        api: any CampusCoreAPI, userID: String, defaults: UserDefaults? = .standard,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.api = api
        self.defaults = defaults
        self.now = now
        cacheKey = Self.cacheKey(for: userID)
    }

    deinit {
        qrRequestTask?.cancel()
        balanceRequestTask?.cancel()
    }

    static func cacheKey(for userID: String) -> String {
        let digest = SHA256.hash(data: Data("campus-card:\(userID)".utf8))
            .map { String(format: "%02x", $0) }
            .joined()
        return "campus-card.balance.\(digest)"
    }

    var balance: Double? {
        switch balanceState {
        case let .loading(value), let .failed(_, value): value
        case let .loaded(value): value
        case .idle: cachedBalance
        }
    }

    var balanceNote: String? {
        if case .loaded = balanceState { return nil }
        guard balance != nil else {
            if case .failed = balanceState { return "余额暂不可用" }
            return nil
        }
        guard let date = defaults?.object(forKey: updatedKey) as? Date else { return "缓存金额" }
        let today = Calendar.current.isDate(date, inSameDayAs: now())
        let format = today ? Date.FormatStyle().hour().minute() : Date.FormatStyle().month().day().hour().minute()
        return "\(date.formatted(format)) 更新"
    }

    private func recordBalance(_ value: Double) {
        defaults?.set(value, forKey: cacheKey)
        defaults?.set(now(), forKey: updatedKey)
        balanceState = .loaded(value)
    }

    func load(demo: Bool, refresh: Bool = false) async {
        if case .loading = qrState { return }
        guard balanceRequestTask == nil else { return }
        if case .loaded = balanceState, !refresh { return }
        lastBalanceAttempt = now()
        if demo {
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("--demo-slow-card-balance") {
                balanceState = .loading(nil)
                try? await Task.sleep(for: .seconds(10))
                guard !Task.isCancelled else { return }
            }
            #endif
            switch DemoDataState.current {
            case .normal, .empty:
                recordBalance(126.35)
            case .loading:
                balanceState = .loading(nil)
            case .error:
                balanceState = .failed("Mock 场景：接口返回 500", nil)
            }
            return
        }
        let requestID = UUID()
        latestBalanceRequestID = requestID
        let cached = cachedBalance
        // Keep the previous presentation stable during a background read.
        if cached == nil { balanceState = .loading(nil) }
        let task = Task { [api] in
            try await SessionRefreshCoordinator.$isPassive.withValue(true) {
                try await api.cardBalance(allowsInteractiveLogin: false)
            }
        }
        balanceRequestTask = task
        do {
            let value = try await task.value
            guard latestBalanceRequestID == requestID else { return }
            balanceRequestTask = nil
            recordBalance(value)
        } catch {
            guard latestBalanceRequestID == requestID else { return }
            balanceRequestTask = nil
            balanceState = .failed(error.localizedDescription, cached)
        }
    }

    func prefetchQRCode(demo: Bool, retryFailure: Bool = false) async {
        await SessionRefreshCoordinator.$isPassive.withValue(true) {
            await loadQRCode(demo: demo, retryFailure: retryFailure)
        }
        if case .failed = qrState { await refreshBalanceIfNeeded(demo: demo) }
    }

    func resumeAfterForeground(demo: Bool) async {
        await prefetchQRCode(demo: demo, retryFailure: true)
    }

    func recoverIfNeeded(demo: Bool) async {
        if case .failed = balanceState { lastBalanceAttempt = nil }
        if case .failed = qrState {
            await prefetchQRCode(demo: demo, retryFailure: true)
        } else if case .failed = balanceState {
            await load(demo: demo, refresh: true)
        }
    }

    func refreshVisibleCodeIfNeeded(demo: Bool) async {
        guard let nextCodeCheck, nextCodeCheck <= now() else { return }
        await prefetchQRCode(demo: demo, retryFailure: true)
    }

    func refreshBalanceIfNeeded(demo: Bool) async {
        if let lastBalanceAttempt,
           now().timeIntervalSince(lastBalanceAttempt) < Self.balanceRefreshInterval { return }
        await load(demo: demo, refresh: true)
    }

    func loadQRCode(demo: Bool, force: Bool = false, retryFailure: Bool = false) async {
        if case .loading = qrState, !force {
            // Keep one in-flight read when the user opens a preloading code.
            if retryFailure && !SessionRefreshCoordinator.isPassive {
                openingDuringPrefetch = latestQRRequestID
            }
            return
        }
        if !force {
            switch qrState {
            case .loaded:
                if let qrLoadedAt, (0..<Self.maximumQRCodeAge).contains(now().timeIntervalSince(qrLoadedAt)) {
                    return
                }
            case .failed where !retryFailure: return
            case .failed: break
            case .idle, .loading:
                break
            }
        }
        if !SessionRefreshCoordinator.isPassive && (force || retryFailure) {
            qrRetryCount = 0
        }
        qrRequestTask?.cancel()
        // Opening or refreshing a payment code takes precedence over a passive balance read.
        cancelBalanceLoad()
        let requestID = UUID()
        latestQRRequestID = requestID
        qrLoadedAt = nil
        nextCodeCheck = nil
        qrState = .loading
        #if DEBUG
        demoQRRequests += 1
        let failsDemoRequest = demo && ProcessInfo.processInfo.arguments.contains("--demo-card-qr-fails-twice") && demoQRRequests <= 2
        #endif
        let task = Task(priority: .userInitiated) { [api] in
            #if DEBUG
            if demo && ProcessInfo.processInfo.arguments.contains("--demo-card-qr-fails-twice") {
                try await Task.sleep(for: .seconds(1))
                if failsDemoRequest { throw URLError(.cannotConnectToHost) }
            }
            #endif
            if demo { return "AHUTONG-DEMO-PAYMENT-CODE" }
            return try await api.cardQRCode()
        }
        qrRequestTask = task
        do {
            let payload = try await task.value
            guard latestQRRequestID == requestID else { return }
            qrRequestTask = nil
            let loadedAt = now()
            qrLoadedAt = loadedAt
            qrRetryCount = 0
            qrState = .loaded(payload)
            nextCodeCheck = loadedAt.addingTimeInterval(Self.maximumQRCodeAge)
            await load(demo: demo, refresh: true)
        } catch {
            guard latestQRRequestID == requestID else { return }
            qrRequestTask = nil
            // A tap that joined a passive read must not inherit its cooldown.
            if openingDuringPrefetch == requestID, SessionRefreshCoordinator.isPassive,
               error as? CampusCoreError == .sessionRefreshDeferred, !Task.isCancelled {
                await SessionRefreshCoordinator.$isPassive.withValue(false) {
                    await loadQRCode(demo: demo, force: true)
                }
                return
            }
            let message: String
            if let networkError = error as? URLError {
                message = networkError.code == .notConnectedToInternet ? "请检查网络连接" : "暂时无法连接校园服务"
            } else {
                message = error.localizedDescription
            }
            qrState = .failed(message)
            switch DiagnosticFailure.classify(error) {
            case .network, .timedOut, .deferred, .notForeground, .sessionExpired, .service:
                if qrRetryCount < 3 {
                    nextCodeCheck = now().addingTimeInterval(qrRetryCount == 0 ? 15 : 60)
                    qrRetryCount += 1
                }
            default: break
            }
        }
    }

    func invalidateQRCode() {
        latestQRRequestID = nil
        qrRequestTask?.cancel()
        qrRequestTask = nil
        qrLoadedAt = nil
        nextCodeCheck = nil
        qrRetryCount = 0
        qrState = .idle
        cancelBalanceLoad()
    }

    private func cancelBalanceLoad() {
        latestBalanceRequestID = nil
        if balanceRequestTask != nil { lastBalanceAttempt = nil }
        balanceRequestTask?.cancel()
        balanceRequestTask = nil
        if case .loading = balanceState {
            balanceState = .idle
        }
    }

    func refreshQRCodeAndBalance(demo: Bool) async {
        await loadQRCode(demo: demo, force: true)
        if case .failed = qrState { await load(demo: demo, refresh: true) }
    }

    private var cachedBalance: Double? {
        defaults?.object(forKey: cacheKey) == nil ? nil : defaults?.double(forKey: cacheKey)
    }
}

struct CampusCardPanel: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var inlineQRSize: CGFloat = 150
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.colorScheme) private var colorScheme
    @StateObject private var model: CampusCardViewModel
    @State private var showsQRCode = false
    @State private var panelVisible = false
    @State private var presentedRequest: UUID?
    @Binding private var showsFullQRCode: Bool
    @State private var expandedHeight: CGFloat = 280
    private let demo: Bool
    private let preview: Bool
    private let paymentCodeRequestID: UUID?
    private let onFullQRCodeDismiss: () -> Void
    private let onRecharge: () -> Void

    init(
        api: any CampusCoreAPI, userID: String, demo: Bool, preview: Bool = false,
        paymentCodeRequestID: UUID? = nil, showsFullQRCode: Binding<Bool>,
        onFullQRCodeDismiss: @escaping () -> Void, onRecharge: @escaping () -> Void
    ) {
        self.demo = demo
        self.preview = preview
        self.paymentCodeRequestID = paymentCodeRequestID
        _showsFullQRCode = showsFullQRCode
        self.onFullQRCodeDismiss = onFullQRCodeDismiss
        self.onRecharge = onRecharge
        _model = StateObject(wrappedValue: CampusCardViewModel(api: api, userID: userID, defaults: preview ? nil : .standard))
    }

    var body: some View {
        ZStack(alignment: .top) {
            balanceCard
                .frame(height: 140)
                .opacity(showsQRCode ? 0 : 1)
                .allowsHitTesting(!showsQRCode)
                .accessibilityHidden(showsQRCode)
            if showsQRCode {
                qrCard
                    .fixedSize(horizontal: false, vertical: true)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { expandedHeight = $0 }
                    .transition(.opacity)
            }
        }
        .frame(height: showsQRCode ? expandedHeight : 140, alignment: .top)
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .componentSurface(24, fill: AndroidParityPalette.surface(colorScheme))
        .animation(reduceMotion ? nil : .spring(response: 0.46, dampingFraction: 0.86), value: showsQRCode)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: expandedHeight)
        .campusFeedback(.selection, trigger: showsQRCode)
        .onGeometryChange(for: CGFloat.self) { min(150, max(100, $0.size.width - 32)) } action: { inlineQRSize = $0 }
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            await model.resumeAfterForeground(demo: demo)
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(15)) }
                catch { return }
                if !showsFullQRCode && !showsQRCode { await model.refreshBalanceIfNeeded(demo: demo) }
            }
        }
        .retryOnReconnect {
            if !showsFullQRCode { await model.recoverIfNeeded(demo: demo) }
        }
        .background(CardPresentationHost(visible: $panelVisible))
        .task(id: scenePhase == .active && panelVisible ? paymentCodeRequestID : nil) {
            guard panelVisible, scenePhase == .active, let request = paymentCodeRequestID,
                  presentedRequest != request, !Task.isCancelled else { return }
            presentedRequest = request
            showsQRCode = true
            showsFullQRCode = true
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background {
                model.invalidateQRCode()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .homeRefreshRequested)) { _ in
            Task { await model.refreshQRCodeAndBalance(demo: demo) }
        }
        .onDisappear {
            if !showsFullQRCode { model.invalidateQRCode() }
        }
        .fullScreenCover(isPresented: $showsFullQRCode, onDismiss: onFullQRCodeDismiss) {
            NavigationStack {
                GeometryReader { geometry in
                    ZStack {
                        Color.black.ignoresSafeArea()
                            .onTapGesture { showsFullQRCode = false }
                        qrImage(size: max(0, min(400, min(geometry.size.width, geometry.size.height) - 64)), fullScreen: true)
                            .padding(20)
                            .background(.white, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                            .environment(\.colorScheme, .light)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .navigationTitle(preview ? "模拟码 · 不可支付" : "付款码")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("关闭", systemImage: "xmark") { showsFullQRCode = false }
                            .labelStyle(.iconOnly)
                            .accessibilityIdentifier("campus-card.qr-fullscreen-close")
                    }
                }
                .toolbarBackground(.hidden, for: .navigationBar)
            }
            .preferredColorScheme(.dark)
            .tint(.white)
            .background(PaymentScreenBrightness(active: !preview && scenePhase == .active))
            .task(id: scenePhase) {
                guard scenePhase == .active else { return }
                await model.loadQRCode(demo: demo, retryFailure: true)
            }
            .retryOnReconnect { await model.recoverIfNeeded(demo: demo) }
        }
    }

    private var balanceCard: some View {
        HStack(spacing: 0) {
            Button { showsQRCode = true } label: {
                HStack(alignment: .center, spacing: 6) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("校园卡").font(.headline.bold())
                        balanceText.font(.title2.bold()).lineLimit(1).minimumScaleFactor(0.72)
                        balanceNote
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: "qrcode")
                        .font(.system(size: 24, weight: .medium))
                        .foregroundStyle(.tint)
                        .accessibilityHidden(true)
                }
                .frame(maxHeight: .infinity)
                .padding(.leading, 16)
                .padding(.trailing, 12)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("campus-card.balance")
            .accessibilityHint(preview ? "展开模拟付款码" : "展开付款码")

            Divider().padding(.vertical, 22)

            Button(action: onRecharge) {
                Text("充\n值").font(.headline).multilineTextAlignment(.center)
                    .frame(width: 48)
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("充值")
            .accessibilityIdentifier("campus-card.recharge")
        }
    }

    private var qrCard: some View {
        VStack(spacing: 0) {
            HStack {
                Button { showsQRCode = false } label: { Image(systemName: "arrow.left").frame(width: 44, height: 44) }
                    .accessibilityLabel("收起校园码")
                    .accessibilityIdentifier("campus-card.qr-collapse")
                Spacer()
                if preview {
                    Text("模拟码").font(.caption.bold())
                    Spacer()
                }
                if case .loaded = model.qrState {
                    Button { showsFullQRCode = true } label: {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                    }
                    .accessibilityIdentifier("campus-card.qr-expand")
                }
            }
            .font(.headline)
            .foregroundStyle(.primary)
            .frame(height: 48)

            qrImage(size: inlineQRSize)

            balanceText
                .font(.title2.bold())
                .padding(.top, 12)
                .frame(maxWidth: .infinity)
            balanceNote
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 20)
        .frame(maxWidth: .infinity)
        .overlay {
            Color.clear
                .accessibilityElement()
                .accessibilityIdentifier("campus-card.qr-panel")
                .allowsHitTesting(false)
        }
        .task {
            guard scenePhase == .active else { return }
            await model.loadQRCode(demo: demo, retryFailure: true)
        }
    }

    @ViewBuilder
    private var balanceNote: some View {
        if let note = model.balanceNote {
            Text(note)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.leading)
                .accessibilityIdentifier("campus-card.balance-note")
        }
    }

    @ViewBuilder
    private var balanceText: some View {
        if let balance = model.balance {
            Text("¥ \(balance, specifier: "%.2f")")
                .nativeNumericTransition(value: balance)
        } else if case .loading = model.balanceState {
            ProgressView()
        } else {
            Text("¥ --")
        }
    }

    private func qrImage(size: CGFloat, fullScreen: Bool = false) -> some View {
        // The visible code owns its deadline. A slow balance read must never hold up renewal.
        let deadline = scenePhase == .active && showsFullQRCode == fullScreen ? model.nextCodeCheck : nil
        return qrContent(size: size, fullScreen: fullScreen)
            .task(id: deadline) {
                guard let deadline else { return }
                do { try await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow))) }
                catch { return }
                await model.refreshVisibleCodeIfNeeded(demo: demo)
            }
    }

    @ViewBuilder
    private func qrContent(size: CGFloat, fullScreen: Bool) -> some View {
        let prefix = fullScreen ? "campus-card.fullscreen" : "campus-card"
        switch model.qrState {
        case let .loaded(payload):
            Button {
                Task { await model.refreshQRCodeAndBalance(demo: demo) }
            } label: {
                PaymentQRCode(payload: payload)
                    .frame(width: size, height: size)
                    .overlay { RoundedRectangle(cornerRadius: 8).stroke(Color.gray, lineWidth: 1) }
            }
            .buttonStyle(.plain)
            .accessibilityLabel(preview ? "模拟码，不可支付，点按刷新" : "校园卡付款码，点按刷新")
            .accessibilityIdentifier("\(prefix).qr-refresh")
        case .loading:
            ProgressView().frame(width: size, height: size)
                .accessibilityIdentifier("\(prefix).qr-loading")
        case let .failed(message):
            Button {
                Task { await model.refreshQRCodeAndBalance(demo: demo) }
            } label: {
                Text("加载失败\n\(message)\n点此重试")
                    .font(fullScreen ? .body : .caption2)
                    .multilineTextAlignment(.center)
                    .frame(width: size, height: size)
            }
            .accessibilityIdentifier("\(prefix).qr-retry")
        case .idle:
            Button("获取付款码") {
                Task { await model.refreshQRCodeAndBalance(demo: demo) }
            }
            .font(fullScreen ? .headline : .caption)
            .frame(width: size, height: size)
            .accessibilityIdentifier("\(prefix).qr-load")
        }
    }
}

// A tab's SwiftUI task can run before its controller is ready to present a cover.
private struct CardPresentationHost: UIViewControllerRepresentable {
    @Binding var visible: Bool

    final class Controller: UIViewController {
        var visibilityChanged: ((Bool) -> Void)?
        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            visibilityChanged?(true)
        }
        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            visibilityChanged?(false)
        }
    }

    func makeUIViewController(context: Context) -> Controller {
        let controller = Controller()
        controller.view.isUserInteractionEnabled = false
        controller.view.backgroundColor = .clear
        controller.visibilityChanged = { visible = $0 }
        return controller
    }

    func updateUIViewController(_ controller: Controller, context: Context) {}
}

private struct PaymentQRCode: View {
    let payload: String

    @State private var image: UIImage?

    var body: some View {
        Group {
        if let image {
            Image(uiImage: image).resizable().interpolation(.none)
                .padding(4).background(.white)
                .accessibilityLabel("校园卡付款码")
                .accessibilityIdentifier("campus-card.qr-image")
        } else {
            ProgressView()
        }
        }
        .task(id: payload) {
            image = nil
            let rendered = await Task.detached(priority: .userInitiated) { Self.makeImage(payload) }.value
            guard !Task.isCancelled else { return }
            image = rendered
        }
    }

    nonisolated private static func makeImage(_ payload: String) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(payload.utf8)
        filter.correctionLevel = "L"
        guard let output = filter.outputImage else { return nil }
        let context = CIContext()
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 12, y: 12))
        guard let cgImage = context.createCGImage(scaled, from: scaled.extent) else { return nil }
        return UIImage(cgImage: cgImage)
    }
}

/// Follow the presenting window across displays and restore each screen on departure.
private struct PaymentScreenBrightness: UIViewRepresentable {
    let active: Bool
    final class Probe: UIView {
        private weak var boosted: UIScreen?
        private var original: CGFloat = 0
        var active = false { didSet { sync() } }
        override func didMoveToWindow() { super.didMoveToWindow(); sync() }
        override func layoutSubviews() { super.layoutSubviews(); sync() }

        func sync() {
            let screen = active ? window?.windowScene?.screen : nil
            guard screen !== boosted else { return }
            boosted?.brightness = original
            boosted = screen
            if let screen {
                original = screen.brightness
                screen.brightness = 1
            }
        }
    }
    func makeUIView(context: Context) -> Probe { Probe() }
    func updateUIView(_ view: Probe, context: Context) { view.active = active }
    static func dismantleUIView(_ view: Probe, coordinator: ()) { view.active = false }
}
