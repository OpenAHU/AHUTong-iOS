import Foundation

private struct WeatherCacheEntry: Codable, Sendable {
    let response: WeatherResponse
    let updatedAt: Date
}

struct WeatherRepository: Sendable {
    private let remote: any WeatherRemoteDataSource
    private let cache: any DataStore

    init(remote: any WeatherRemoteDataSource, cache: any DataStore) {
        self.remote = remote
        self.cache = cache
    }

    static func live() -> WeatherRepository {
        WeatherRepository(remote: UAPIsWeatherRemote(), cache: AppPersistence.migratingFileCache())
    }

    func load(
        query: WeatherQuery,
        onCached: (@MainActor @Sendable (WeatherSnapshot) -> Void)? = nil
    ) async throws -> WeatherSnapshot {
        let key = "weather.response.\(query.cacheKey)"
        let cached = await loadCacheRecoveringCorruption(key: key).flatMap { entry in
            entry.response.isMeaningful
                ? WeatherSnapshot(response: entry.response, source: .staleCache, updatedAt: entry.updatedAt)
                : nil
        }
        if let cached { await onCached?(cached) }
        do {
            let response = try await remote.fetchWeather(query: query)
            guard response.isMeaningful else { throw WeatherError.invalidPayload }
            let entry = WeatherCacheEntry(response: response, updatedAt: Date())
            // A disk write failure must not replace live data with an older forecast.
            try? await cache.set(JSONEncoder().encode(entry), forKey: key)
            return WeatherSnapshot(response: response, source: .remote, updatedAt: entry.updatedAt)
        } catch {
            if let cached { return cached }
            throw error
        }
    }

    private func loadCacheRecoveringCorruption(key: String) async -> WeatherCacheEntry? {
        do {
            guard let data = try await cache.data(forKey: key) else { return nil }
            return try JSONDecoder().decode(WeatherCacheEntry.self, from: data)
        } catch {
            try? await cache.removeValue(forKey: key)
            return nil
        }
    }
}

struct WeatherPreferencesStore: Sendable {
    private let store: any DataStore
    private let key = "weather.display-preferences.v1"

    init(store: any DataStore = AppPersistence.migratingDefaults()) {
        self.store = store
    }

    func load() async -> WeatherDisplayPreferences {
        if (try? await store.data(forKey: key)) != nil {
            // Android 3.2 no longer exposes per-section controls for the
            // weather page. Remove the retired value so users who disabled a
            // section in an older build do not get permanently hidden data.
            try? await store.removeValue(forKey: key)
        }
        return WeatherDisplayPreferences()
    }

    func save(_: WeatherDisplayPreferences) async throws {
        try await store.removeValue(forKey: key)
    }
}
