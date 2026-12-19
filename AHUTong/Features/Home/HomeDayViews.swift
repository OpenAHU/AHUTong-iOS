import SwiftUI

struct HomeCourseSummary: Equatable {
    let title: String
    let headline: String
    let detail: String
    let focusedCourseID: String?

    fileprivate static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.timeZone = ScheduleCalendar.campus.timeZone
        formatter.dateFormat = "MM-dd / EE"
        return formatter
    }()

    static func make(courses: [Course], now: Date, calendar: Calendar = .current) -> Self {
        let components = calendar.dateComponents([.hour, .minute], from: now)
        let currentMinutes = (components.hour ?? 0) * 60 + (components.minute ?? 0)
        let current = courses.first { range(for: $0).contains(currentMinutes) }
        let next = courses.first { currentMinutes < range(for: $0).lowerBound }
        let focused = current ?? next

        guard let focused else {
            return Self(title: "今日课程", headline: "已全部上完", detail: "准备您自己的安排吧", focusedCourseID: nil)
        }

        if current != nil {
            let duration = range(for: focused).upperBound - currentMinutes
            return Self(
                title: "正在上课",
                headline: focused.name,
                detail: "距下课还有 \(durationText(duration))",
                focusedCourseID: focused.courseID
            )
        }

        let duration = range(for: focused).lowerBound - currentMinutes
        return Self(
            title: "下节课是",
            headline: focused.name,
            detail: "还有 \(durationText(duration))，在 \(focused.location)",
            focusedCourseID: focused.courseID
        )
    }

    static func range(for course: Course) -> ClosedRange<Int> {
        if let start = course.startMinute, let end = course.endMinute { return start...end }
        let start = timetable[course.startPeriod]?.lowerBound ?? 0
        let end = timetable[course.endPeriod]?.upperBound ?? start
        return start...end
    }

    private static let timetable: [Int: ClosedRange<Int>] = [
        1: 480...525, 2: 530...575, 3: 590...635, 4: 640...685,
        5: 690...735, 6: 840...885, 7: 890...935, 8: 950...995,
        9: 1_000...1_045, 10: 1_050...1_095, 11: 1_140...1_185,
        12: 1_190...1_235, 13: 1_240...1_285, 14: 1_290...1_335
    ]

    private static func durationText(_ minutes: Int) -> String {
        if minutes.isMultiple(of: 60) { return "\(minutes / 60)小时整" }
        if minutes > 60 { return "\(minutes / 60)小时\(minutes % 60)分钟" }
        return "\(minutes)分钟"
    }
}

enum HomeCourseTimelineState: Equatable, Sendable {
    case completed
    case ongoing
    case upcoming
}

enum HomeCourseTimeline {
    static func states(
        for courses: [Course],
        now: Date,
        calendar: Calendar = .current
    ) -> [HomeCourseTimelineState] {
        let components = calendar.dateComponents([.hour, .minute], from: now)
        let currentMinutes = (components.hour ?? 0) * 60 + (components.minute ?? 0)
        return courses.map { course in
            let range = HomeCourseSummary.range(for: course)
            if range.contains(currentMinutes) { return .ongoing }
            if currentMinutes > range.upperBound { return .completed }
            return .upcoming
        }
    }
}

struct HomeDayHeader<Weather: View>: View {
    @ObservedObject private var holidays = ScheduleHolidayStore.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let referenceDate: Date
    let summary: HomeCourseSummary
    let refreshAnimation: Int
    let onOpenSchedule: () -> Void
    @ViewBuilder let weather: Weather

    var body: some View {
        VStack(alignment: .leading, spacing: 32) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(HomeCourseSummary.dateFormatter.string(from: referenceDate)).font(.body)
                    if let holiday = holidays.calendar[referenceDate] {
                        Label(holiday.title, systemImage: "calendar")
                            .font(.caption.bold())
                            .foregroundStyle(holiday.isOffDay ? Color.red : Color.blue)
                            .accessibilityHint(holiday.notice)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .task(id: ScheduleCalendar.campus.startOfDay(for: referenceDate)) {
                    await holidays.loadMissing(for: [referenceDate, referenceDate.addingTimeInterval(21 * 86400)])
                }
                weather
            }
            .padding(.leading, 32)
            .padding(.trailing, 16)
            .padding(.top, 8)
            VStack(alignment: .leading, spacing: 8) {
                Text(summary.title).font(.body.bold()).accessibilityIdentifier("screen.home")
                Text(summary.headline)
                    .font(.system(size: 40, weight: .bold)).lineLimit(2)
                    .padding(.leading, summary.focusedCourseID == nil ? 0 : 8)
                    .overlay(alignment: .leading) {
                        if summary.focusedCourseID != nil {
                            Rectangle().fill(Color(red: 100 / 255, green: 122 / 255, blue: 190 / 255)).frame(width: 4)
                        }
                    }
                Text(summary.detail).font(.body).lineLimit(1)
                    .nativeNumericTransition(value: summary.detail, countsDown: true)
                    .accessibilityIdentifier("home.course-countdown")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .phaseAnimator([false, true], trigger: refreshAnimation) { content, contracted in
                content.scaleEffect(reduceMotion || !contracted ? 1 : 0.95, anchor: .leading)
            } animation: { contracted in
                reduceMotion ? nil : .spring(response: contracted ? 0.22 : 0.4, dampingFraction: 0.75)
            }
            .padding(.horizontal, 32)
            .contentShape(Rectangle())
            .onTapGesture(perform: onOpenSchedule)
            .accessibilityHint("打开完整课表")
        }
    }
}

