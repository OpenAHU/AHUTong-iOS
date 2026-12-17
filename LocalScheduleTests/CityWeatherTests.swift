import XCTest
@testable import LocalSchedule

private struct SavedWeather: WeatherRemoteDataSource {
    var offline: Bool = false
    func fetchWeather(query: WeatherQuery) async throws -> WeatherResponse {
        guard !offline, query == .city("合肥") else { throw URLError(.notConnectedToInternet) }
        return try JSONDecoder().decode(WeatherResponse.self, from: Data(#"{"city":"合肥","weather":"晴","temperature":22}"#.utf8))
    }
}

@MainActor
final class CityWeatherTests: XCTestCase {
    func testFractionalUVDoesNotDiscardTheForecast() throws {
        let json = #"{"temperature":1,"forecast":[{"uv_index":1}],"hourly_forecast":[{"uv_index":0.7}]}"#
        let weather = try JSONDecoder().decode(WeatherResponse.self, from: Data(json.utf8))
        XCTAssertEqual(weather.forecast?.first?.ultravioletIndex, 1)
        XCTAssertEqual(weather.hourlyForecast?.first?.ultravioletIndex, 0.7)
    }

    func testOnlyExplicitSearchSavesResultAndFailureKeepsOriginalCity() async throws {
        let file = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let first = CityWeather(file: file, remote: SavedWeather())
        XCTAssertNil(first.forecast)
        first.city = " 合肥 "
        await first.search()
        XCTAssertEqual(first.forecast?.response.temperature, 22)
        let second = CityWeather(file: file, remote: SavedWeather(offline: true))
        XCTAssertEqual(second.forecast?.query, "合肥")
        second.city = "北京"
        await second.search()
        XCTAssertNotNil(second.message)
        XCTAssertEqual(second.forecast?.response.city, "合肥")
        second.clear()
        XCTAssertNil(second.forecast)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }
}
