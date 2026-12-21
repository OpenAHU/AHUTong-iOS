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
        let groups = Dictionary(grouping: snapshot.courses, by: \.weekday)
        let week = groups.keys.sorted().map { day in
            Self(day: day, courses: groups[day, default: []].sorted { $0.startPeriod < $1.startPeriod })
        }
        let remaining = week.compactMap { item -> Self? in
            guard item.day >= today else { return nil }
            guard item.day == today else { return item }
            let lessons = item.courses.filter { ($0.end(on: date) ?? .distantFuture) > date }
            return lessons.isEmpty ? nil : Self(day: today, courses: lessons)
        }
        if !remaining.isEmpty { return Array(remaining.prefix(limit)) }
        // Once the week is over, retain its last teaching days in chronological order.
        return Array(week.suffix(limit))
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
    var tint = AndroidThemeColor.defaultValue
    private var background: Color { dark ? Color(white: 0.08) : Color(red: 0.975, green: 0.97, blue: 0.992) }
    private var ink: Color { dark ? .white : Color(white: 0.10) }
    private var secondary: Color { ink.opacity(dark ? 0.76 : 0.69) }
    private var theme: Color { AndroidThemeColor.color(for: tint) }
    private var accent: Color {
        let rgb = AndroidThemeColor.rgbComponents(for: tint)
        let brightness = 0.2126 * rgb.red + 0.7152 * rgb.green + 0.0722 * rgb.blue
        let weight = dark ? min(0.76, 0.35 / max(0.01, 1 - brightness)) : min(0.9, 0.39 / max(0.01, brightness))
        let base = dark ? 1 - weight : 0
        return Color(red: base + weight * rgb.red, green: base + weight * rgb.green, blue: base + weight * rgb.blue)
    }

    static let campusCardURL = URL(string: "ahutong://payment-code")!
    private var today: Int { (ScheduleCalendar.campus.component(.weekday, from: date) + 5) % 7 + 1 }
    private var large: Bool { family == .systemLarge || family == .systemExtraLarge }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 4) {
                if manual && family != .systemSmall {
                    Image(systemName: "person.2.fill").font(.caption2).foregroundStyle(accent)
                        .accessibilityLabel("分享课表")
                }
                if snapshot.status == .ready || snapshot.status == .empty {
                    Text("第\(snapshot.currentWeek)周")
                        .font(.system(.subheadline, design: .rounded, weight: .bold)).monospacedDigit()
                } else {
                    Text("课表").font(.subheadline.bold())
                }
                Spacer(minLength: 1)
                #if !LOCAL_SCHEDULE
                Link(destination: Self.campusCardURL) {
                    HStack(spacing: 4) {
                        if family != .systemSmall { Image(systemName: "creditcard.fill") }
                        Text("校园卡")
                    }
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(accent)
                    .padding(.horizontal, family == .systemSmall ? 7 : 9)
                    .frame(minHeight: 26)
                    .background(theme.opacity(dark ? 0.24 : 0.13), in: Capsule())
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .fixedSize()
                .layoutPriority(1)
                .offset(x: 4, y: -4)
                .accessibilityHint("打开安大通校园卡付款码")
                #endif
            }
            .lineLimit(1)
            .minimumScaleFactor(0.75)
            switch snapshot.status {
            case .ready, .empty:
                if large { weeklyGrid }
                else if snapshot.courses.isEmpty { freeWeek }
                else { agenda }
            default: status
            }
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
        return HStack(alignment: .top, spacing: 10) {
            ForEach(days, id: \.day) { item in
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 4) {
                        Text(title(item.day)).foregroundStyle(item.day == today ? accent : secondary)
                        if let day = weekDate(item.day) {
                            Text(monthDay(day)).monospacedDigit().foregroundStyle(secondary)
                        }
                        if item.courses.count > 2 {
                            Text("共\(item.courses.count)门").foregroundStyle(secondary)
                        }
                    }.font(.caption2.bold()).lineLimit(1)
                    ForEach(item.courses.prefix(2)) { course in
                        let start = course.start(on: date)
                        let current = item.day == today && (start ?? .distantFuture) <= date &&
                            (course.end(on: date) ?? .distantPast) > date
                        HStack(spacing: 6) {
                            Capsule().fill(theme.opacity(current ? 1 : 0.48)).frame(width: 3)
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
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private func weekDate(_ day: Int) -> Date? {
        ScheduleCalendar.date(week: snapshot.currentWeek, weekday: day, currentWeek: snapshot.currentWeek, referenceDate: date)
    }

    private func monthDay(_ day: Date) -> String {
        let calendar = ScheduleCalendar.campus
        return "\(calendar.component(.month, from: day))/\(calendar.component(.day, from: day))"
    }

    private var freeWeek: some View {
        let small = family == .systemSmall
        return VStack(spacing: 6) {
            HStack(spacing: 0) {
                ForEach(1...7, id: \.self) { day in
                    if let dayDate = weekDate(day) {
                        let active = day == today
                        VStack(spacing: 5) {
                            Text(weekday(day)).font(.system(size: small ? 10 : 12, weight: .medium))
                                .minimumScaleFactor(0.7).lineLimit(1)
                                .foregroundStyle(active ? accent : secondary)
                            Text("\(ScheduleCalendar.campus.component(.day, from: dayDate))")
                                .font(.system(size: small ? 11 : 15, weight: .semibold, design: .rounded))
                                .monospacedDigit()
                                .frame(width: small ? 18 : 30, height: small ? 22 : 30)
                                .foregroundStyle(active ? accent : ink)
                                .background(theme.opacity(active ? 0.2 : 0), in: Capsule())
                        }
                        .frame(maxWidth: .infinity)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(Text("\(monthDay(dayDate)) 周\(weekday(day))，全天空闲"))
                    }
                }
            }
            if let first = weekDate(1), let last = weekDate(7) {
                Text("\(monthDay(first)) – \(monthDay(last)) · 全周空闲")
                    .font(.system(size: small ? 10 : 12, weight: .medium)).foregroundStyle(secondary)
                    .monospacedDigit().lineLimit(1).minimumScaleFactor(0.75)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var weeklyGrid: some View {
        let days = snapshot.courses.isEmpty || snapshot.courses.contains { $0.weekday > 5 } ? 1...7 : 1...5
        let periods = max(10, min(20, snapshot.courses.map(\.endPeriod).max() ?? 10))
        return VStack(spacing: 3) {
            HStack(spacing: 3) {
                Color.clear.frame(width: 13, height: 13)
                ForEach(days, id: \.self) { day in
                    VStack(spacing: 1) {
                        Text(weekday(day)).font(.system(size: 11, weight: .semibold))
                        if snapshot.courses.isEmpty, let date = weekDate(day) {
                            Text(monthDay(date)).font(.system(size: 10)).monospacedDigit()
                        }
                    }
                        .minimumScaleFactor(0.75).lineLimit(1)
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
                                .background(theme.opacity(day == today ? 0.29 : 0.14), in: RoundedRectangle(cornerRadius: 5))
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
        case .ready, .empty: ""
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
            Image(systemName: "calendar.badge.exclamationmark").font(.title2)
            Text(message).font(.caption).multilineTextAlignment(.center)
        }.foregroundStyle(secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    private func weekday(_ day: Int) -> String {
        let text = ["一", "二", "三", "四", "五", "六", "日"][max(1, min(7, day)) - 1]
        let dayDate = weekDate(day)
        guard let holiday = ScheduleHolidayCalendar.local(for: date)[dayDate] else { return text }
        return "\(text)·\(holiday.badge)"
    }
}
