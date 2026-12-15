import SwiftUI

@MainActor
final class WeatherViewModel: ObservableObject {
    static let automaticRefreshInterval: TimeInterval = 600
    @Published private(set) var state: LoadableState<WeatherSnapshot> = .idle
    @Published private(set) var isRefreshing = false
    @Published private(set) var preferences = WeatherDisplayPreferences()
    @Published var notice: String?

    private let repository: WeatherRepository
    private let preferencesStore: WeatherPreferencesStore
    private let locationProvider: any WeatherLocationProviding
    private var lastQuery: WeatherQuery = .ip
    private var requestID = UUID()
    private var locating = false
    private var lastRefreshAttempt: Date?
    private let now: @Sendable () -> Date

    init(
        repository: WeatherRepository = .live(),
        preferencesStore: WeatherPreferencesStore = WeatherPreferencesStore(),
        locationProvider: any WeatherLocationProviding = CoreLocationWeatherProvider(),
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.repository = repository
        self.preferencesStore = preferencesStore
        self.locationProvider = locationProvider
        self.now = now
    }

    func start(autoLocate: Bool = false) async {
        preferences = await preferencesStore.load()
        guard case .idle = state else {
            if !AppRuntime.isDemoSession { await recoverIfNeeded() }
            return
        }
        if AppRuntime.isDemoSession, DemoDataState.current == .error {
            state = .failed(AppErrorState(title: "天气获取失败", message: "请检查网络连接，或搜索其他城市。"))
            return
        }
        if AppRuntime.isDemoSession, let response = DebugRuntimeSettings.decode("weather", as: WeatherResponse.self) {
            state = response.isMeaningful
                ? .loaded(WeatherSnapshot(response: response, source: .remote, updatedAt: DemoDataState.referenceDate))
                : .empty
            return
        }
        if autoLocate {
            await useCurrentLocation()
        } else {
            await load(query: .ip)
        }
    }

    func search(city: String) async {
        let normalized = city.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else {
            notice = "请输入城市名，例如“合肥”。"
            return
        }
        notice = nil
        await load(query: .city(normalized))
    }

    func refresh() async {
        guard !isRefreshing else { return }
        notice = nil
        await load(query: lastQuery)
    }

    func recoverIfNeeded() async {
        switch state {
        case .failed, .empty: await refresh()
        case .loaded(let snapshot) where snapshot.source == .staleCache: await refresh()
        default: break
        }
    }

    func refreshIfNeeded() async {
        guard !AppRuntime.isDemoSession else { return }
        if let lastRefreshAttempt,
           now().timeIntervalSince(lastRefreshAttempt) < Self.automaticRefreshInterval { return }
        await refresh()
    }

    func useCurrentLocation() async {
        guard !locating else { return }
        locating = true
        defer { locating = false }
        let id = UUID()
        requestID = id
        isRefreshing = true
        if state.value == nil { state = .loading }
        do {
            let city = try await locationProvider.requestCity()
            guard requestID == id else { return }
            notice = "当前位置：\(city)"
            await load(query: .city(city))
        } catch {
            guard requestID == id else { return }
            notice = "无法获取当前位置，已使用 IP 定位"
            await load(query: .ip)
        }
    }

    private func load(query: WeatherQuery) async {
        let id = UUID()
        requestID = id
        lastRefreshAttempt = now()
        let existing = query == lastQuery ? state.value : nil
        lastQuery = query
        isRefreshing = true
        defer { if requestID == id { isRefreshing = false } }
        if existing == nil { state = .loading }
        do {
            let snapshot = try await repository.load(query: query) { [weak self] cached in
                guard let self, requestID == id, existing == nil else { return }
                state = .loaded(cached)
            }
            guard requestID == id else { return }
            if snapshot.source == .staleCache, let existing, existing.updatedAt > snapshot.updatedAt {
                state = .loaded(existing.asCached)
            } else {
                state = .loaded(snapshot)
            }
        } catch {
            guard requestID == id else { return }
            if let existing {
                state = .loaded(existing.asCached)
            } else if error as? WeatherError == .invalidPayload {
                state = .empty
            } else {
                state = .failed(AppErrorState(title: "天气获取失败", message: "请检查网络连接，或搜索其他城市。"))
            }
        }
    }
}
