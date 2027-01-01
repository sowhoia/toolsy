import SwiftUI

nonisolated struct CityTime {
    let time: String
    let date: String
    let difference: String
    let utc: String
    let fraction: Double
    var isDay: Bool { (0.25..<0.75).contains(fraction) }

    init(zone: TimeZone, at now: Date, here: TimeZone = .current) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let clock = calendar.dateComponents([.hour, .minute], from: now)
        let hour = clock.hour ?? 0, minute = clock.minute ?? 0
        time = String(format: "%02d:%02d", hour, minute)
        fraction = Double(hour * 60 + minute) / 1440
        var style = Date.FormatStyle.dateTime.weekday(.abbreviated).day().month(.abbreviated)
        style.timeZone = zone
        date = now.formatted(style)
        let seconds = zone.secondsFromGMT(for: now)
        utc = seconds == 0 ? "UTC" : "UTC" + Self.offset(seconds)
        let delta = seconds - here.secondsFromGMT(for: now)
        difference = delta == 0 ? String(localized: "Same time") : Self.offset(delta)
    }

    static func offset(_ seconds: Int) -> String {
        let minutes = abs(seconds / 60)
        return (seconds < 0 ? "−" : "+") + String(format: "%d:%02d", minutes / 60, minutes % 60)
    }
}

struct ClockFace: View {
    let zone: String
    let span: TileSpan
    @Environment(PanelState.self) private var panel

    var body: some View {
        if let location = TimeZone(identifier: zone), !zone.isEmpty {
            let name = Tool(kind: .clock, argument: zone).title
            if panel.isVisible {
                TimelineView(.everyMinute) { tick in
                    clock(name, CityTime(zone: location, at: tick.date))
                }
            } else {
                clock(name, CityTime(zone: location, at: .now))
            }
        } else {
            ToolPlate(title: ToolKind.clock.name, symbol: ToolKind.clock.symbol,
                      note: zone.isEmpty ? nil : String(localized: "Unavailable"), span: span)
        }
    }

    private func clock(_ name: String, _ city: CityTime) -> some View {
        let narrow = span.columns == 1
        let tall = span.rows > 1
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 5) {
                Image(systemName: city.isDay ? "sun.max.fill" : "moon.fill").font(.system(size: 11)).tileSecondary()
                Text(name).font(.tileTitle).lineLimit(1).minimumScaleFactor(0.8)
                if !narrow {
                    Spacer(minLength: 2)
                    Text(city.difference).font(.rowValue).tileSecondary()
                }
            }
            Spacer(minLength: 0)
            HStack(alignment: .lastTextBaseline, spacing: 8) {
                Text(city.time)
                    .font(.system(size: narrow ? 28 : tall ? 47 : 26, weight: .semibold).monospacedDigit())
                    .tracking(-0.8).lineLimit(1).minimumScaleFactor(0.75)
                    .tickingValue()
                if !narrow {
                    Spacer(minLength: 2)
                    Text(city.date).font(.system(size: 12)).tileSecondary()
                }
            }
            if narrow {
                Text(city.difference).font(.system(size: 11).monospacedDigit()).tileSecondary()
            }
            if tall {
                Spacer(minLength: 4)
                Text(narrow ? city.date : city.utc).font(.system(size: 12).monospacedDigit()).tileSecondary()
                Spacer(minLength: 4)
            }
            if tall || !narrow {
                DayScale(fraction: city.fraction, labels: tall, compact: narrow)
            }
        }
        .padding(Metrics.gridTilePadding)
        .frame(maxWidth: .infinity, minHeight: span.minHeight, maxHeight: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(name)
        .accessibilityValue([city.time, city.date, city.difference, city.utc].joined(separator: ", "))
        .help([name, city.date, city.utc].joined(separator: ", "))
    }
}

private struct DayScale: View {
    let fraction: Double
    let labels: Bool
    let compact: Bool
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        VStack(spacing: 4) {
            Canvas { context, size in
                let count = compact ? 24 : 48
                let step = (size.width - 4) / CGFloat(count)
                for index in 0...count {
                    let day = (count / 4..<(3 * count / 4)).contains(index)
                    let hour = index.isMultiple(of: count / 4)
                    let height = size.height * (hour ? 0.82 : day ? 0.55 : 0.28)
                    let x = 2 + step * CGFloat(index)
                    let bar = CGRect(x: x - 0.75, y: size.height - height, width: 1.5, height: height)
                    context.fill(Path(bar), with: .color(.primary.opacity(day ? 0.77 : contrast == .increased ? 0.5 : 0.33)))
                }
                let x = 2 + (size.width - 4) * fraction
                let needle = CGRect(x: x - 1, y: 2, width: 2, height: size.height - 2)
                context.fill(Path(needle), with: .color(.primary))
                context.fill(Path(ellipseIn: CGRect(x: x - 2.5, y: 0, width: 5, height: 5)), with: .color(.primary))
            }
            .frame(height: labels ? 30 : 16)
            if labels {
                GeometryReader { proxy in
                    ForEach(compact ? [0, 12, 24] : [0, 6, 12, 18, 24], id: \.self) { hour in
                        let tick = 2 + (proxy.size.width - 4) * CGFloat(hour) / 24
                        Text(verbatim: String(hour)).position(x: min(max(4, tick), proxy.size.width - 7), y: 7)
                    }
                }
                .frame(height: 14)
                .font(.system(size: 11).monospacedDigit()).tileSecondary()
            }
        }
        .accessibilityHidden(true)
    }
}
