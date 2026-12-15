import SwiftUI

struct WeatherReport: View {
    let snapshot: WeatherSnapshot
    let preferences: WeatherDisplayPreferences
    let notice: String?
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 14) {
                WeatherCurrentCard(snapshot: snapshot, preferences: preferences, notice: notice)

                if preferences.showHourlyForecast, let hours = snapshot.response.hourlyForecast, !hours.isEmpty {
                    WeatherPanel(title: "逐小时预报", symbol: "clock") {
                        ScrollView(.horizontal) {
                            HStack(alignment: .top, spacing: 12) {
                                ForEach(Array(hours.prefix(24).enumerated()), id: \.offset) { _, hour in
                                    WeatherHourlyCard(hour: hour)
                                        .containerRelativeFrame(.horizontal, count: textSize.isAccessibilitySize ? 2 : 5, span: 1, spacing: 12)
                                }
                            }
                            .scrollTargetLayout()
                        }
                        .scrollTargetBehavior(.viewAligned)
                        .scrollIndicators(.hidden)
                    }
                }

                if let days = snapshot.response.forecast, !days.isEmpty {
                    WeatherDailyForecast(days: days)
                }

                if preferences.showAirQuality, snapshot.response.aqi != nil {
                    WeatherAirQualityCard(weather: snapshot.response)
                }

                if preferences.showLifeIndices,
                   let indices = snapshot.response.lifeIndices,
                   !indices.displayItems.isEmpty {
                    VStack(spacing: 0) {
                        AndroidSectionTitle(title: "生活指数")
                        LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible())], spacing: 8) {
                            ForEach(indices.displayItems) { AndroidLifeIndexCard(display: $0) }
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 24)
        }
        .scrollIndicators(.hidden)
    }
}

private struct WeatherPanel<Content: View>: View {
    let title: String
    let symbol: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label(title, systemImage: symbol)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.secondary)
                .accessibilityAddTraits(.isHeader)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(18)
        .componentSurface(24, fill: Color(uiColor: .secondarySystemGroupedBackground))
    }
}

private struct WeatherCurrentCard: View {
    let snapshot: WeatherSnapshot
    let preferences: WeatherDisplayPreferences
    let notice: String?
    @Environment(\.dynamicTypeSize) private var textSize

