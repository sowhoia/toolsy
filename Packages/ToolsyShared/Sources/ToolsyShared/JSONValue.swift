import Foundation

/// A JSON value. Mod settings, live state and command output are all expressed with it.
public enum JSONValue: Sendable, Hashable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])
}

/// The state of one mod: persisted settings plus live values reported by its commands.
public typealias ModState = [String: JSONValue]

extension JSONValue: Codable {
    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode(Double.self) {
            self = .number(value)
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode([String: JSONValue].self) {
            self = .object(value)
        } else {
            self = .array(try container.decode([JSONValue].self))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case .bool(let value): try container.encode(value)
        case .number(let value): try container.encode(value)
        case .string(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        }
    }
}

extension JSONValue {
    /// The deepest nesting of arrays and objects accepted from outside the app: manifests, command output,
    /// saved state. Decoding, comparing and freeing a value recurse once per level and a task's stack is
    /// 512 KB, so a crafted file nested a few hundred levels deep would crash Toolsy; no mod needs more than
    /// a handful of levels.
    public static let maxNesting = 64

    /// Decodes JSON that came from outside the app, refusing input nested deeper than `maxNesting` before the
    /// recursive decoder sees it. The refusal is a `DecodingError.dataCorrupted`, like any other bad input.
    /// A `JSONValue` is read by a strict one-pass parser; what it refuses goes to `JSONDecoder` as before, which
    /// still takes what it always took (a trailing comma, a byte order mark) and explains the rest in its words.
    public static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        // The cast cannot fail: T is JSONValue.
        if T.self == JSONValue.self, let value = try? JSONParser.parse(data, maxNesting: maxNesting) as? T {
            return value
        }
        guard nesting(of: data) <= maxNesting else {
            throw DecodingError.dataCorrupted(DecodingError.Context(
                codingPath: [], debugDescription: "the JSON is nested more than \(maxNesting) levels deep"
            ))
        }
        return try JSONDecoder().decode(type, from: data)
    }

    /// How deeply arrays and objects nest in `data`, counting brackets outside strings and stopping once past
    /// `maxNesting`. It says nothing about whether the rest is valid JSON; the decoder decides that.
    static func nesting(of data: Data) -> Int {
        data.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            var depth = 0
            var deepest = 0
            var inString = false
            var escaped = false
            for byte in bytes {
                if inString {
                    if escaped {
                        escaped = false
                    } else if byte == UInt8(ascii: "\\") {
                        escaped = true
                    } else if byte == UInt8(ascii: "\"") {
                        inString = false
                    }
                    continue
                }
                switch byte {
                case UInt8(ascii: "\""):
                    inString = true
                case UInt8(ascii: "["), UInt8(ascii: "{"):
                    depth += 1
                    if depth > deepest {
                        deepest = depth
                        if deepest > maxNesting { return deepest }
                    }
                case UInt8(ascii: "]"), UInt8(ascii: "}"):
                    if depth > 0 { depth -= 1 }
                default:
                    break
                }
            }
            return deepest
        }
    }

    public var boolValue: Bool? {
        if case .bool(let value) = self { value } else { nil }
    }

    public var numberValue: Double? {
        if case .number(let value) = self { value } else { nil }
    }

    public var stringValue: String? {
        if case .string(let value) = self { value } else { nil }
    }

    public var arrayValue: [JSONValue]? {
        if case .array(let value) = self { value } else { nil }
    }

    public var objectValue: [String: JSONValue]? {
        if case .object(let value) = self { value } else { nil }
    }

    /// Whether the value is a string, number or boolean.
    public var isScalar: Bool {
        switch self {
        case .bool, .number, .string: true
        case .null, .array, .object: false
        }
    }

    /// Truthiness used by `when` / `disabled` expressions and by the reserved `enabled` key.
    public var isTruthy: Bool {
        switch self {
        case .null: false
        case .bool(let value): value
        case .number(let value): value != 0
        case .string(let value): !value.isEmpty
        case .array(let value): !value.isEmpty
        case .object(let value): !value.isEmpty
        }
    }

    /// Plain text form: what `{{key}}` renders without a filter and what `TOOLSY_STATE_*` variables carry.
    public var text: String {
        switch self {
        case .null: ""
        case .bool(let value): value ? "true" : "false"
        case .number(let value): Self.text(for: value)
        case .string(let value): value
        case .array, .object: compactJSON
        }
    }

    private static func text(for number: Double) -> String {
        // Whole numbers print without a trailing ".0"; 2^53 is where doubles stop being exact integers.
        if number == number.rounded(), abs(number) < 9_007_199_254_740_992 {
            return String(Int64(number))
        }
        return String(number)
    }

    private var compactJSON: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(self) else { return "" }
        return String(decoding: data, as: UTF8.self)
    }
}

