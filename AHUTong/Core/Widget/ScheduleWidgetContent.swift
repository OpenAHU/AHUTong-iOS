import SwiftUI
import WidgetKit

extension ScheduleWidgetCourse {
    func start(on date: Date) -> Date? {
        guard let startMinute else { return ScheduleCalendar.startTime(period: startPeriod, on: date) }
        return ScheduleCalendar.campus.date(bySettingHour: startMinute / 60, minute: startMinute % 60, second: 0, of: date)
    }

    func end(on date: Date) -> Date? {
        guard let endMinute else { return ScheduleCalendar.endTime(period: endPeriod, on: date) }
        return ScheduleCalendar.campus.date(bySettingHour: endMinute / 60, minute: endMinute % 60, second: 0, of: date)
    }
}

enum ScheduleWidgetTimeline {
    // Update on the actual school bell, including custom GMIS class times.
    static func dates(source: ScheduleWidgetSnapshot, now: Date) -> [Date] {
        let calendar = ScheduleCalendar.campus
        let today = calendar.startOfDay(for: now)
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: today) ?? now.addingTimeInterval(86400)
        let limit = now.addingTimeInterval(86400)
        var changes: Set<Date> = [now, tomorrow, limit]
        for day in [today, tomorrow] {
            let weekday = (calendar.component(.weekday, from: day) + 5) % 7 + 1
            for course in source.resolved(at: day).courses where course.weekday == weekday {
                for time in [course.start(on: day), course.end(on: day)].compactMap({ $0 }) where time > now && time < limit {
                    changes.insert(time)
                }
            }
        }
        return changes.sorted()
    }
}

struct ScheduleWidgetAgenda: Sendable {
    let day: Int
    let courses: [ScheduleWidgetCourse]
    static func make(snapshot: ScheduleWidgetSnapshot, date: Date, limit: Int) -> [Self] {
        let today = (ScheduleCalendar.campus.component(.weekday, from: date) + 5) % 7 + 1
        let days = Array(today...7)
        return days.map { day in
            Self(day: day, courses: snapshot.courses.filter { course in
                course.weekday == day && (day != today || course.end(on: date).map { $0 > date } ?? true)
            }.sorted { $0.startPeriod < $1.startPeriod })
        }.filter { !$0.courses.isEmpty }.prefix(limit).map { $0 }
    }
}

/// Overlapping classes share a visible block instead of covering each other.
struct ScheduleWidgetBlock: Identifiable, Sendable {
    let courses: [ScheduleWidgetCourse]
    var id: String { courses.map(\.id).joined(separator: ":") }
    var start: Int { courses.map(\.startPeriod).min() ?? 1 }
    var end: Int { courses.map(\.endPeriod).max() ?? start }
    static func make(courses: [ScheduleWidgetCourse], day: Int) -> [Self] {
        var blocks: [Self] = []
        for course in courses.filter({ $0.weekday == day }).sorted(by: { $0.startPeriod < $1.startPeriod }) {
            if let last = blocks.last, course.startPeriod <= last.end {
                blocks[blocks.count - 1] = Self(courses: last.courses + [course])
            } else { blocks.append(Self(courses: [course])) }
        }
        return blocks
    }
}