struct HomeDayCourses: View {
    @Environment(\.colorScheme) private var colorScheme
    let todayCourses: [Course]
    let referenceDate: Date
    let onOpenSchedule: () -> Void

    var body: some View {
        Button(action: onOpenSchedule) {
            AndroidCard(radius: 32) {
                let states = HomeCourseTimeline.states(
                    for: todayCourses,
                    now: referenceDate
                )
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(todayCourses.indices, id: \.self) { index in
                        let course = todayCourses[index]
                        let state = states[index]
                        HStack(spacing: 16) {
                            HomeCourseTimelineIndicator(
                                state: state,
                                isFirst: index == todayCourses.startIndex,
                                isLast: index == todayCourses.index(before: todayCourses.endIndex)
                            )
                            Text("\(course.startPeriod) - \(course.endPeriod)")
                                .frame(width: 52, alignment: .leading)
                            Text(course.name)
                                .fontWeight(state == .ongoing ? .bold : .medium)
                                .lineLimit(1)
                            Spacer()
                            Text(shortLocation(course.location))
                                .foregroundStyle(state == .ongoing ? .primary : .secondary)
                                .lineLimit(1)
                        }
                        .frame(minHeight: 40)
                        .padding(.horizontal, 8)
                        .background(
                            state == .ongoing
                                ? AndroidParityPalette.primaryContainer(colorScheme)
                                : .clear,
                            in: Capsule()
                        )
                    }
                }
                .padding(16)
            }
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 16)
        .accessibilityIdentifier("home.today-courses")
    }
}

private struct HomeCourseTimelineIndicator: View {
    let state: HomeCourseTimelineState
    let isFirst: Bool
    let isLast: Bool

    private let active = Color(red: 100 / 255, green: 122 / 255, blue: 190 / 255)

    var body: some View {
        VStack(spacing: 0) {
            Rectangle()
                .fill(state == .upcoming ? Color.secondary.opacity(0.4) : active)
                .frame(width: state == .upcoming ? 1 : 2)
                .opacity(isFirst ? 0 : 1)
            Group {
                if state == .upcoming {
                    Circle()
                        .stroke(Color.secondary.opacity(0.65), lineWidth: 2)
                } else {
                    Circle().fill(active)
                }
            }
            .frame(width: state == .ongoing ? 10 : 8, height: state == .ongoing ? 10 : 8)
            Rectangle()
                .fill(state == .completed ? active : Color.secondary.opacity(0.4))
                .frame(width: state == .completed ? 2 : 1)
                .opacity(isLast ? 0 : 1)
        }
        .frame(width: 12, height: 40)
        .accessibilityHidden(true)
    }
}

struct HomeTextWidgetCard: View {
    @Environment(\.colorScheme) private var colorScheme
    let title: String

    var body: some View {
        Text(title)
            .font(.headline.bold())
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.horizontal, 16)
            .componentSurface(24, fill: AndroidParityPalette.surface(colorScheme))
    }
}

struct HomeWeatherCard: View {
    @Environment(\.colorScheme) private var colorScheme
    let weather: WeatherResponse
    let configuration: WeatherHomeConfiguration

    var body: some View {
        AndroidCard(radius: 20, background: AndroidParityPalette.primaryContainer(colorScheme)) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    if configuration.showLocation {
                        Text(weather.locationName).font(.caption).foregroundStyle(.secondary)
                    }
                    HStack(alignment: .bottom, spacing: 8) {
                        if configuration.showTemperature {
                            Text(weather.temperature.map { "\(Int($0.rounded()))°" } ?? "--")
                                .font(.system(size: 32, weight: .light))
                                .nativeNumericTransition(value: weather.temperature)
                        }
                        if configuration.showCondition {
                            Text(weather.weather ?? "").font(.body)
                        }
                    }
                    Text(HomeWeatherPresentation.detail(
                        weather: weather,
                        showsAirQuality: configuration.showAirQuality
                    ))
                        .font(.caption2).foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "cloud.sun.fill").font(.system(size: 34)).foregroundStyle(.orange)
            }
            .padding(16)
        }
        .padding(.horizontal, 16)
    }
}

