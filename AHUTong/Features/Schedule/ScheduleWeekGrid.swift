import SwiftUI

struct ScheduleWeekNavigation {
    static let validWeeks = 1...20

    static func clamped(_ week: Int) -> Int {
        min(max(week, validWeeks.lowerBound), validWeeks.upperBound)
    }

    static func courseIdentifier(courseID: String, week: Int, selectedWeek: Int) -> String {
        week == selectedWeek
            ? "schedule.course.\(courseID)"
            : "schedule.course.\(courseID).week.\(week)"
    }
}

struct ScheduleOverviewGroup: Equatable, Identifiable {
    let weekday: Int
    let startPeriod: Int
    let duration: Int
    let courses: [Course]

    var id: String { "\(weekday)-\(startPeriod)-\(duration)" }
}

enum ScheduleOverviewLayout {
    /// Merge intersecting spans before splitting the block, including partial overlaps.
    static func parallelGroups(for courses: [Course]) -> [ScheduleOverviewGroup] {
        var result = [ScheduleOverviewGroup]()
        var members = [Course]()
        var end = 0
        func appendBlock() {
            guard let first = members.first else { return }
            result.append(.init(weekday: first.weekday, startPeriod: first.startPeriod,
                                duration: end - first.startPeriod + 1,
                                courses: members.filter { !$0.isShared } + members.filter(\.isShared)))
        }
        for course in courses.sorted(by: { ($0.weekday, $0.startPeriod) < ($1.weekday, $1.startPeriod) }) {
            if course.weekday != members.first?.weekday || course.startPeriod > end {
                appendBlock()
                members.removeAll(keepingCapacity: true)
                end = 0
            }
            members.append(course)
            end = max(end, course.endPeriod)
        }
        appendBlock()
        return result
    }

    private struct Slot: Hashable {
        let weekday: Int
        let startPeriod: Int
        let duration: Int
    }

    static func groups(for courses: [Course]) -> [ScheduleOverviewGroup] {
        Dictionary(grouping: courses) {
            Slot(weekday: $0.weekday, startPeriod: $0.startPeriod, duration: $0.duration)
        }
        .map { slot, courses in
            ScheduleOverviewGroup(
                weekday: slot.weekday,
                startPeriod: slot.startPeriod,
                duration: slot.duration,
                courses: courses.sorted {
                    if $0.startWeek != $1.startWeek { return $0.startWeek < $1.startWeek }
                    if $0.endWeek != $1.endWeek { return $0.endWeek < $1.endWeek }
                    return $0.name.localizedStandardCompare($1.name) == .orderedAscending
                }
            )
        }
        .sorted {
            if $0.weekday != $1.weekday { return $0.weekday < $1.weekday }
            if $0.startPeriod != $1.startPeriod { return $0.startPeriod < $1.startPeriod }
            return $0.duration < $1.duration
        }
    }
}

enum ScheduleToolbarLayout {
    static func width(in available: CGFloat, regular: Bool) -> CGFloat {
        min(560, max(44, available - (regular && available >= 520 ? 236 : 184)))
    }
}