    private var weather: WeatherResponse { snapshot.response }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if snapshot.source == .staleCache {
                Label("缓存 · \(snapshot.updatedAt.formatted(date: .abbreviated, time: .shortened))", systemImage: "clock.arrow.circlepath")
                    .font(.caption.weight(.medium))
                    .accessibilityIdentifier("weather.cached")
            } else if let notice {
                Label(notice, systemImage: "location").font(.caption).foregroundStyle(.secondary)
            } else {
                Text("\(snapshot.updatedAt.formatted(date: .omitted, time: .shortened)) 更新")
                    .font(.caption).foregroundStyle(.secondary)
            }
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 6) {
                    if preferences.showTemperature, let temperature = weather.temperature {
                        Text(androidTemperature(temperature))
                            .font(.system(size: 74, weight: .light, design: .rounded))
                            .nativeNumericTransition(value: temperature)
                            .minimumScaleFactor(0.55).lineLimit(1)
                    }
                    if weather.tempMax != nil || weather.tempMin != nil {
                        Text("最高 \(androidTemperature(weather.tempMax))   最低 \(androidTemperature(weather.tempMin))")
                            .font(.subheadline.weight(.medium))
                    }
                }
                Spacer(minLength: 0)
                if preferences.showCondition {
                    VStack(spacing: 6) {
                        Image(systemName: weatherSymbol(weather.weather))
                            .symbolRenderingMode(.multicolor)
                            .font(.system(size: 48))
                            .accessibilityHidden(true)
                        if let condition = weather.weather { Text(condition).font(.headline) }
                        if let feelsLike = weather.feelsLike {
                            Text("体感 \(androidTemperature(feelsLike))").font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            if weather.humidity != nil || weather.windPower != nil || weather.visibility != nil {
                Divider()
                let layout = textSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout(alignment: .top))
                layout {
                    if let humidity = weather.humidity {
                        WeatherMetric(label: "湿度", symbol: "humidity", value: "\(humidity)%")
                    }
                    if let wind = weather.windPower {
                        WeatherMetric(label: "风力", symbol: "wind", value: wind)
                    }
                    if let visibility = weather.visibility {
                        WeatherMetric(label: "能见度", symbol: "eye", value: "\(visibility.formatted()) km")
                    }
                }
            }
            if let guidance = weather.rainOutlook {
                Label(guidance, systemImage: "umbrella.fill").font(.subheadline)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(20)
        .background(
            LinearGradient(colors: [.blue.opacity(0.14), .cyan.opacity(0.04), .clear],
                           startPoint: .topTrailing, endPoint: .bottomLeading),
            in: RoundedRectangle(cornerRadius: 28, style: .continuous)
        )
        .componentSurface(28, fill: Color(uiColor: .secondarySystemGroupedBackground))
        .accessibilityIdentifier("weather.current")
    }
}

extension WeatherResponse {
    var rainOutlook: String? {
        let hours = (hourlyForecast ?? []).prefix(6)
        let probability = hours.compactMap(\.probabilityOfPrecipitation).filter { (0...100).contains($0) }.max()
        let conditions = [weather, forecast?.first?.weatherDay, forecast?.first?.weatherNight] + hours.map(\.weather)
        let wet = conditions.compactMap { $0 }.contains { $0.contains(where: { "雨雪雹".contains($0) }) }
        if let probability, probability >= 40 {
            return "未来 \(hours.count) 小时降水概率最高 \(probability)%，建议带伞"
        }
        return wet ? "当前或预报有降水，建议带伞" : nil
    }
}

private struct WeatherMetric: View {
    let label: String
    let symbol: String
    let value: String

    var body: some View {
        VStack(spacing: 6) {
            Label(label, systemImage: symbol).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.subheadline.weight(.medium)).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }
}

private struct WeatherDailyForecast: View {
    let days: [WeatherForecastDay]
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        let low = days.compactMap(\.tempMin).min() ?? 0
        let high = days.compactMap(\.tempMax).max() ?? 0
        WeatherPanel(title: "未来预报", symbol: "calendar") {
            ForEach(Array(days.enumerated()), id: \.offset) { index, day in
                if index > 0 { Divider() }
                HStack(spacing: 8) {
                    Text(day.week ?? day.date ?? "—").font(.subheadline.weight(.medium))
                    Image(systemName: weatherSymbol(day.weatherDay))
                        .symbolRenderingMode(.multicolor)
                        .frame(width: 28)
                        .shadow(color: .blue.opacity(0.2), radius: 1, y: 1)
                        .accessibilityHidden(true)
                    Text(day.weatherDay ?? "").font(.caption).foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    Text(androidTemperature(day.tempMin)).foregroundStyle(.secondary)
                        .accessibilityLabel("最低 \(androidTemperature(day.tempMin))")
                    if !textSize.isAccessibilitySize {
                        GeometryReader { geometry in
                            Capsule().fill(.quaternary)
                            if let from = day.tempMin, let to = day.tempMax, high > low, to >= from {
                                let unit = geometry.size.width / (high - low)
                                Capsule()
                                    .fill(LinearGradient(colors: [.cyan, .orange], startPoint: .leading, endPoint: .trailing))
                                    .frame(width: max(4, (to - from) * unit))
                                    .offset(x: (from - low) * unit)
                            }
                        }
                        .frame(width: 76, height: 6)
                        .clipShape(Capsule())
                        .accessibilityHidden(true)
                    }
                    Text(androidTemperature(day.tempMax))
                        .accessibilityLabel("最高 \(androidTemperature(day.tempMax))")
                }
                .monospacedDigit()
                .accessibilityElement(children: .combine)
            }
        }
    }
}

private struct WeatherAirQualityCard: View {
    let weather: WeatherResponse

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("空气质量", systemImage: "aqi.medium").font(.subheadline).foregroundStyle(.secondary)
            HStack(alignment: .firstTextBaseline) {
                Text(weather.aqi.map(String.init) ?? "--").font(.title.weight(.medium))
                Text(weather.aqiCategory ?? "").font(.headline)
                Spacer()
            }
            Gauge(value: Double(min(500, max(0, weather.aqi ?? 0))), in: 0...500) { EmptyView() }
                .gaugeStyle(.linearCapacity)
                .tint(Gradient(colors: [.green, .yellow, .orange, .red, .purple]))
                .accessibilityLabel("空气质量指数")
                .accessibilityValue(weather.aqi.map(String.init) ?? "未知")
            if let primary = weather.aqiPrimary, !primary.isEmpty {
                Text("主要污染物：\(primary)").font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(20)
        .componentSurface(24, fill: Color(uiColor: .secondarySystemGroupedBackground))
    }
}

