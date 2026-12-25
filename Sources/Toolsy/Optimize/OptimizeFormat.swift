import Foundation

/// How the Optimise page writes numbers, moments and names.
extension Format {
    private static let oneDecimal: FloatingPointFormatStyle<Double> = .number.precision(.fractionLength(1))

    /// A number of cores or times. Always with its decimal, also when that is zero: Russian then has one form for all.
    static func tenths(_ value: Double) -> String {
        value.formatted(oneDecimal)
    }

    /// A moment of the past: within the last 24 hours the time alone, which can be of no other day then, and before that the
    /// day alone. A row has no room for both.
    static func moment(_ date: Date, now: Date = .now) -> String {
        now.timeIntervalSince(date) < 24 * 60 * 60 ? date.formatted(date: .omitted, time: .shortened)
            : date.formatted(.dateTime.day().month(.abbreviated))
    }

    /// The first of several names, as many as a sentence can bear, each of them once.
    static func names(_ names: [String]) -> String {
        var named: Set<String> = []
        let different = names.filter { named.insert($0).inserted }
        return different.prefix(3).joined(separator: ", ") + (different.count > 3 ? "…" : "")
    }
}
