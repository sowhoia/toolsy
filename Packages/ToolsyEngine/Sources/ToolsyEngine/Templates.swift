import Darwin
import Foundation
import Synchronization
import ToolsyShared
import stdio_h
import xlocale

/// A syntax error in a template or expression. The engine prefixes it with the manifest path it was found at.
public struct SyntaxError: LocalizedError, Equatable, Sendable {
    public let message: String

    init(_ message: String) {
        self.message = message
    }

    public var errorDescription: String? { message }
}

/// Text with `{{key}}` / `{{key|filter|…}}` placeholders, as specified in MOD_FORMAT.md ("Templates").
public struct ModTemplate: Sendable, Equatable {
    enum Filter: Sendable, Equatable {
        case bytes, rate, bitrate, percent, duration, round, number, time, date, ago, upper, lower, count
        case fixed(Int)
        case truncate(Int)
        case join(String)
        case multiply(Double), divide(Double), add(Double)
        case fallback(String)
        case either(String, String)
    }

    enum Part: Sendable, Equatable {
        case text(String)
        case placeholder(StatePath, filters: [Filter])
    }

    let parts: [Part]

    public init(_ source: String) throws(SyntaxError) {
        let utf8 = source.utf8
        var cursor = utf8.startIndex
        let end = utf8.endIndex
        guard let firstOpen = Self.findPair(0x7B, in: utf8, from: cursor, to: end) else {
            if Self.findPair(0x7D, in: utf8, from: cursor, to: end) != nil {
                throw SyntaxError("\"}}\" has no matching \"{{\"")
            }
            self.parts = source.isEmpty ? [] : [.text(source)]
            return
        }
        var parts: [Part] = []
        var open: String.Index? = firstOpen
        while let openIndex = open {
            if Self.findPair(0x7D, in: utf8, from: cursor, to: openIndex) != nil {
                throw SyntaxError("\"}}\" has no matching \"{{\"")
            }
            if cursor < openIndex {
                parts.append(.text(String(source[cursor..<openIndex])))
            }
            let bodyStart = utf8.index(openIndex, offsetBy: 2)
            guard let closeIndex = Self.findPair(0x7D, in: utf8, from: bodyStart, to: end),
                  Self.findPair(0x7B, in: utf8, from: bodyStart, to: closeIndex) == nil else {
                throw SyntaxError("\"{{\" is not closed")
            }
            try parts.append(Self.placeholder(source[bodyStart..<closeIndex]))
            cursor = utf8.index(closeIndex, offsetBy: 2)
            open = Self.findPair(0x7B, in: utf8, from: cursor, to: end)
        }
        if Self.findPair(0x7D, in: utf8, from: cursor, to: end) != nil {
            throw SyntaxError("\"}}\" has no matching \"{{\"")
        }
        if cursor < end {
            parts.append(.text(String(source[cursor..<end])))
        }
        self.parts = parts
    }

    public func render(_ state: ModState) -> String {
        render(state, in: nil)
    }

    func render(_ state: ModState, in context: FormatContext?) -> String {
        switch parts.count {
        case 0:
            return ""
        case 1:
            switch parts[0] {
            case .text(let text): return text
            case .placeholder(let path, let filters): return Filter.apply(filters, to: path.value(in: state), in: context)
            }
        default:
            var result = ""
            for part in parts {
                switch part {
                case .text(let text):
                    result += text
                case .placeholder(let path, let filters):
                    result += Filter.apply(filters, to: path.value(in: state), in: context)
                }
            }
            return result
        }
    }

    private static func findPair(_ byte: UInt8, in utf8: String.UTF8View, from start: String.Index, to end: String.Index) -> String.Index? {
        var index = start
        while index < end {
            if utf8[index] == byte {
                let next = utf8.index(after: index)
                if next < end && utf8[next] == byte {
                    return index
                }
                index = next
            } else {
                utf8.formIndex(after: &index)
            }
        }
        return nil
    }

    private static func placeholder(_ body: Substring) throws(SyntaxError) -> Part {
        let utf8 = body.utf8
        if let pipe = utf8.firstIndex(of: 0x7C) {
            let pathText = Filter.trimmed(body[..<pipe])
            guard let path = StatePath(pathText) else {
                throw SyntaxError("\"{{\(body)}}\" does not start with a valid state key or path")
            }
            var filters: [Filter] = []
            var start = utf8.index(after: pipe)
            while true {
                let nextPipe = utf8[start...].firstIndex(of: 0x7C)
                let end = nextPipe ?? utf8.endIndex
                try filters.append(Filter(body[start..<end]))
                guard let nextPipe else { break }
                start = utf8.index(after: nextPipe)
            }
            return .placeholder(path, filters: filters)
        } else {
            let pathText = Filter.trimmed(body)
            guard let path = StatePath(pathText) else {
                throw SyntaxError("\"{{\(body)}}\" does not start with a valid state key or path")
            }
            return .placeholder(path, filters: [])
        }
    }
}

