import SwiftUI

struct CityForecast: Codable {
    let query: String
    let response: WeatherResponse
    let savedAt: Date
}

@MainActor @Observable
final class CityWeather {
    private let file: URL
    private let remote: any WeatherRemoteDataSource
    private(set) var forecast: CityForecast?
    private(set) var loading = false
    private(set) var message: String?
    var city = "合肥"

    init(file: URL = URL.cachesDirectory.appending(path: "local-weather.json"),
         remote: any WeatherRemoteDataSource = UAPIsWeatherRemote(
            transport: URLSessionTransport(session: URLSession(configuration: .ephemeral)))) {
        self.file = file
        self.remote = remote
        if let data = try? Data(contentsOf: file),
           let saved = try? JSONDecoder().decode(CityForecast.self, from: data) {
            forecast = saved
            city = saved.query
        }
    }

    static func current() -> CityWeather {
        guard let directory = AppRuntime.testDirectory else { return CityWeather() }
        return CityWeather(file: URL.temporaryDirectory.appending(path: directory.lastPathComponent + ".json"))
    }

    var query: String { city.trimmingCharacters(in: .whitespacesAndNewlines) }

    func search() async {
        let name = query
        guard !loading else { return }
        guard !name.isEmpty, name.count <= 40 else {
            message = "请输入不超过 40 个字符的城市名。"
            return
        }
        loading = true
        message = nil
        defer { loading = false }
        do {
            let weather = try await remote.fetchWeather(query: .city(name))
            guard weather.temperature != nil || weather.weather?.isEmpty == false else {
                throw WeatherError.invalidPayload
            }
            let entry = CityForecast(query: name, response: weather, savedAt: Date())
            forecast = entry
            do {
                try JSONEncoder().encode(entry).write(to: file, options: [.atomic, .completeFileProtection])
            } catch {
                message = "查询成功，但未能保存到本机。"
            }
        } catch {
            message = "未能获取“\(name)”的天气，请检查城市名和网络后重试。"
        }
    }

    func clear() {
        guard !loading else { return }
        do {
            if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
            forecast = nil
            city = "合肥"
            message = nil
        } catch {
            message = "未能清除本机天气记录，请稍后重试。"
        }
    }
}

struct CityWeatherView: View {
    @Bindable var model: CityWeather
    @State private var city = ""
    @State private var showSettings = false
    @State private var searching = false

    var body: some View {
        VStack(spacing: 0) {
            if model.loading { ProgressView("正在查询天气...").padding() }
            if let message = model.message {
                Text(message).font(.subheadline).foregroundStyle(.secondary).padding()
            }
            if let saved = model.forecast {
                WeatherReport(snapshot: .init(response: saved.response, source: .remote, updatedAt: saved.savedAt),
                    preferences: .init(),
                    notice: "最近查询 · \(saved.savedAt.formatted(date: .abbreviated, time: .shortened))")
                .refreshable { await model.search() }
            } else if !model.loading {
                ContentUnavailableView {
                    Label("查询城市天气", systemImage: "cloud.sun.fill")
                } description: {
                    Text("可搜索城市或直接查询合肥。查询时仅将城市名发给 UAPIs（uapis.cn），服务可见网络 IP。最近一次结果保存在本机，无需定位。")
                } actions: {
                    Button("查询合肥天气") { search("合肥") }
                        .buttonStyle(.borderedProminent)
                        .accessibilityIdentifier("weather.hefei")
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .appBackground()
        .navigationTitle(model.forecast?.response.locationName ?? "天气")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .searchable(text: $city, isPresented: $searching, prompt: "输入城市名，如 合肥")
        .onSubmit(of: .search) { search(city) }
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button("天气设置", systemImage: "gearshape") { showSettings = true }
                Button("刷新天气", systemImage: "arrow.clockwise") { search(model.city) }
                    .disabled(model.loading)
            }
        }
        .sheet(isPresented: $showSettings) {
            NavigationStack { WeatherSettingsView() }
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
    }

    private func search(_ value: String) {
        guard !model.loading else { return }
        searching = false
        model.city = value
        Task { await model.search() }
    }
}