struct CompactHomeWeatherCard: View {
    let weather: WeatherResponse

    var body: some View {
        HStack(spacing: 6) {
            Text(HomeWeatherPresentation.glyph(weather))
                .font(.system(size: 19))
            VStack(alignment: .leading, spacing: 0) {
                Text(weather.temperature.map { "\(Int($0.rounded()))°" } ?? "--°")
                    .font(.system(size: 17, weight: .bold))
                    .nativeNumericTransition(value: weather.temperature)
                Text(weather.weather ?? "天气")
                    .font(.caption2)
                    .lineLimit(1)
            }
            VStack(alignment: .trailing, spacing: 0) {
                ForEach(HomeWeatherPresentation.metricLines(weather), id: \.self) {
                    Text($0).font(.system(size: 10, weight: .medium)).lineLimit(1)
                }
            }
        }
        .padding(.horizontal, 10)
        .frame(minWidth: 154, maxWidth: 178, minHeight: 44, maxHeight: 44)
        .componentSurface(18, fill: Color.primary.opacity(0.055))
    }
}

enum HomeWeatherPresentation {
    static func detail(weather: WeatherResponse, showsAirQuality: Bool) -> String {
        let wind = "\(weather.windDirection ?? "") \(weather.windPower ?? "")"
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard showsAirQuality else { return wind }
        return "\(wind)\(wind.isEmpty ? "" : " · ")空气\(weather.aqi.map(String.init) ?? "--")"
    }

    static func metricLines(_ weather: WeatherResponse) -> [String] {
        let nextSix = Array((weather.hourlyForecast ?? []).prefix(6))
        let probability = nextSix.compactMap(\.probabilityOfPrecipitation).max()
        let rainWords = ["雨", "雪", "雹"]
        let hasRain = [weather.weather, weather.forecast?.first?.weatherDay, weather.forecast?.first?.weatherNight]
            .compactMap { $0 }
            .contains { value in rainWords.contains { value.contains($0) } }
            || nextSix.contains { hour in
                guard let value = hour.weather else { return false }
                return rainWords.contains { value.contains($0) }
        }
        let rain = probability.map { "雨 \($0)%" } ?? (hasRain ? "雨 --" : nil)
        let ultraviolet: String?
        if let currentValue = weather.ultraviolet {
            ultraviolet = "UV \(Int(currentValue.rounded()))"
        } else if let hourlyValue = weather.hourlyForecast?.first?.ultravioletIndex {
            ultraviolet = "UV \(hourlyValue.formatted())"
        } else if let dailyValue = weather.forecast?.first?.ultravioletIndex {
            ultraviolet = "UV \(dailyValue.formatted())"
        } else {
            ultraviolet = nil
        }
        let fallback = weather.humidity.map { "湿 \($0)%" } ?? weather.windPower.map { "风 \($0)" }
        return [rain, ultraviolet, fallback].compactMap { $0 }.prefix(2).map { $0 }
    }

    static func glyph(_ weather: WeatherResponse) -> String {
        let code = Int(weather.weatherCode ?? weather.weatherIcon ?? "")
        let text = weather.weather ?? ""
        if (code.map { [100, 150].contains($0) } ?? false) || text.contains("晴") { return "☀" }
        if (code.map { (101...103).contains($0) || (151...153).contains($0) } ?? false)
            || ["多云", "少云", "云"].contains(where: text.contains) { return "⛅" }
        if (code.map { [104, 154].contains($0) } ?? false) || text.contains("阴") { return "☁" }
        if (code.map { (300...399).contains($0) } ?? false)
            || ["雨", "雹"].contains(where: text.contains) { return "☔" }
        if (code.map { (400...499).contains($0) } ?? false) || text.contains("雪") { return "❄" }
        if (code.map { (500...515).contains($0) } ?? false)
            || ["雾", "霾", "沙", "尘"].contains(where: text.contains) { return "≋" }
        if (code.map { (200...213).contains($0) } ?? false) || text.contains("风") { return "↝" }
        return "☁"
    }
}

private func shortLocation(_ value: String) -> String {
    value.replacingOccurrences(of: "博学北楼", with: "博北")
        .replacingOccurrences(of: "博学南楼", with: "博南")
        .replacingOccurrences(of: "笃行北楼", with: "笃北")
        .replacingOccurrences(of: "笃行南楼", with: "笃南")
        .replacingOccurrences(of: "互联大楼", with: "互楼")
}