/// The locale, time zone and clock the filters `number`, `time`, `date` and `ago` format for.
struct FormatContext: Sendable {
    var locale: Locale
    var timeZone: TimeZone
    var now: Date

    static var current: FormatContext {
        FormatContext(locale: .current, timeZone: .current, now: .now)
    }
}

/// A filter chain applied to a number: the `format` of gauges and charts, e.g. `"div:1000|fixed:1"`.
public struct ModValueFormat: Sendable, Equatable {
    let filters: [ModTemplate.Filter]

    public init(_ chain: String) throws(SyntaxError) {
        filters = try ModTemplate.Filter.chain(chain.split(separator: "|", omittingEmptySubsequences: false))
    }

    public func string(for value: Double) -> String {
        string(for: value, in: nil)
    }

    func string(for value: Double, in context: FormatContext?) -> String {
        ModTemplate.Filter.apply(filters, to: value.isFinite ? .number(value) : nil, in: context)
    }
}

/// Bounded thread-safe cache of `RelativeDateTimeFormatter` keyed by locale identifier.
private final class RelativeFormatterCache: Sendable {
    private struct Entry: @unchecked Sendable {
        let identifier: String
        let formatter: RelativeDateTimeFormatter
    }

    private static let maxEntries = 4
    private let entries = Mutex<[Entry]>([])

    func string(for date: Date, relativeTo now: Date, locale: Locale) -> String {
        let identifier = locale.identifier
        return entries.withLock { list in
            if let existing = list.first(where: { $0.identifier == identifier }) {
                return existing.formatter.localizedString(for: date, relativeTo: now)
            }
            let formatter = RelativeDateTimeFormatter()
            formatter.locale = Locale(identifier: identifier)
            // "5 min. ago", "now", "yesterday"; the abbreviated style reads "-5 мин" in Russian.
            formatter.unitsStyle = .short
            formatter.dateTimeStyle = .named
            if list.count >= Self.maxEntries {
                list.removeFirst()
            }
            list.append(Entry(identifier: identifier, formatter: formatter))
            return formatter.localizedString(for: date, relativeTo: now)
        }
    }
}

extension ModTemplate.Filter {
    private static let byteUnits = ["B", "KB", "MB", "GB", "TB", "PB", "EB"]
    private static let bitUnits = ["bit/s", "kbit/s", "Mbit/s", "Gbit/s"]
    private static let relativeFormatterCache = RelativeFormatterCache()

    static func trimmed(_ slice: Substring) -> Substring {
        var result = slice
        while let first = result.first, first.isWhitespace {
            result = result.dropFirst()
        }
        while let last = result.last, last.isWhitespace {
            result = result.dropLast()
        }
        return result
    }

    static func chain(_ segments: some Sequence<Substring>) throws(SyntaxError) -> [Self] {
        var filters: [Self] = []
        for segment in segments {
            try filters.append(Self(segment))
        }
        return filters
    }

    /// Applies `filters` left to right and renders the result as text; a missing value renders nothing.
    static func apply(_ filters: [Self], to value: JSONValue?, in context: FormatContext?) -> String {
        var current = value
        for filter in filters {
            current = filter.apply(to: current, in: context)
        }
        return current?.text ?? ""
    }