extension JSONValue: ExpressibleByNilLiteral, ExpressibleByBooleanLiteral, ExpressibleByIntegerLiteral,
    ExpressibleByFloatLiteral, ExpressibleByStringLiteral, ExpressibleByArrayLiteral, ExpressibleByDictionaryLiteral {
    public init(nilLiteral: ()) { self = .null }
    public init(booleanLiteral value: Bool) { self = .bool(value) }
    public init(integerLiteral value: Int) { self = .number(Double(value)) }
    public init(floatLiteral value: Double) { self = .number(value) }
    public init(stringLiteral value: String) { self = .string(value) }
    public init(arrayLiteral elements: JSONValue...) { self = .array(elements) }
    public init(dictionaryLiteral elements: (String, JSONValue)...) {
        self = .object(Dictionary(elements, uniquingKeysWith: { _, last in last }))
    }
}

/// Single-pass RFC 8259 UTF-8 parser for `JSONValue` enforcing `maxNesting` inline.
struct JSONParser {
    private let bytes: UnsafeBufferPointer<UInt8>
    private let maxNesting: Int
    private var index = 0
    private var depth = 0

    static func parse(_ data: Data, maxNesting: Int) throws -> JSONValue {
        try data.withUnsafeBytes { raw in
            var parser = JSONParser(bytes: raw.bindMemory(to: UInt8.self), maxNesting: maxNesting)
            return try parser.parseDocument()
        }
    }

    private mutating func parseDocument() throws -> JSONValue {
        skipWhitespace()
        let value = try parseValue()
        skipWhitespace()
        guard index == bytes.count else {
            throw corrupted("The given data was not valid JSON.")
        }
        return value
    }

    private mutating func skipWhitespace() {
        while index < bytes.count {
            switch bytes[index] {
            case 0x20, 0x09, 0x0A, 0x0D:
                index += 1
            default:
                return
            }
        }
    }

    private mutating func parseValue() throws -> JSONValue {
        guard index < bytes.count else {
            throw corrupted("The given data was not valid JSON.")
        }
        switch bytes[index] {
        case 0x22: // "
            return .string(try parseString())
        case 0x7B: // {
            return try parseObject()
        case 0x5B: // [
            return try parseArray()
        case 0x74: // t
            try expectLiteral(0x74, 0x72, 0x75, 0x65) // true
            return .bool(true)
        case 0x66: // f
            try expectLiteral(0x66, 0x61, 0x6C, 0x73, 0x65) // false
            return .bool(false)
        case 0x6E: // n
            try expectLiteral(0x6E, 0x75, 0x6C, 0x6C) // null
            return .null
        case 0x2D, 0x30...0x39: // - or 0-9
            return .number(try parseNumber())
        default:
            throw corrupted("The given data was not valid JSON.")
        }
    }

    private mutating func expectLiteral(_ b0: UInt8, _ b1: UInt8, _ b2: UInt8, _ b3: UInt8) throws {
        guard index + 4 <= bytes.count,
              bytes[index] == b0, bytes[index + 1] == b1,
              bytes[index + 2] == b2, bytes[index + 3] == b3 else {
            throw corrupted("The given data was not valid JSON.")
        }
        index += 4
    }

    private mutating func expectLiteral(_ b0: UInt8, _ b1: UInt8, _ b2: UInt8, _ b3: UInt8, _ b4: UInt8) throws {
        guard index + 5 <= bytes.count,
              bytes[index] == b0, bytes[index + 1] == b1,
              bytes[index + 2] == b2, bytes[index + 3] == b3,
              bytes[index + 4] == b4 else {
            throw corrupted("The given data was not valid JSON.")
        }
        index += 5
    }

