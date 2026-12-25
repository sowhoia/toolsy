import Foundation

/// Locale-aware formatting of the dashboard's numbers.
enum Format {
    private static let percent0: FloatingPointFormatStyle<Double>.Percent = .percent.precision(.fractionLength(0))
    private static let bitUnits: [UnitInformationStorage] = [.bits, .kilobits, .megabits, .gigabits]
    private static let bitRate0: Measurement<UnitInformationStorage>.FormatStyle = .measurement(
        width: .abbreviated, usage: .asProvided, numberFormatStyle: .number.precision(.fractionLength(0))
    )
    private static let bitRate1: Measurement<UnitInformationStorage>.FormatStyle = .measurement(
        width: .abbreviated, usage: .asProvided, numberFormatStyle: .number.precision(.fractionLength(1))
    )
    private static let wattsStyle: Measurement<UnitPower>.FormatStyle = .measurement(
        width: .abbreviated, usage: .asProvided, numberFormatStyle: .number.precision(.fractionLength(1))
    )

    static func percent(_ fraction: Double) -> String {
        fraction.formatted(percent0)
    }

    /// Memory sizes in binary units, as Activity Monitor shows them.
    static func memory(_ bytes: UInt64) -> String {
        memoryFormatter.string(fromByteCount: Int64(clamping: bytes))
    }

    /// Disk sizes in decimal units, as Finder shows them.
    static func storage(_ bytes: Int64) -> String {
        fileFormatter.string(fromByteCount: bytes)
    }

    /// The two for a tile: three digits, which is what a glance takes in ("13.6 GB", "245 GB"). `isChanging` keeps the
    /// third where it is a zero ("13.0 GB"), so a reading does not change its width from one second to the next.
    static func briefMemory(_ bytes: UInt64, isChanging: Bool = false) -> String {
        briefMemoryFormatter.zeroPadsFractionDigits = isChanging
        return briefMemoryFormatter.string(fromByteCount: Int64(clamping: bytes))
    }

    static func briefStorage(_ bytes: Int64) -> String {
        briefFileFormatter.string(fromByteCount: bytes)
    }

    /// Upper bound for byte rates so `Int64(...)` and `log10(bits)` can never trap on extreme counter deltas.
    private static let maxRateBytesPerSecond = Double(Int64.max / 2)

    /// Clamps a finite byte rate to `0...maxRateBytesPerSecond`; returns `nil` for `NaN` or `±infinity`.
    private static func clampedRate(_ bytesPerSecond: Double) -> Double? {
        guard bytesPerSecond.isFinite else { return nil }
        return min(max(bytesPerSecond, 0), maxRateBytesPerSecond)
    }

    /// Formats a byte rate. Non-finite inputs return `"—"`; negative and extreme finite values are clamped.
    static func rate(_ bytesPerSecond: Double) -> String {
        guard let clamped = clampedRate(bytesPerSecond) else { return "—" }
        let amount = rateFormatter.string(fromByteCount: Int64(clamped.rounded()))
        return String(localized: "\(amount)/s")
    }

    /// A network rate in the unit the user chose for the network widget.
    static func rate(_ bytesPerSecond: Double, in unit: RateUnit) -> String {
        unit == .bits ? bitRate(bytesPerSecond) : rate(bytesPerSecond)
    }

    private static let memoryFormatter = byteCountFormatter(.memory)
    private static let fileFormatter = byteCountFormatter(.file)
    private static let briefMemoryFormatter = byteCountFormatter(.memory, isBrief: true)
    private static let briefFileFormatter = byteCountFormatter(.file, isBrief: true)
    /// A rate is never counted in single bytes: below a kilobyte a second the digits only flicker.
    private static let rateFormatter = byteCountFormatter(.file, units: [.useKB, .useMB, .useGB, .useTB])

    private static func byteCountFormatter(_ style: ByteCountFormatter.CountStyle,
                                           units: ByteCountFormatter.Units = .useAll, isBrief: Bool = false) -> ByteCountFormatter {
        let formatter = ByteCountFormatter()
        formatter.countStyle = style
        formatter.allowedUnits = units
        // Not adaptive, the formatter shows three significant digits rather than two decimals.
        formatter.isAdaptive = !isBrief
        // English would otherwise spell nothing out: "Zero KB".
        formatter.allowsNonnumericFormatting = false
        return formatter
    }

    /// Network speeds as providers state them: decimal bits per second. Non-finite inputs return `"—"`;
    /// negative and extreme finite values are clamped.
    static func bitRate(_ bytesPerSecond: Double) -> String {
        guard let clamped = clampedRate(bytesPerSecond) else { return "—" }
        let bits = clamped * 8
        let exponent = min(Int(log10(max(bits, 1)) / 3), bitUnits.count - 1)
        let amount = Measurement(value: bits / pow(1000, Double(exponent)), unit: bitUnits[exponent])
            .formatted(exponent == 0 ? bitRate0 : bitRate1)
        return String(localized: "\(amount)/s")
    }

    private static let durationFormatter: DateComponentsFormatter = {
        let formatter = DateComponentsFormatter()
        formatter.allowedUnits = [.day, .hour, .minute]
        formatter.unitsStyle = .abbreviated
        formatter.maximumUnitCount = 2
        return formatter
    }()

    static func duration(_ seconds: TimeInterval) -> String {
        durationFormatter.string(from: max(60, seconds)) ?? "—"
    }

    static func watts(_ watts: Double) -> String {
        Measurement(value: abs(watts), unit: UnitPower.watts).formatted(wattsStyle)
    }
}