    init(_ segment: Substring) throws(SyntaxError) {
        let colon = segment.utf8.firstIndex(of: 0x3A)
        let name = Self.trimmed(segment[..<(colon ?? segment.endIndex)])
        // Texts (`default:`, `join:`, `either:`) are kept exactly as written, spaces included.
        let argument = colon.map { segment[segment.utf8.index(after: $0)...] }
        func integer(in range: ClosedRange<Int>) -> Int? {
            argument.flatMap { Int(Self.trimmed($0)) }.flatMap { range.contains($0) ? $0 : nil }
        }
        func number() -> Double? {
            guard let argument else { return nil }
            let text = Self.trimmed(argument)
            guard Self.isDecimalNumber(text), let value = Double(text), value.isFinite else { return nil }
            return value
        }
        switch name {
        case "fixed":
            guard let decimals = integer(in: 0...10) else {
                throw SyntaxError("fixed needs a number of decimals from 0 to 10, as in fixed:1")
            }
            self = .fixed(decimals)
        case "truncate":
            guard let length = integer(in: 1...500) else {
                throw SyntaxError("truncate needs a length from 1 to 500, as in truncate:20")
            }
            self = .truncate(length)
        case "default":
            guard let argument else {
                throw SyntaxError("default needs a text, as in default:—")
            }
            self = .fallback(String(argument))
        case "join":
            self = .join(argument.map(String.init) ?? ", ")
        case "mul", "add":
            guard let operand = number() else {
                throw SyntaxError("\(name) needs a number, as in \(name):8")
            }
            self = name == "mul" ? .multiply(operand) : .add(operand)
        case "div":
            guard let divisor = number(), divisor != 0 else {
                throw SyntaxError("div needs a number other than 0, as in div:1000")
            }
            self = .divide(divisor)
        case "either":
            guard let argument, let separator = argument.utf8.firstIndex(of: 0x3A) else {
                throw SyntaxError("either needs two texts separated by \":\", as in either:on:off")
            }
            self = .either(String(argument[..<separator]), String(argument[argument.utf8.index(after: separator)...]))
        case "bytes", "rate", "bitrate", "percent", "duration", "round", "number", "time", "date", "ago", "upper", "lower", "count":
            guard argument == nil else {
                throw SyntaxError("the filter \"\(name)\" takes no argument")
            }
            switch name {
            case "bytes": self = .bytes
            case "rate": self = .rate
            case "bitrate": self = .bitrate
            case "percent": self = .percent
            case "duration": self = .duration
            case "round": self = .round
            case "number": self = .number
            case "time": self = .time
            case "date": self = .date
            case "ago": self = .ago
            case "upper": self = .upper
            case "lower": self = .lower
            default: self = .count
            }
        default:
            throw SyntaxError("unknown filter \"\(name)\"")
        }
    }

    private static func isDecimalNumber(_ text: Substring) -> Bool {
        let utf8 = text.utf8
        var index = utf8.startIndex
        let end = utf8.endIndex
        guard index < end else { return false }
        if utf8[index] == 0x2D { // '-'
            utf8.formIndex(after: &index)
            guard index < end else { return false }
        }
        var digits = 0
        while index < end, utf8[index] >= 0x30, utf8[index] <= 0x39 {
            digits += 1
            utf8.formIndex(after: &index)
        }
        guard digits > 0 else { return false }
        if index == end { return true }
        guard utf8[index] == 0x2E else { return false } // '.'
        utf8.formIndex(after: &index)
        var fracDigits = 0
        while index < end, utf8[index] >= 0x30, utf8[index] <= 0x39 {
            fracDigits += 1
            utf8.formIndex(after: &index)
        }
        return fracDigits > 0 && index == end
    }

    /// Each filter acts on the kind of value it is made for and passes anything else through unchanged,
    /// so filters chain with `default`. Numeric filters in particular leave non-numbers alone.
    func apply(to value: JSONValue?, in context: FormatContext?) -> JSONValue? {
        switch (self, value) {
        case (.fallback(let text), _):
            return (value?.text ?? "").isEmpty ? .string(text) : value
        case (.either(let yes, let no), _):
            return .string(value?.isTruthy == true ? yes : no)
        case (.upper, .string(let text)?):
            return .string(text.uppercased())
        case (.lower, .string(let text)?):
            return .string(text.lowercased())
        case (.truncate(let length), .string(let text)?):
            guard text.count > length else { return value }
            var prefix = text.prefix(length - 1)
            while prefix.last?.isWhitespace == true {
                prefix = prefix.dropLast()
            }
            return .string(String(prefix) + "…")
        case (.count, .string(let text)?):
            return .number(Double(text.count))
        case (.count, .array(let array)?):
            return .number(Double(array.count))
        case (.count, .object(let object)?):
            return .number(Double(object.count))
        case (.join(let separator), .array(let array)?):
            return .string(array.filter(\.isScalar).map(\.text).joined(separator: separator))
        case (_, .number(let number)?):
            return apply(to: number, in: context) ?? value
        default:
            return value
        }
    }

    /// The numeric filters; nil for the others, which leave a number unchanged.
    private func apply(to number: Double, in context: FormatContext?) -> JSONValue? {
        switch self {
        case .bytes: return .string(Self.bytes(number))
        case .rate: return .string(Self.bytes(number) + "/s")
        case .bitrate:
            let bits = number * 8
            guard bits.isFinite else { return .null }
            return .string(Self.scaled(bits, units: Self.bitUnits))
        case .percent: return .string(Self.formatFixed(number, decimals: 0) + "%")
        case .duration: return .string(Self.duration(number))
        case .round: return .number(number.rounded())
        case .fixed(let decimals): return .string(Self.formatFixed(number, decimals: decimals))
        case .number:
            let context = context ?? .current
            return .string(number.formatted(.number.precision(.fractionLength(0...2)).locale(context.locale)))
        case .time:
            let context = context ?? .current
            return .string(Date(timeIntervalSince1970: number).formatted(
                Date.FormatStyle(date: .omitted, time: .shortened, locale: context.locale, timeZone: context.timeZone)))
        case .date:
            let context = context ?? .current
            return .string(Date(timeIntervalSince1970: number).formatted(
                Date.FormatStyle(date: .numeric, time: .omitted, locale: context.locale, timeZone: context.timeZone)))
        case .ago:
            return .string(Self.ago(number, in: context ?? .current))
        case .multiply(let factor): return Self.finite(number * factor)
        case .divide(let divisor): return Self.finite(number / divisor)
        case .add(let term): return Self.finite(number + term)
        case .upper, .lower, .truncate, .count, .join, .fallback, .either: return nil
        }
    }