    private mutating func parseArray() throws -> JSONValue {
        index += 1 // [
        depth += 1
        if depth > maxNesting {
            throw corrupted("the JSON is nested more than \(maxNesting) levels deep")
        }
        defer { depth -= 1 }

        skipWhitespace()
        if index < bytes.count, bytes[index] == 0x5D { // ]
            index += 1
            return .array([])
        }

        var elements: [JSONValue] = []
        while true {
            elements.append(try parseValue())
            skipWhitespace()
            guard index < bytes.count else {
                throw corrupted("The given data was not valid JSON.")
            }
            let next = bytes[index]
            if next == 0x2C { // ,
                index += 1
                skipWhitespace()
            } else if next == 0x5D { // ]
                index += 1
                return .array(elements)
            } else {
                throw corrupted("The given data was not valid JSON.")
            }
        }
    }

    private mutating func parseObject() throws -> JSONValue {
        index += 1 // {
        depth += 1
        if depth > maxNesting {
            throw corrupted("the JSON is nested more than \(maxNesting) levels deep")
        }
        defer { depth -= 1 }

        skipWhitespace()
        if index < bytes.count, bytes[index] == 0x7D { // }
            index += 1
            return .object([:])
        }

        var members: [String: JSONValue] = [:]
        while true {
            guard index < bytes.count, bytes[index] == 0x22 else {
                throw corrupted("The given data was not valid JSON.")
            }
            let key = try parseString()
            skipWhitespace()
            guard index < bytes.count, bytes[index] == 0x3A else { // :
                throw corrupted("The given data was not valid JSON.")
            }
            index += 1
            skipWhitespace()
            members[key] = try parseValue()
            skipWhitespace()
            guard index < bytes.count else {
                throw corrupted("The given data was not valid JSON.")
            }
            let next = bytes[index]
            if next == 0x2C { // ,
                index += 1
                skipWhitespace()
            } else if next == 0x7D { // }
                index += 1
                return .object(members)
            } else {
                throw corrupted("The given data was not valid JSON.")
            }
        }
    }

    private mutating func parseString() throws -> String {
        index += 1 // opening "
        let start = index
        while index < bytes.count {
            let byte = bytes[index]
            if byte == 0x22 { // closing "
                let slice = bytes[start..<index]
                index += 1
                guard let string = String(bytes: slice, encoding: .utf8) else {
                    throw corrupted("The given data was not valid JSON.")
                }
                return string
            }
            if byte == 0x5C { // \
                return try parseEscapedString(from: start)
            }
            if byte < 0x20 {
                throw corrupted("The given data was not valid JSON.")
            }
            index += 1
        }
        throw corrupted("The given data was not valid JSON.")
    }

    private mutating func parseEscapedString(from start: Int) throws -> String {
        var output: [UInt8] = []
        var chunkStart = start
        while index < bytes.count {
            let byte = bytes[index]
            if byte == 0x22 { // "
                if chunkStart < index {
                    output.append(contentsOf: bytes[chunkStart..<index])
                }
                index += 1
                guard let string = String(bytes: output, encoding: .utf8) else {
                    throw corrupted("The given data was not valid JSON.")
                }
                return string
            }
            if byte == 0x5C { // \
                if chunkStart < index {
                    output.append(contentsOf: bytes[chunkStart..<index])
                }
                index += 1
                guard index < bytes.count else {
                    throw corrupted("The given data was not valid JSON.")
                }
                switch bytes[index] {
                case 0x22: output.append(0x22); index += 1 // \"
                case 0x5C: output.append(0x5C); index += 1 // \\
                case 0x2F: output.append(0x2F); index += 1 // \/
                case 0x62: output.append(0x08); index += 1 // \b
                case 0x66: output.append(0x0C); index += 1 // \f
                case 0x6E: output.append(0x0A); index += 1 // \n
                case 0x72: output.append(0x0D); index += 1 // \r
                case 0x74: output.append(0x09); index += 1 // \t
                case 0x75: // \uXXXX
                    index += 1
                    let first = try parseHex4()
                    if (0xD800...0xDBFF).contains(first) {
                        guard index + 2 <= bytes.count, bytes[index] == 0x5C, bytes[index + 1] == 0x75 else {
                            throw corrupted("The given data was not valid JSON.")
                        }
                        index += 2
                        let second = try parseHex4()
                        guard (0xDC00...0xDFFF).contains(second) else {
                            throw corrupted("The given data was not valid JSON.")
                        }
                        let scalarValue = 0x10000 + ((UInt32(first) - 0xD800) << 10) + (UInt32(second) - 0xDC00)
                        guard let scalar = UnicodeScalar(scalarValue) else {
                            throw corrupted("The given data was not valid JSON.")
                        }
                        output.append(contentsOf: scalar.utf8)
                    } else if (0xDC00...0xDFFF).contains(first) {
                        throw corrupted("The given data was not valid JSON.")
                    } else {
                        guard let scalar = UnicodeScalar(first) else {
                            throw corrupted("The given data was not valid JSON.")
                        }
                        output.append(contentsOf: scalar.utf8)
                    }
                default:
                    throw corrupted("The given data was not valid JSON.")
                }
                chunkStart = index
            } else if byte < 0x20 {
                throw corrupted("The given data was not valid JSON.")
            } else {
                index += 1
            }
        }
        throw corrupted("The given data was not valid JSON.")
    }