private struct WeatherHourlyCard: View {
    let hour: WeatherHourlyForecast

    var body: some View {
        VStack(spacing: 9) {
            Text(androidHourLabel(hour.time)).font(.caption).foregroundStyle(.secondary)
            Image(systemName: weatherSymbol(hour.weather)).symbolRenderingMode(.multicolor)
                .font(.title2).frame(height: 28)
                .shadow(color: .blue.opacity(0.2), radius: 1, y: 1)
                .accessibilityLabel(hour.weather ?? "天气")
            Text(androidTemperature(hour.temperature)).font(.headline.monospacedDigit())
            if let probability = hour.probabilityOfPrecipitation, (1...100).contains(probability) {
                Text("\(probability)%").font(.caption2.weight(.medium)).foregroundStyle(.blue)
                    .accessibilityLabel("降水概率 \(probability)%")
            }
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }
}

private func weatherSymbol(_ condition: String?) -> String {
    let value = condition ?? ""
    if value.contains("雷") { return "cloud.bolt.rain.fill" }
    if value.contains("雪") { return "cloud.snow.fill" }
    if value.contains("雹") { return "cloud.hail.fill" }
    if value.contains("雨") { return "cloud.rain.fill" }
    if value.contains("雾") || value.contains("霾") { return "cloud.fog.fill" }
    if value.contains("多云") { return "cloud.sun.fill" }
    if value.contains("云") || value.contains("阴") { return "cloud.fill" }
    if value.contains("晴") { return "sun.max.fill" }
    return "thermometer.medium"
}

private struct AndroidLifeIndexCard: View {
    let display: WeatherLifeIndexDisplayItem

    var body: some View {
        AndroidCard {
            VStack(alignment: .leading, spacing: 2) {
                Text(display.title).font(.system(size: 14, weight: .bold))
                Text(display.item.level ?? "").font(.system(size: 13)).foregroundStyle(AndroidParityPalette.brand)
                if let brief = display.item.brief, !brief.isEmpty {
                    Text(brief).font(.caption).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
        }
    }
}

struct WeatherSettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage("weather.show-on-home") private var showOnHome = false
    @AppStorage("weather.home.mode") private var homeMode = WeatherHomeMode.detailed.rawValue
    @AppStorage("weather.home.show-location") private var homeShowsLocation = true
    @AppStorage("weather.home.show-temperature") private var homeShowsTemperature = true
    @AppStorage("weather.home.show-condition") private var homeShowsCondition = true
    @AppStorage("weather.home.show-air-quality") private var homeShowsAirQuality = true

    var body: some View {
        ComponentForm {
            Section("首页天气") {
                Toggle("在首页显示天气", isOn: $showOnHome)
                Picker("首页样式", selection: $homeMode) {
                    ForEach(WeatherHomeMode.allCases) { Text($0.title).tag($0.rawValue) }
                }
            }
            Section("详细卡片") {
                Toggle("显示城市名", isOn: $homeShowsLocation)
                Toggle("显示温度", isOn: $homeShowsTemperature)
                Toggle("显示天气状况", isOn: $homeShowsCondition)
                Toggle("显示空气质量", isOn: $homeShowsAirQuality)
            }
        }
        .navigationTitle("天气设置")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
        .accessibilityIdentifier("weather.settings")
    }
}

private func androidTemperature(_ value: Double?) -> String {
    value.map { "\(Int($0.rounded()))°" } ?? "--"
}

private func androidHourLabel(_ raw: String?) -> String {
    guard let raw else { return "--" }
    let separator = raw.contains("T") ? "T" : " "
    let hour = raw.components(separatedBy: separator).last.map { String($0.prefix(2)) } ?? ""
    return hour.count == 2 ? "\(hour)时" : raw
}
