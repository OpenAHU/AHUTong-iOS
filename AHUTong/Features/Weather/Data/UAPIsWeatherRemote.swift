import Foundation

protocol WeatherRemoteDataSource: Sendable {
    func fetchWeather(query: WeatherQuery) async throws -> WeatherResponse
}

struct UAPIsWeatherRemote: WeatherRemoteDataSource {
    static let endpoint = URL(string: "https://uapis.cn/api/v1/misc/weather")!

    private let transport: any NetworkTransport

    init(transport: any NetworkTransport = URLSessionTransport()) {
        self.transport = transport
    }

    func fetchWeather(query: WeatherQuery) async throws -> WeatherResponse {
        guard var components = URLComponents(
            url: Self.endpoint,
            resolvingAgainstBaseURL: false
        ) else {
            throw NetworkError.invalidURL
        }

        var queryItems = [
            URLQueryItem(name: "extended", value: "true"),
            URLQueryItem(name: "indices", value: "true"),
            URLQueryItem(name: "forecast", value: "true"),
            URLQueryItem(name: "hourly", value: "true"),
            URLQueryItem(name: "lang", value: "zh")
        ]
        switch query {
        case .ip:
            break
        case let .city(city):
            let normalized = city.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !normalized.isEmpty else { throw WeatherError.blankCity }
            queryItems.append(URLQueryItem(name: "city", value: normalized))
        case let .adcode(adcode):
            queryItems.append(URLQueryItem(name: "adcode", value: adcode))
        }
        components.queryItems = queryItems
        guard let url = components.url else { throw NetworkError.invalidURL }

        var request = URLRequest(url: url)
        request.timeoutInterval = 30
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("AHUTong-iOS/0.1", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await transport.data(for: request)
        guard (200..<300).contains(response.statusCode) else {
            throw NetworkError.unacceptableStatusCode(response.statusCode)
        }
        do {
            let weather = try JSONDecoder().decode(WeatherResponse.self, from: data)
            guard weather.isMeaningful else { throw WeatherError.invalidPayload }
            return weather
        } catch let error as WeatherError {
            throw error
        } catch {
            throw NetworkError.decodingFailed
        }
    }
}