    private mutating func parseHex4() throws -> UInt16 {
        guard index + 4 <= bytes.count else {
            throw corrupted("The given data was not valid JSON.")
        }
        var value: UInt16 = 0
        for _ in 0..<4 {
            let byte = bytes[index]
            index += 1
            let nibble: UInt16
            switch byte {
            case 0x30...0x39: nibble = UInt16(byte - 0x30)
            case 0x41...0x46: nibble = UInt16(byte - 0x41 + 10)
            case 0x61...0x66: nibble = UInt16(byte - 0x61 + 10)
            default: throw corrupted("The given data was not valid JSON.")
            }
            value = (value << 4) | nibble
        }
        return value
    }

    private mutating func parseNumber() throws -> Double {
        let start = index
        var negative = false
        if bytes[index] == 0x2D { // -
            negative = true
            index += 1
        }
        guard index < bytes.count else {
            throw corrupted("The given data was not valid JSON.")
        }
        var isInteger = true
        var intValue: UInt64 = 0
        var overflow = false
        if bytes[index] == 0x30 { // 0
            index += 1
            if index < bytes.count, (0x30...0x39).contains(bytes[index]) {
                throw corrupted("The given data was not valid JSON.")
            }
        } else if (0x31...0x39).contains(bytes[index]) {
            while index < bytes.count, (0x30...0x39).contains(bytes[index]) {
                let digit = UInt64(bytes[index] - 0x30)
                if !overflow {
                    let (mul, mOv) = intValue.multipliedReportingOverflow(by: 10)
                    let (add, aOv) = mul.addingReportingOverflow(digit)
                    if mOv || aOv { overflow = true } else { intValue = add }
                }
                index += 1
            }
        } else {
            throw corrupted("The given data was not valid JSON.")
        }
        if index < bytes.count, bytes[index] == 0x2E { // .
            isInteger = false
            index += 1
            guard index < bytes.count, (0x30...0x39).contains(bytes[index]) else {
                throw corrupted("The given data was not valid JSON.")
            }
            while index < bytes.count, (0x30...0x39).contains(bytes[index]) {
                index += 1
            }
        }
        if index < bytes.count, bytes[index] == 0x65 || bytes[index] == 0x45 { // e / E
            isInteger = false
            index += 1
            if index < bytes.count, bytes[index] == 0x2B || bytes[index] == 0x2D { // + / -
                index += 1
            }
            guard index < bytes.count, (0x30...0x39).contains(bytes[index]) else {
                throw corrupted("The given data was not valid JSON.")
            }
            while index < bytes.count, (0x30...0x39).contains(bytes[index]) {
                index += 1
            }
        }
        if isInteger && !overflow && intValue <= 9_007_199_254_740_992 {
            let value = Double(intValue)
            return negative ? -value : value
        }
        guard let value = Double(String(decoding: bytes[start..<index], as: UTF8.self)), value.isFinite else {
            throw corrupted("The given data was not valid JSON.")
        }
        return value
    }

    private func corrupted(_ message: String) -> DecodingError {
        DecodingError.dataCorrupted(DecodingError.Context(codingPath: [], debugDescription: message))
    }
}