    /// Formats `value` with `decimals` fractional digits in the C/POSIX locale without NSString bridging.
    private static func formatFixed(_ value: Double, decimals: Int) -> String {
        withUnsafeTemporaryAllocation(of: CChar.self, capacity: 64) { buffer in
            guard let base = buffer.baseAddress else {
                return String(format: "%.\(decimals)f", value)
            }
            let count = withVaList([Int32(decimals), value]) { args in
                vsnprintf_l(base, buffer.count, nil, "%.*f", args)
            }
            if count >= 0 && Int(count) < buffer.count {
                return String(decoding: UnsafeRawBufferPointer(start: base, count: Int(count)), as: UTF8.self)
            }
            return String(format: "%.\(decimals)f", value)
        }
    }

    /// Arithmetic that overflows renders nothing rather than "inf".
    private static func finite(_ number: Double) -> JSONValue? {
        number.isFinite ? .number(number) : .null
    }

    static func ago(_ seconds: Double, in context: FormatContext) -> String {
        relativeFormatterCache.string(for: Date(timeIntervalSince1970: seconds), relativeTo: context.now, locale: context.locale)
    }

    /// Decimal units, as Finder shows them: `512 B`, `1.5 GB`, `12 MB`.
    static func bytes(_ count: Double) -> String {
        scaled(count, units: byteUnits)
    }

    /// `count` in steps of 1000 through `units`, with at most one decimal.
    static func scaled(_ count: Double, units: [String]) -> String {
        var scaled = count
        var unit = 0
        // 999.96 KB must become 1 MB, not "1000 KB".
        while abs(scaled) >= 999.95, unit < units.count - 1 {
            scaled /= 1000
            unit += 1
        }
        if unit == 0 {
            if count >= 0 {
                return "\(Int(count.rounded(.toNearestOrEven))) \(units[0])"
            }
            return "\(formatFixed(count, decimals: 0)) \(units[0])"
        }
        let tenthsInt = (scaled * 10).rounded()
        if abs(tenthsInt) < 9_007_199_254_740_992 {
            let n = Int64(tenthsInt)
            let whole = n / 10
            let frac = abs(n % 10)
            return frac == 0 ? "\(whole) \(units[unit])" : "\(whole).\(frac) \(units[unit])"
        }
        let tenths = tenthsInt / 10
        let digits = tenths == tenths.rounded() ? formatFixed(tenths, decimals: 0) : formatFixed(tenths, decimals: 1)
        return "\(digits) \(units[unit])"
    }

    /// The two largest units: `45s`, `3m 20s`, `2h 05m`, `1d 4h`.
    static func duration(_ seconds: Double) -> String {
        let sign = seconds < 0 ? "-" : ""
        let total = abs(seconds).rounded(.down)
        if total < 9_007_199_254_740_992 {
            let secsTotal = Int64(total)
            let days = secsTotal / 86_400
            let hours = (secsTotal % 86_400) / 3_600
            let minutes = (secsTotal % 3_600) / 60
            let secs = secsTotal % 60
            @inline(__always) func padded(_ value: Int64) -> String {
                value < 10 ? "0\(value)" : "\(value)"
            }
            if days > 0 { return "\(sign)\(days)d \(hours)h" }
            if hours > 0 { return "\(sign)\(hours)h \(padded(minutes))m" }
            if minutes > 0 { return "\(sign)\(minutes)m \(padded(secs))s" }
            return "\(sign)\(secs)s"
        }
        let days = (total / 86_400).rounded(.down)
        let hours = (total.truncatingRemainder(dividingBy: 86_400) / 3_600).rounded(.down)
        let minutes = (total.truncatingRemainder(dividingBy: 3_600) / 60).rounded(.down)
        let secs = total.truncatingRemainder(dividingBy: 60)
        func whole(_ value: Double) -> String { String(format: "%.0f", value) }
        func padded(_ value: Double) -> String { String(format: "%02.0f", value) }
        if days > 0 { return "\(sign)\(whole(days))d \(whole(hours))h" }
        if hours > 0 { return "\(sign)\(whole(hours))h \(padded(minutes))m" }
        if minutes > 0 { return "\(sign)\(whole(minutes))m \(padded(secs))s" }
        return "\(sign)\(whole(secs))s"
    }
}