struct ScheduleWeekToolbar: ToolbarContent {
    let weekWidth: CGFloat
    let presentation: ScheduleWeekPresentation
    @Binding var selectedWeek: Int
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.componentGlass) private var componentGlass
    @ScaledMetric(relativeTo: .headline) private var weekIndicatorSize: CGFloat = 44
    @AppStorage("theme.color", store: AppRuntime.sessionDefaults) private var theme = AndroidThemeColor.defaultValue

    @ToolbarContentBuilder
    var body: some ToolbarContent {
        if #available(iOS 26.0, *) {
            ToolbarItem(placement: .principal) {
                if componentGlass {
                    weekSelector
                        .frame(width: weekWidth)
                        .clipShape(Capsule())
                        .glassEffect(.regular, in: Capsule())
                } else {
                    weekSelector.frame(width: weekWidth)
                }
            }
            .sharedBackgroundVisibility(.hidden)
        } else {
            ToolbarItem(placement: .principal) { weekSelector.frame(width: weekWidth) }
        }
    }

    private var usesGlass: Bool {
        if #available(iOS 26, *) { return componentGlass }
        return false
    }

    private var weekSelector: some View {
        // Fit whole circles between the capsule ends, including at larger text sizes.
        let minimumGap: CGFloat = 4
        let capacity = Int((weekWidth + minimumGap) / (weekIndicatorSize + minimumGap))
        let count = max(1, min(presentation.pages.count, capacity))
        let spacing = usesGlass && count > 1
            ? (weekWidth - CGFloat(count) * weekIndicatorSize) / CGFloat(count - 1) : 8
        let leadingWeeks = min(2, count - 1)
        return ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                HStack(spacing: spacing) {
                    ForEach(presentation.pages, id: \.self) { week in
                        Button {
                            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.25)) { selectedWeek = week }
                        } label: {
                            Text(presentation.title(page: week))
                                .font(.headline.bold())
                                .foregroundStyle(selectedWeek == week ? Color.white : Color.primary)
                                .frame(width: weekIndicatorSize, height: weekIndicatorSize)
                                .background {
                                    if selectedWeek == week {
                                        Circle()
                                            .fill(AndroidThemeColor.color(for: theme))
                                            .padding(usesGlass ? 3 : 0)
                                    }
                                }
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("schedule.week.\(week)")
                        .accessibilityLabel(presentation.accessibilityTitle(page: week))
                        .accessibilityAddTraits(selectedWeek == week ? .isSelected : [])
                        .id(week)
                    }
                }
                .scrollTargetLayout(isEnabled: usesGlass)
            }
            .scrollTargetBehavior(.viewAligned)
            .scrollIndicators(.hidden)
            .onAppear { proxy.scrollTo(max(1, selectedWeek - leadingWeeks), anchor: .leading) }
            .onChange(of: weekWidth) { _, _ in
                proxy.scrollTo(max(1, selectedWeek - leadingWeeks), anchor: .leading)
            }
            .onChange(of: selectedWeek) { _, week in
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.25)) { proxy.scrollTo(max(1, week - leadingWeeks), anchor: .leading) }
            }
        }
    }
}

struct ScheduleWeekGrid: View {
    @ObservedObject private var holidays = ScheduleHolidayStore.shared
    @State private var selectedHoliday: ScheduleHoliday?
    @AppStorage("theme.color", store: AppRuntime.sessionDefaults) private var theme = AndroidThemeColor.defaultValue
    @Environment(\.colorScheme) private var colorScheme
    let courses: [Course]
    let presentation: ScheduleWeekPresentation
    let currentDisplayWeek: Int
    let currentWeekdayIndex: Int
    let showAllCourses: Bool
    var compactPeriods = false
    var preview: ScheduleClock.Preview? = nil
    @Binding var selectedWeek: Int
    @Binding var selectedCourse: Course?
    let date: (Int, Int) -> Date?

    private var colorIndexes: [String: Int] {
        var result: [String: Int] = [:]
        for course in courses where result[course.name] == nil { result[course.name] = result.count }
        return result
    }

    @AppStorage(ScheduleClock.key, store: AppRuntime.sessionDefaults) private var showTime = false
    private var timelineEnabled: Bool { !showAllCourses && (preview?.enabled ?? showTime) }
    private var periodCount: Int { min(20, max(13, courses.map(\.endPeriod).max() ?? 13)) }
    private var periods: [Range<Int>] { ScheduleClock.periods(periodCount, courses: courses) }
    private var layout: ScheduleClock.Layout {
        let timeline: ScheduleClock.Layout.Timeline = compactPeriods ? .compact : .continuous
        return ScheduleClock.Layout(rows: periods, timeline: timelineEnabled ? timeline : .off)
    }
    private var times: [String] {
        let rows = periods
        return (0..<periodCount).map { i in
            rows.indices.contains(i) && !rows[i].isEmpty ? Self.clock(rows[i].lowerBound) : ""
        }
    }

    static func clock(_ minute: Int) -> String { String(format: "%02d:%02d", minute / 60, minute % 60) }

