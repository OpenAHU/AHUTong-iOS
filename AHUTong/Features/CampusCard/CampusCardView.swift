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
    private let defaults: UserDefaults
    private let now: @Sendable () -> Date
    // The API does not supply an expiry time. Reuse a prefetched code only briefly.
    private static let maximumQRCodeAge: TimeInterval = 15
    private var qrLoadedAt: Date?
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
        api: any CampusCoreAPI, userID: String, defaults: UserDefaults = .standard,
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
                defaults.set(126.35, forKey: cacheKey)
                balanceState = .loaded(126.35)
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
        balanceState = .loading(cached)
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
            defaults.set(value, forKey: cacheKey)
            balanceState = .loaded(value)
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
        if case .failed = qrState { await load(demo: demo) }
    }

    func resumeAfterForeground(demo: Bool) async {
        // One new foreground entry permits one retry. Timer-driven reads still
        // leave failures alone, so an unavailable service cannot cause a loop.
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
        qrRequestTask?.cancel()
        // Opening or refreshing a payment code takes precedence over a passive balance read.
        cancelBalanceLoad()
        let requestID = UUID()
        latestQRRequestID = requestID
        qrLoadedAt = nil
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
            qrLoadedAt = now()
            qrState = .loaded(payload)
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
        }
    }

    func invalidateQRCode() {
        latestQRRequestID = nil
        qrRequestTask?.cancel()
        qrRequestTask = nil
        qrLoadedAt = nil
        qrState = .idle
        cancelBalanceLoad()
    }

    private func cancelBalanceLoad() {
        latestBalanceRequestID = nil
        balanceRequestTask?.cancel()
        balanceRequestTask = nil
        if case .loading = balanceState {
            balanceState = cachedBalance.map(BalanceState.loaded) ?? .idle
        }
    }

    func refreshQRCodeAndBalance(demo: Bool) async {
        await loadQRCode(demo: demo, force: true)
        if case .failed = qrState { await load(demo: demo, refresh: true) }
    }

    private var cachedBalance: Double? {
        defaults.object(forKey: cacheKey) == nil ? nil : defaults.double(forKey: cacheKey)
    }
}

struct CampusCardPanel: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var inlineQRSize: CGFloat = 150
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.colorScheme) private var colorScheme
    @StateObject private var model: CampusCardViewModel
    @State private var showsQRCode = false
    @Binding private var showsFullQRCode: Bool
    @State private var previousBrightness: CGFloat?
    @State private var expandedHeight: CGFloat = 280
    private let demo: Bool
    private let paymentCodeRequestID: UUID?
    private let onFullQRCodeDismiss: () -> Void
    private let onRecharge: () -> Void

    init(
        api: any CampusCoreAPI, userID: String, demo: Bool,
        paymentCodeRequestID: UUID? = nil, showsFullQRCode: Binding<Bool>,
        onFullQRCodeDismiss: @escaping () -> Void, onRecharge: @escaping () -> Void
    ) {
        self.demo = demo
        self.paymentCodeRequestID = paymentCodeRequestID
        _showsFullQRCode = showsFullQRCode
        self.onFullQRCodeDismiss = onFullQRCodeDismiss
        self.onRecharge = onRecharge
        _model = StateObject(wrappedValue: CampusCardViewModel(api: api, userID: userID))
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
        .background(AndroidParityPalette.surface(colorScheme), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .animation(reduceMotion ? nil : .spring(response: 0.46, dampingFraction: 0.86), value: showsQRCode)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: expandedHeight)
        .sensoryFeedback(.selection, trigger: showsQRCode)
        .onGeometryChange(for: CGFloat.self) { min(150, max(100, $0.size.width - 32)) } action: { inlineQRSize = $0 }
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            await model.resumeAfterForeground(demo: demo)
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(15)) }
                catch { return }
                if showsFullQRCode { continue } // The full-screen view owns its refresh lifetime.
                if showsQRCode {
                    await model.loadQRCode(demo: demo)
                } else {
                    await model.refreshBalanceIfNeeded(demo: demo)
                }
            }
        }
        .task(id: paymentCodeRequestID) {
            guard paymentCodeRequestID != nil, !Task.isCancelled else { return }
            showsQRCode = true
            showsFullQRCode = true
            guard scenePhase == .active else { return }
            // A new shortcut rebuilds the home stack. Join its initial read
            // instead of cancelling an in-flight request or silent renewal.
            await model.loadQRCode(demo: demo, retryFailure: true)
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
                .navigationTitle("付款码")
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
            .onAppear { updateBrightness(boost: scenePhase == .active) }
            .onChange(of: scenePhase) { _, phase in
                updateBrightness(boost: phase == .active)
                if phase == .background { model.invalidateQRCode() }
            }
            .onDisappear { updateBrightness(boost: false) }
            .task(id: scenePhase) {
                guard scenePhase == .active else { return }
                await model.loadQRCode(demo: demo, retryFailure: true)
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .seconds(15)) }
                    catch { return }
                    await model.loadQRCode(demo: demo)
                }
            }
        }
    }

    private func updateBrightness(boost: Bool) {
        if boost {
            if previousBrightness == nil { previousBrightness = UIScreen.main.brightness }
            UIScreen.main.brightness = 1
        } else if let previousBrightness {
            UIScreen.main.brightness = previousBrightness
            self.previousBrightness = nil
        }
    }

    private var balanceCard: some View {
        HStack(spacing: 0) {
            Button { showsQRCode = true } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Text("校园卡余额").font(.headline.bold())
                    balanceText.font(.title2.bold()).lineLimit(1).minimumScaleFactor(0.72)
                    if case .failed = model.balanceState {
                        Text(model.balance == nil ? "余额暂不可用" : "上次余额")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .padding(.horizontal, 20)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("campus-card.balance")

            Rectangle().fill(AndroidParityPalette.background(colorScheme)).frame(width: 2)

            Button(action: onRecharge) {
                Text("充\n值").font(.headline).multilineTextAlignment(.center)
                    .frame(width: 48)
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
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

    @ViewBuilder
    private func qrImage(size: CGFloat, fullScreen: Bool = false) -> some View {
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
            .accessibilityLabel("校园卡付款码，点按刷新")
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
