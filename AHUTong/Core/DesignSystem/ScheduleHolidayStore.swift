import SwiftUI
import WidgetKit

@MainActor
final class ScheduleHolidayStore: ObservableObject {
    static let shared = ScheduleHolidayStore()
    @Published private(set) var calendar = ScheduleHolidayCalendar.local(for: Date())
    private var attempted: [Int: Date] = [:]

    func removeDownloads() throws {
        calendar = .bundled
        attempted.removeAll()
        let directory = ScheduleHolidayCalendar.cacheURL(0).deletingLastPathComponent()
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        for url in files where url.lastPathComponent.range(of: #"^holiday-cn-\d{4}\.json$"#, options: .regularExpression) != nil {
            try FileManager.default.removeItem(at: url)
        }
    }

    /// Published years are usable offline. Only request a missing year, without campus cookies.
    func loadMissing(for dates: [Date]) async {
        #if !LOCAL_SCHEDULE
        guard !AppRuntime.usesIsolatedUITestStorage else { return }
        for year in ScheduleHolidayCalendar.years(for: dates).sorted() where !calendar.years.contains(year) {
            if let last = attempted[year], (0..<3600).contains(Date().timeIntervalSince(last)) { continue }
            attempted[year] = Date()
            for base in ["https://cdn.jsdelivr.net/gh/NateScarlet/holiday-cn@master",
                         "https://raw.githubusercontent.com/NateScarlet/holiday-cn/master"] {
                guard let url = URL(string: "\(base)/\(year).json") else { continue }
                var request = URLRequest(url: url, timeoutInterval: 8)
                request.httpShouldHandleCookies = false
                do {
                    let (data, response) = try await URLSessionTransport().data(for: request)
                    try Task.checkCancellation()
                    guard response.statusCode == 200, data.count <= 128 * 1024 else { continue }
                    let record = try JSONDecoder().decode(ScheduleHolidayCalendar.Year.self, from: data)
                    guard calendar.insert(record, expected: year) else { continue }
                    try? data.write(to: ScheduleHolidayCalendar.cacheURL(year), options: .atomic)
                    WidgetCenter.shared.reloadAllTimelines()
                    break
                } catch {
                    if Task.isCancelled { attempted[year] = nil; return }
                }
            }
        }
        #endif
    }
}