    var body: some View {
        TabView(selection: $selectedWeek) {
            ForEach(presentation.pages, id: \.self) { week in
                scheduleGrid(courses: courses, week: week)
                    .tag(week)
            }
        }
        .tabViewStyle(.page(indexDisplayMode: .never))
        .frame(height: scheduleGridHeight)
        .task(id: visibleDates) { await holidays.loadMissing(for: visibleDates) }
        .alert(selectedHoliday?.title ?? "", isPresented: Binding(
            get: { selectedHoliday != nil }, set: { if !$0 { selectedHoliday = nil } }
        )) {
            Button("知道了", role: .cancel) { selectedHoliday = nil }
        } message: {
            Text("按国家节假日安排标注，课表和课程提醒保持原样。上课及补课安排请以学校通知为准。")
        }
        .accessibilityIdentifier("schedule.week-pager")
        .accessibilityValue(presentation.accessibilityTitle(page: selectedWeek))
    }

    private var visibleDates: [Date] {
        presentation.weekdays.compactMap { date($0, presentation.teachingWeek(weekday: $0, page: selectedWeek)) }
    }

    private func scheduleGrid(courses: [Course], week: Int) -> some View {
        GeometryReader { geometry in
            let axis = layout
            let spacing: CGFloat = 4
            let timeWidth: CGFloat = 40
            let dayWidth = max(1, (geometry.size.width - timeWidth - spacing * 9) / 7)
            let displayed = visibleCourses(courses, week: week)
            ZStack(alignment: .topLeading) {
                grid(dayWidth: dayWidth, spacing: spacing, timeWidth: timeWidth, week: week, axis: axis)
                if showAllCourses {
                    ForEach(ScheduleOverviewLayout.groups(for: courses)) { group in
                        overviewCourseGroupCard(group, dayWidth: dayWidth, spacing: spacing, timeWidth: timeWidth, week: week, axis: axis)
                    }
                } else {
                    ForEach(ScheduleOverviewLayout.parallelGroups(for: displayed)) { group in
                        if group.courses.count == 1, let course = group.courses.first {
                            courseCard(course, dayWidth: dayWidth, spacing: spacing, timeWidth: timeWidth, week: week, axis: axis)
                        } else {
                            overviewCourseGroupCard(group, dayWidth: dayWidth, spacing: spacing, timeWidth: timeWidth, week: week, axis: axis)
                        }
                    }
                }
                if timelineEnabled && week == currentDisplayWeek && week == selectedWeek,
                   preview != nil || presentation.weekdays.contains(where: { day in
                       guard let value = date(day, presentation.teachingWeek(weekday: day, page: week)) else { return false }
                       return ScheduleCalendar.campus.isDate(value, inSameDayAs: Date())
                   }) {
                    ScheduleNowLine(layout: axis, width: dayWidth * 7 + spacing * 6,
                                    color: AndroidThemeColor.color(for: theme), previewMinute: preview?.minute)
                        .offset(x: timeWidth + spacing)
                }
            }
            .padding(4)
        }
        .frame(height: scheduleGridHeight)
    }

