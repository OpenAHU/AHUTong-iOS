import SwiftUI

/// A section uses its full row. Breaks, including lunch, only advance through the row gap.
enum ScheduleClock {
    static let key = "schedule.now-line"
    static let starts = [480, 530, 590, 640, 690, 840, 890, 950, 1000, 1050, 1140, 1190, 1240, 1290]

    static func periods(_ count: Int, courses: [Course]) -> [Range<Int>] {
        var rows = starts.prefix(count).map { $0..<($0 + 45) }
        let own = courses.filter { !$0.isShared }
        for course in (own.isEmpty ? courses : own) {
            guard let start = course.startMinute, let end = course.endMinute,
                  course.startPeriod > 0, course.duration > 0, course.endPeriod <= count else { continue }
            let step = (end - start + 5) / course.duration
            guard step > 5 else { continue }
            for i in 0..<course.duration {
                let index = course.startPeriod - 1 + i
                let from = start + i * step
                let until = i == course.duration - 1 ? end : from + step - 5
                while rows.count <= index { rows.append(0..<0) }
                rows[index] = from..<until
            }
        }
        return rows
    }

    static func offset(at minute: Int, in rows: [Range<Int>], rowHeight: CGFloat = 48, gap: CGFloat = 4) -> CGFloat? {
        guard minute >= 0 else { return nil }
        var last = 0
        var bottom: CGFloat = 0
        for (index, time) in rows.enumerated() where !time.isEmpty {
            let top = gap + CGFloat(index) * (rowHeight + gap)
            if minute < time.lowerBound {
                return bottom + (top - bottom) * CGFloat(minute - last) / CGFloat(time.lowerBound - last)
            }
            if time.contains(minute) {
                return top + rowHeight * CGFloat(minute - time.lowerBound) / CGFloat(time.count)
            }
            bottom = top + rowHeight
            last = time.upperBound
        }
        return nil
    }
}

struct ScheduleNowLine: View {
    let rows: [Range<Int>]
    let width: CGFloat
    let color: Color

    var body: some View {
        TimelineView(.everyMinute) { context in
            let clock = ScheduleCalendar.campus.dateComponents([.hour, .minute], from: context.date)
            let minute = (clock.hour ?? 0) * 60 + (clock.minute ?? 0)
            if let y = ScheduleClock.offset(at: minute, in: rows) {
                Capsule().fill(color)
                    .frame(width: width, height: 2)
                    .overlay(alignment: .leading) { Circle().fill(color).frame(width: 7, height: 7) }
                    .shadow(color: .white.opacity(0.7), radius: 1)
                    .offset(y: 63 + y)
                    .accessibilityLabel("当前时间 \(ScheduleWeekGrid.clock(minute))")
                    .accessibilityIdentifier("schedule.now-line")
            }
        }
        .allowsHitTesting(false)
    }
}