struct ScheduleWidgetContent: View {
    let date: Date
    let snapshot: ScheduleWidgetSnapshot
    let family: WidgetFamily
    let dark: Bool
    let manual: Bool
    private var background: Color { dark ? Color(red: 0.065, green: 0.09, blue: 0.14) : Color(red: 0.96, green: 0.97, blue: 0.99) }
    private var ink: Color { dark ? Color(red: 0.94, green: 0.96, blue: 1) : Color(red: 0.07, green: 0.12, blue: 0.21) }
    private var secondary: Color { dark ? Color(red: 0.73, green: 0.79, blue: 0.88) : Color(red: 0.29, green: 0.35, blue: 0.45) }
    private var accent: Color { dark ? Color(red: 0.55, green: 0.77, blue: 1) : Color(red: 0.12, green: 0.34, blue: 0.72) }
    private var today: Int { (ScheduleCalendar.campus.component(.weekday, from: date) + 5) % 7 + 1 }
    private var large: Bool { family == .systemLarge || family == .systemExtraLarge }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 5) {
                if manual {
                    Image(systemName: "person.2.fill").foregroundStyle(accent)
                        .accessibilityLabel("分享课表")
                }
                Text(large ? "本周课表" : "接下来").font(.system(.subheadline, design: .rounded, weight: .bold))
                Spacer(minLength: 1)
                if snapshot.status == .ready || snapshot.status == .empty {
                    Text("第\(snapshot.currentWeek)周").font(.caption2.weight(.semibold)).monospacedDigit()
                        .foregroundStyle(accent).padding(.horizontal, 6).padding(.vertical, 3)
                        .background(accent.opacity(0.1), in: Capsule())
                }
            }
            .lineLimit(1)
            .minimumScaleFactor(0.75)
            if snapshot.status == .ready {
                if large { weeklyGrid } else { agenda }
            } else { status }
        }
        .foregroundStyle(ink)
        .containerBackground(background, for: .widget)
        #if LOCAL_SCHEDULE
        .widgetURL(URL(string: "ahutong-local://schedule"))
        #else
        .widgetURL(URL(string: "ahutong://schedule"))
        #endif
    }

    private func title(_ day: Int) -> String {
        if day == today { return "今天" }
        if day == today + 1 { return "明天" }
        return "周" + weekday(day)
    }

    private var agenda: some View {
        let days = ScheduleWidgetAgenda.make(snapshot: snapshot, date: date, limit: family == .systemSmall ? 1 : 2)
        return HStack(alignment: .top, spacing: 12) {
            ForEach(days, id: \.day) { item in
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 4) {
                        Text(title(item.day)).foregroundStyle(item.day == today ? accent : secondary)
                        if item.courses.count > 2 {
                            Text("共\(item.courses.count)门").foregroundStyle(secondary)
                        }
                    }.font(.caption2.bold()).lineLimit(1)
                    ForEach(item.courses.prefix(2)) { course in
                        let start = course.start(on: date)
                        let current = item.day == today && (start ?? .distantFuture) <= date && course.end(on: date) != nil
                        HStack(spacing: 6) {
                            Capsule().fill(accent.opacity(current ? 1 : 0.4)).frame(width: 3)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(course.name).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                                HStack(spacing: 4) {
                                    if current {
                                        Text("上课中").foregroundStyle(accent)
                                    } else if let start {
                                        let time = ScheduleCalendar.campus.dateComponents([.hour, .minute], from: start)
                                        Text(String(format: "%02d:%02d", time.hour ?? 0, time.minute ?? 0)).monospacedDigit()
                                    } else {
                                        Text("第\(course.startPeriod)节")
                                    }
                                    Text(ScheduleTextFormatter.shortLocation(course.location)).truncationMode(.head)
                                }.lineLimit(1).font(.system(size: 11)).foregroundStyle(secondary).minimumScaleFactor(0.85)
                            }
                        }
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityElement(children: .combine)
                    }
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if days.isEmpty {
                Label("本周课程已结束", systemImage: "checkmark.circle")
                    .font(.subheadline).foregroundStyle(secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private var weeklyGrid: some View {
        let days = snapshot.courses.contains { $0.weekday > 5 } ? 1...7 : 1...5
        let periods = max(10, min(20, snapshot.courses.map(\.endPeriod).max() ?? 10))
        return VStack(spacing: 3) {
            HStack(spacing: 3) {
                Color.clear.frame(width: 13, height: 13)
                ForEach(days, id: \.self) { day in
                    Text(weekday(day)).font(.system(size: 11, weight: .semibold)).lineLimit(1)
                        .frame(maxWidth: .infinity).padding(.vertical, 2)
                        .foregroundStyle(day == today ? accent : secondary)
                        .background(accent.opacity(day == today ? 0.12 : 0), in: Capsule())
                }
            }
            GeometryReader { proxy in
                let row = max(0, proxy.size.height / CGFloat(periods))
                HStack(alignment: .top, spacing: 3) {
                    VStack(spacing: 0) {
                        ForEach(1...periods, id: \.self) { period in
                            Text("\(period)").font(.system(size: 8)).foregroundStyle(secondary).frame(height: row)
                        }
                    }.frame(width: 13)
                    ForEach(days, id: \.self) { day in
                        ZStack(alignment: .top) {
                            VStack(spacing: 0) {
                                ForEach(1...periods, id: \.self) { _ in
                                    Rectangle().fill(day == today ? accent.opacity(0.08) : secondary.opacity(0.045)).frame(height: max(0, row - 1)).padding(.bottom, 1)
                                }
                            }
                            ForEach(ScheduleWidgetBlock.make(courses: snapshot.courses, day: day)) { block in
                                let height = CGFloat(block.end - block.start + 1) * row
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(block.courses.map(\.name).joined(separator: " / "))
                                        .font(.system(size: 10, weight: .semibold)).lineLimit(height >= 44 ? 2 : 1)
                                        .fixedSize(horizontal: false, vertical: true)
                                    if height >= 31 {
                                        Text(block.courses.count > 1 ? "\(block.courses.count)门重叠" : ScheduleTextFormatter.shortLocation(block.courses[0].location))
                                            .font(.system(size: 9, design: .rounded)).lineLimit(1)
                                            .allowsTightening(true).minimumScaleFactor(0.70).truncationMode(.head).foregroundStyle(secondary)
                                    }
                                    Spacer(minLength: 0)
                                }
                                .padding(.horizontal, 2).padding(.vertical, height < 22 ? 0 : 2)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .frame(height: max(0, CGFloat(block.end - block.start + 1) * row - 2), alignment: .top)
                                .background(accent.opacity(day == today ? 0.24 : 0.13), in: RoundedRectangle(cornerRadius: 5))
                                .clipped()
                                .offset(y: CGFloat(block.start - 1) * row)
                                .accessibilityLabel(Text(blockLabel(block, day: day)))
                            }
                        }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    }
                }
            }
        }
    }
    private func blockLabel(_ block: ScheduleWidgetBlock, day: Int) -> String {
        let details: [String] = block.courses.map { course in course.name + "，" + course.location }
        let period = String(block.start) + "至" + String(block.end) + "节"
        return "周" + weekday(day) + "，" + period + "，" + details.joined(separator: "；")
    }

    private var status: some View {
        let message: String = switch snapshot.status {
        case .ready: ""
        case .empty: "本周暂无课程"
        case .signedOut: "打开安大通同步课表"
        #if LOCAL_SCHEDULE
        case .expired: manual ? "请重新导入本学期的课表" : "打开安大通校准教学周"
        #else
        case .expired: manual ? "请重新导入本学期的课表" : "请打开安大通，更新本学期的课表"
        #endif
        #if LOCAL_SCHEDULE
        case .sharingUnavailable: "请打开安大通检查课表同步。"
        #else
        case .sharingUnavailable: "请到「课表设置 → 共享课表」生成分享码。"
        #endif
        case .invalidImport: "分享码无效或已过期，请重新导入。"
        case .importUnavailable: "分享课表暂时无法载入，稍后重试。"
        }
        return VStack(spacing: 8) {
            Image(systemName: snapshot.status == .empty ? "calendar.badge.checkmark" : "calendar.badge.exclamationmark").font(.title2)
            Text(message).font(.caption).multilineTextAlignment(.center)
        }.foregroundStyle(secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    private func weekday(_ day: Int) -> String {
        let text = ["一", "二", "三", "四", "五", "六", "日"][max(1, min(7, day)) - 1]
        let dayDate = ScheduleCalendar.date(week: 1, weekday: day, currentWeek: 1, referenceDate: date)
        guard let holiday = ScheduleHolidayCalendar.local(for: date)[dayDate] else { return text }
        return "\(text)·\(holiday.badge)"
    }
}