    private func grid(dayWidth: CGFloat, spacing: CGFloat, timeWidth: CGFloat, week: Int, axis: ScheduleClock.Layout) -> some View {
        ZStack(alignment: .topLeading) {
            HStack(spacing: spacing) {
                Color.clear.frame(width: timeWidth, height: ScheduleClock.header)
                ForEach(presentation.weekdays, id: \.self) { weekday in
                    VStack(spacing: 2) {
                        Text(ScheduleWeekPresentation.weekdayTitle(weekday)).font(.caption.bold())
                        Text(dateLabel(weekday: weekday, week: week)).font(.caption2).foregroundStyle(.secondary)
                            .accessibilityIdentifier("schedule.date.week.\(week).day.\(weekday)")
                    }
                    .frame(width: dayWidth, height: ScheduleClock.header)
                    .overlay(alignment: .topTrailing) {
                        if let holiday = holidays.calendar[date(weekday, presentation.teachingWeek(weekday: weekday, page: week))] {
                            let color: Color = holiday.isOffDay ? .red : .blue
                            Button { selectedHoliday = holiday } label: {
                                Text(holiday.badge)
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(color)
                                    .frame(width: 16, height: 16)
                                    .background(color.opacity(0.14), in: RoundedRectangle(cornerRadius: 4))
                                    .frame(width: dayWidth, height: 56, alignment: .topTrailing)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("\(dateLabel(weekday: weekday, week: week))，\(holiday.title)")
                            .accessibilityIdentifier("schedule.holiday.\(week).\(weekday)")
                        }
                    }
                    .background {
                        if presentation.column(for: weekday) == currentWeekdayIndex && week == currentDisplayWeek {
                            RoundedRectangle(cornerRadius: 8)
                                .fill(AndroidThemeColor.color(for: theme).opacity(colorScheme == .dark ? 0.28 : 0.16))
                        }
                    }
                }
            }
            ForEach(Array(times.enumerated()), id: \.offset) { index, time in
                HStack(spacing: spacing) {
                    VStack(spacing: 1) {
                        Text("\(index + 1)").font(.caption.bold())
                        Text(time).androidScaledFont(size: 9, relativeTo: .caption2).foregroundStyle(.secondary)
                    }
                    .frame(width: timeWidth, height: axis.height(index + 1))
                }
                .offset(y: ScheduleClock.header + axis.top(index + 1))
            }
        }
    }

    private func courseCard(
        _ course: Course,
        dayWidth: CGFloat,
        spacing: CGFloat,
        timeWidth: CGFloat,
        week: Int,
        axis: ScheduleClock.Layout
    ) -> some View {
        let active = course.occurs(inWeek: presentation.teachingWeek(weekday: course.weekday, page: week))
        let height = axis.height(course.startPeriod, duration: course.duration)
        return Button { selectedCourse = course } label: {
            VStack(alignment: .leading, spacing: 2) {
                courseTitle(course)
                    .androidScaledFont(size: min(15, max(11, dayWidth / 6)), relativeTo: .caption2, weight: .bold)
                    .lineLimit(height >= 140 ? nil : (height < 70 ? 1 : 3))
                    .minimumScaleFactor(0.84)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                Text(active ? shortLocation(course.location) : "非本周")
                    .androidScaledFont(size: 10, relativeTo: .caption2, weight: .bold)
                    .lineLimit(height >= 140 ? 5 : (height < 70 ? 1 : 2))
                    .minimumScaleFactor(0.78)
                    .layoutPriority(1)
                    .frame(maxWidth: .infinity)
                    .padding(2)
                    .background(.white.opacity(0.82), in: RoundedRectangle(cornerRadius: 6))
                    .foregroundStyle(.black)
            }
            .foregroundStyle(active ? .white : ScheduleInactiveCourseStyle.foreground(colorScheme))
            .padding(4)
            .frame(width: dayWidth, height: height)
            .componentSurface(8, fill: active ? courseColor(course) : ScheduleInactiveCourseStyle.background(colorScheme),
                              tint: active ? courseColor(course) : nil)
        }
        .buttonStyle(.plain)
        .offset(
            x: timeWidth + spacing + CGFloat(presentation.column(for: course.weekday)) * (dayWidth + spacing),
            y: ScheduleClock.header + axis.top(course.startPeriod)
        )
        .accessibilityLabel("\(course.isShared ? "对方的" : "")\(course.name)，\(course.location)，第\(course.startPeriod)–\(course.endPeriod)节")
        .accessibilityIdentifier(
            ScheduleWeekNavigation.courseIdentifier(
                courseID: course.courseID,
                week: week,
                selectedWeek: selectedWeek
            )
        )
    }

    private func overviewCourseGroupCard(
        _ group: ScheduleOverviewGroup,
        dayWidth: CGFloat,
        spacing: CGFloat,
        timeWidth: CGFloat,
        week: Int,
        axis: ScheduleClock.Layout
    ) -> some View {
        let height = axis.height(group.startPeriod, duration: group.duration)
        let cardHeight = max(1, (height - CGFloat(group.courses.count - 1)) / CGFloat(max(1, group.courses.count)))
        let coincident = !showAllCourses && group.courses.allSatisfy {
            $0.startPeriod == group.startPeriod && $0.duration == group.duration
        }
        let compact = coincident && cardHeight < 64
        return VStack(spacing: 1) {
            ForEach(group.courses) { course in
                let active = course.occurs(inWeek: presentation.teachingWeek(weekday: course.weekday, page: week))
                Button { selectedCourse = course } label: {
                    VStack(alignment: .leading, spacing: 1) {
                        courseTitle(course)
                            .androidScaledFont(size: compact ? 10 : min(15, max(11, dayWidth / 6)), relativeTo: .caption2, weight: .bold)
                            .lineLimit(cardHeight >= 140 ? nil : (cardHeight >= 70 || (compact && cardHeight >= 42)) ? 2 : 1)
                            .minimumScaleFactor(0.82)
                        Spacer(minLength: 0)
                        if !coincident && cardHeight >= 48 {
                            Text(showAllCourses ? ScheduleTextFormatter.weekRange(for: course) : "第\(course.startPeriod)–\(course.endPeriod)节")
                                .androidScaledFont(size: 9, relativeTo: .caption2, weight: .bold)
                                .lineLimit(1)
                                .frame(maxWidth: .infinity)
                        }
                        if cardHeight >= 40 {
                            Text(shortLocation(course.location))
                                .androidScaledFont(size: compact ? 9 : 10, relativeTo: .caption2, weight: .bold)
                                .lineLimit(cardHeight >= 140 ? 4 : (cardHeight >= 80 ? 2 : 1))
                                .minimumScaleFactor(0.72)
                                .truncationMode(.head)
                                .frame(maxWidth: .infinity)
                                .padding(2)
                                .background(active ? Color.white.opacity(0.82) : Color(uiColor: .systemGray6), in: RoundedRectangle(cornerRadius: 6))
                                .foregroundStyle(active ? .black : ScheduleInactiveCourseStyle.foreground(colorScheme))
                        }
                    }
                    .foregroundStyle(active ? .white : ScheduleInactiveCourseStyle.foreground(colorScheme))
                    .padding(compact ? 2 : 4)
                    .frame(width: dayWidth, height: cardHeight)
                    .componentSurface(8, fill: active ? courseColor(course) : ScheduleInactiveCourseStyle.background(colorScheme),
                              tint: active ? courseColor(course) : nil)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(course.isShared ? "对方的" : "")\(course.name)，\(ScheduleTextFormatter.weekRange(for: course))，\(course.location)")
                .accessibilityValue(active ? "本周" : "非本周")
                .accessibilityIdentifier(
                    ScheduleWeekNavigation.courseIdentifier(
                        courseID: course.courseID,
                        week: week,
                        selectedWeek: selectedWeek
                    )
                )
            }
        }
        .frame(width: dayWidth, height: height)
        .offset(
            x: timeWidth + spacing + CGFloat(presentation.column(for: group.weekday)) * (dayWidth + spacing),
            y: ScheduleClock.header + axis.top(group.startPeriod)
        )
    }

    private func visibleCourses(_ courses: [Course], week: Int) -> [Course] {
        courses.filter { $0.occurs(inWeek: presentation.teachingWeek(weekday: $0.weekday, page: week)) }
    }

    private func courseTitle(_ course: Course) -> Text {
        Text(course.isShared ? "♡ " + course.name : course.name)
    }

    private func courseColor(_ course: Course) -> Color {
        if course.isShared { return Color(red: 0.77, green: 0.2, blue: 0.4) }
        let index = colorIndexes[course.name] ?? 0
        let colors = [
            Color(red: 182 / 255, green: 84 / 255, blue: 118 / 255),
            Color(red: 181 / 255, green: 108 / 255, blue: 52 / 255),
            Color(red: 145 / 255, green: 128 / 255, blue: 0 / 255),
            Color(red: 62 / 255, green: 139 / 255, blue: 85 / 255),
            Color(red: 76 / 255, green: 124 / 255, blue: 177 / 255),
            Color(red: 80 / 255, green: 130 / 255, blue: 184 / 255),
            Color(red: 112 / 255, green: 82 / 255, blue: 174 / 255)
        ]
        return colors[index % colors.count]
    }

    private func dateLabel(weekday: Int, week: Int) -> String {
        guard let date = date(weekday, presentation.teachingWeek(weekday: weekday, page: week)) else { return "—" }
        let components = ScheduleCalendar.campus.dateComponents([.month, .day], from: date)
        return String(format: "%02d-%02d", components.month ?? 0, components.day ?? 0)
    }

    private var scheduleGridHeight: CGFloat { ScheduleClock.header + layout.height + 24 }

    private func shortLocation(_ location: String) -> String {
        ScheduleTextFormatter.shortLocation(location)
    }
}

struct CourseDetailView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var contentHeight: CGFloat = 240
    let course: Course
    var edit: (() -> Void)? = nil

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline, spacing: 16) {
                    Text(course.name)
                        .font(.title2.bold())
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    if let edit { Button("编辑", action: edit).fixedSize().frame(minHeight: 44) }
                    Button("完成") { dismiss() }
                        .fixedSize()
                        .frame(minHeight: 44)
                }
                VStack(alignment: .leading, spacing: 4) {
                    if course.isShared {
                        Label("对方的课表", systemImage: "heart.fill").font(.caption).foregroundStyle(.pink)
                    }
                    Text("周\(weekdayName) · 第\(course.startPeriod)–\(course.endPeriod)节")
                        .font(.headline)
                    if let start = course.startMinute, let end = course.endMinute {
                        Text("\(ScheduleWeekGrid.clock(start))–\(ScheduleWeekGrid.clock(end))").font(.subheadline)
                    }
                    Text("第\(weekDescription)周")
                        .font(.subheadline)
                        .accessibilityIdentifier("schedule.course-detail.weeks")
                }
                .fixedSize(horizontal: false, vertical: true)
                Divider()
                metadata
            }
            .padding(.horizontal, 20)
            .padding(.top, 24)
            .padding(.bottom, 16)
            .onGeometryChange(for: CGFloat.self) { geometry in
                ceil(geometry.size.height)
            } action: { height in
                contentHeight = height
            }
        }
        .scrollBounceBehavior(.basedOnSize)
        .presentationDetents(dynamicTypeSize.isAccessibilitySize ? [.large] : [.height(max(180, contentHeight)), .large])
        .presentationDragIndicator(.visible)
        .accessibilityIdentifier("schedule.course-detail")
    }

    @ViewBuilder
    private var metadata: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 12) { metadataFields }
        } else {
            HStack(alignment: .top, spacing: 20) { metadataFields }
        }
    }

    @ViewBuilder
    private var metadataFields: some View {
        detail("location", course.location, label: "地点", identifier: "location")
        detail("person.crop.circle", course.teacher, label: "授课老师", identifier: "teacher")
    }

    private func detail(_ icon: String, _ text: String, label: String, identifier: String) -> some View {
        Label {
            Text(text.isEmpty ? "未提供" : text)
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: icon).foregroundStyle(.secondary)
        }
        .font(.body)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityLabel("\(label)：\(text.isEmpty ? "未提供" : text)")
        .accessibilityIdentifier("schedule.course-detail.\(identifier)")
    }

    private var weekdayName: String {
        let names = [1: "一", 2: "二", 3: "三", 4: "四", 5: "五", 6: "六", 7: "日"]
        return names[course.weekday] ?? "未知"
    }

    private var weekDescription: String {
        let weeks = course.activeWeeks
        guard let first = weeks.first, let last = weeks.last else { return "未知" }
        if first == last { return String(first) }
        if zip(weeks, weeks.dropFirst()).allSatisfy({ $1 - $0 == 1 }) {
            return "\(first)–\(last)"
        }
        return weeks.map(String.init).joined(separator: "、")
    }
}
