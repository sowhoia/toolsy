import Foundation
import ToolsyShared

/// A `when` / `disabled` expression, as specified in MOD_FORMAT.md ("Expressions").
///
/// Grammar, loosest first: `or := and ('||' and)*`, `and := not ('&&' not)*`,
/// `not := '!' not | comparison`, `comparison := sum (op sum)?`, `sum := product (('+' | '-') product)*`,
/// `product := operand (('*' | '/' | '%') operand)*`,
/// `operand := path | number | string | true | false | null | '(' or ')'`.
public struct ModExpression: Sendable, Equatable {
    enum Comparison: String, Sendable {
        case equal = "==", notEqual = "!=", less = "<", lessOrEqual = "<=", greater = ">", greaterOrEqual = ">="
        case contains
    }

    enum Arithmetic: String, Sendable {
        case add = "+", subtract = "-", multiply = "*", divide = "/", remainder = "%"
    }

    indirect enum Node: Sendable, Equatable {
        case path(StatePath)
        case literal(JSONValue)
        case not(Node)
        case and(Node, Node)
        case or(Node, Node)
        case compare(Node, Comparison, Node)
        case arithmetic(Node, Arithmetic, Node)
    }

    let root: Node

    /// Far beyond any condition a page needs. Parsing, evaluating and freeing a tree recurse once per level,
    /// so these bounds keep a crafted manifest from overflowing the stack (a task has 512 KB) before anyone
    /// has confirmed installing it.
    static let maxTokens = 256
    static let maxNesting = 32

    public init(_ source: String) throws(SyntaxError) {
        let tokens = try Self.tokens(of: source)
        guard tokens.count <= Self.maxTokens else {
            throw SyntaxError("the expression is longer than \(Self.maxTokens) tokens")
        }
        var parser = Parser(tokens: tokens)
        root = try parser.parseOr()
        if let extra = parser.peek {
            throw SyntaxError("unexpected \(extra.description)")
        }
    }

    public func evaluate(_ state: ModState) -> Bool {
        Self.isTrue(root, in: state)
    }

    private static func isTrue(_ node: Node, in state: ModState) -> Bool {
        switch node {
        case .path, .literal, .arithmetic: value(of: node, in: state).isTruthy
        case .not(let operand): !isTrue(operand, in: state)
        case .and(let left, let right): isTrue(left, in: state) && isTrue(right, in: state)
        case .or(let left, let right): isTrue(left, in: state) || isTrue(right, in: state)
        case .compare(let left, let comparison, let right):
            compare(value(of: left, in: state), comparison, value(of: right, in: state))
        }
    }

    private static func value(of node: Node, in state: ModState) -> JSONValue {
        switch node {
        case .path(let path): path.value(in: state) ?? .null
        case .literal(let value): value
        case .arithmetic(let left, let operation, let right):
            calculate(value(of: left, in: state), operation, value(of: right, in: state))
        default: .bool(isTrue(node, in: state))
        }
    }

    /// Arithmetic means something only between numbers; anything else, and a division by zero, is null.
    private static func calculate(_ left: JSONValue, _ operation: Arithmetic, _ right: JSONValue) -> JSONValue {
        guard let left = left.numberValue, let right = right.numberValue else { return .null }
        let result = switch operation {
        case .add: left + right
        case .subtract: left - right
        case .multiply: left * right
        case .divide: left / right
        case .remainder: left.truncatingRemainder(dividingBy: right)
        }
        return result.isFinite ? .number(result) : .null
    }

    private static func compare(_ left: JSONValue, _ comparison: Comparison, _ right: JSONValue) -> Bool {
        switch comparison {
        case .equal: return left == right
        case .notEqual: return left != right
        case .contains:
            switch (left, right) {
            case (.string(let text), .string(let part)): return part.isEmpty || text.contains(part)
            case (.array(let elements), _) where right.isScalar: return elements.contains(right)
            default: return false
            }
        default:
            // Ordering means something only between numbers.
            guard let left = left.numberValue, let right = right.numberValue else { return false }
            return switch comparison {
            case .less: left < right
            case .lessOrEqual: left <= right
            case .greater: left > right
            default: left >= right
            }
        }
    }
}

extension ModExpression {
    enum Token: Equatable {
        case word(String)
        case number(Double)
        case string(String)
        case or
        case and
        case not
        case leftParen
        case rightParen
        case comparison(Comparison)
        case arithmetic(Arithmetic)

        var description: String {
            switch self {
            case .word(let word): "\"\(word)\""
            case .number(let number): "\"\(JSONValue.number(number).text)\""
            case .string(let text): "'\(text)'"
            case .or: "\"||\""
            case .and: "\"&&\""
            case .not: "\"!\""
            case .leftParen: "\"(\""
            case .rightParen: "\")\""
            case .comparison(let comparison): "\"\(comparison.rawValue)\""
            case .arithmetic(let arithmetic): "\"\(arithmetic.rawValue)\""
            }
        }

        /// Whether a `-` after this token subtracts rather than starting a negative number.
        var endsOperand: Bool {
            switch self {
            case .word, .number, .string, .rightParen: true
            case .or, .and, .not, .leftParen, .comparison, .arithmetic: false
            }
        }
    }

    static func tokens(of source: String) throws(SyntaxError) -> [Token] {
        var tokens: [Token] = []
        let utf8 = source.utf8
        tokens.reserveCapacity(min(utf8.count / 2 + 1, 16))
        var index = utf8.startIndex
        let end = utf8.endIndex

        @inline(__always) func isWordStart(_ byte: UInt8) -> Bool {
            (byte >= 0x41 && byte <= 0x5A) || (byte >= 0x61 && byte <= 0x7A) || byte == 0x5F
        }
        @inline(__always) func isDigit(_ byte: UInt8) -> Bool {
            byte >= 0x30 && byte <= 0x39
        }
        @inline(__always) func isWordPart(_ byte: UInt8) -> Bool {
            isWordStart(byte) || isDigit(byte)
        }
        @inline(__always) func isASCIIWhitespace(_ byte: UInt8) -> Bool {
            byte == 0x20 || (byte >= 0x09 && byte <= 0x0D)
        }

        while index < end {
            let byte = utf8[index]
            if byte >= 0x80 {
                let character = source[index]
                if character.isWhitespace {
                    index = source.index(after: index)
                    continue
                }
                throw SyntaxError("unexpected \"\(character)\"")
            }
            if isASCIIWhitespace(byte) {
                utf8.formIndex(after: &index)
            } else if isWordStart(byte) {
                let start = index
                // A path continues through dots: `disk.free`, `rows.0.title`.
                utf8.formIndex(after: &index)
                while index < end {
                    let next = utf8[index]
                    if isWordPart(next) || next == 0x2E {
                        utf8.formIndex(after: &index)
                    } else {
                        break
                    }
                }
                let slice = source[start..<index]
                if slice == "contains" {
                    tokens.append(.comparison(.contains))
                } else {
                    tokens.append(.word(String(slice)))
                }
            } else if isDigit(byte) || (byte == 0x2D && {
                let next = utf8.index(after: index)
                return next < end && isDigit(utf8[next]) && !(tokens.last?.endsOperand ?? false)
            }()) {
                let start = index
                utf8.formIndex(after: &index)
                while index < end, isDigit(utf8[index]) {
                    utf8.formIndex(after: &index)
                }
                if index < end, utf8[index] == 0x2E {
                    let afterDot = utf8.index(after: index)
                    if afterDot < end, isDigit(utf8[afterDot]) {
                        index = utf8.index(after: afterDot)
                        while index < end, isDigit(utf8[index]) {
                            utf8.formIndex(after: &index)
                        }
                    }
                }
                let slice = source[start..<index]
                guard let number = Double(slice), number.isFinite else { throw SyntaxError("\"\(slice)\" is not a number") }
                tokens.append(.number(number))
            } else if byte == 0x27 || byte == 0x22 {
                let contentStart = utf8.index(after: index)
                guard let close = utf8[contentStart..<end].firstIndex(of: byte) else {
                    throw SyntaxError("a string is not closed with \(Character(UnicodeScalar(byte)))")
                }
                tokens.append(.string(String(source[contentStart..<close])))
                index = utf8.index(after: close)
            } else {
                let nextIndex = utf8.index(after: index)
                let nextByte: UInt8? = nextIndex < end ? utf8[nextIndex] : nil
                switch (byte, nextByte) {
                case (0x7C, 0x7C?):
                    tokens.append(.or)
                    index = utf8.index(after: nextIndex)
                case (0x26, 0x26?):
                    tokens.append(.and)
                    index = utf8.index(after: nextIndex)
                case (0x3D, 0x3D?):
                    tokens.append(.comparison(.equal))
                    index = utf8.index(after: nextIndex)
                case (0x21, 0x3D?):
                    tokens.append(.comparison(.notEqual))
                    index = utf8.index(after: nextIndex)
                case (0x3C, 0x3D?):
                    tokens.append(.comparison(.lessOrEqual))
                    index = utf8.index(after: nextIndex)
                case (0x3E, 0x3D?):
                    tokens.append(.comparison(.greaterOrEqual))
                    index = utf8.index(after: nextIndex)
                case (0x21, _):
                    tokens.append(.not)
                    index = nextIndex
                case (0x3C, _):
                    tokens.append(.comparison(.less))
                    index = nextIndex
                case (0x3E, _):
                    tokens.append(.comparison(.greater))
                    index = nextIndex
                case (0x28, _):
                    tokens.append(.leftParen)
                    index = nextIndex
                case (0x29, _):
                    tokens.append(.rightParen)
                    index = nextIndex
                case (0x2B, _):
                    tokens.append(.arithmetic(.add))
                    index = nextIndex
                case (0x2D, _):
                    tokens.append(.arithmetic(.subtract))
                    index = nextIndex
                case (0x2A, _):
                    tokens.append(.arithmetic(.multiply))
                    index = nextIndex
                case (0x2F, _):
                    tokens.append(.arithmetic(.divide))
                    index = nextIndex
                case (0x25, _):
                    tokens.append(.arithmetic(.remainder))
                    index = nextIndex
                default:
                    throw SyntaxError("unexpected \"\(source[index])\"")
                }
            }
        }
        return tokens
    }

    struct Parser {
        let tokens: [Token]
        var position = 0
        /// Parentheses and `!` open so far; each recurses.
        private var depth = 0

        init(tokens: [Token]) {
            self.tokens = tokens
        }

        var peek: Token? {
            position < tokens.count ? tokens[position] : nil
        }

        private mutating func take(_ token: Token) -> Bool {
            guard peek == token else { return false }
            position += 1
            return true
        }

        mutating func parseOr() throws(SyntaxError) -> Node {
            var node = try parseAnd()
            while take(.or) { node = .or(node, try parseAnd()) }
            return node
        }

        private mutating func parseAnd() throws(SyntaxError) -> Node {
            var node = try parseNot()
            while take(.and) { node = .and(node, try parseNot()) }
            return node
        }

        private mutating func parseNot() throws(SyntaxError) -> Node {
            guard take(.not) else { return try parseComparison() }
            return .not(try nested { (parser: inout Parser) throws(SyntaxError) in try parser.parseNot() })
        }

        private mutating func nested(_ parse: (inout Parser) throws(SyntaxError) -> Node) throws(SyntaxError) -> Node {
            depth += 1
            defer { depth -= 1 }
            guard depth <= ModExpression.maxNesting else {
                throw SyntaxError("the expression is nested more than \(ModExpression.maxNesting) levels deep")
            }
            return try parse(&self)
        }

        private mutating func parseComparison() throws(SyntaxError) -> Node {
            let left = try parseSum()
            guard case .comparison(let comparison)? = peek else { return left }
            position += 1
            let right = try parseSum()
            if case .comparison? = peek {
                throw SyntaxError("only one comparison is allowed without parentheses")
            }
            return .compare(left, comparison, right)
        }

        private mutating func parseSum() throws(SyntaxError) -> Node {
            var node = try parseProduct()
            while case .arithmetic(let operation)? = peek, operation == .add || operation == .subtract {
                position += 1
                node = .arithmetic(node, operation, try parseProduct())
            }
            return node
        }

        private mutating func parseProduct() throws(SyntaxError) -> Node {
            var node = try parseOperand()
            while case .arithmetic(let operation)? = peek,
                  operation == .multiply || operation == .divide || operation == .remainder {
                position += 1
                node = .arithmetic(node, operation, try parseOperand())
            }
            return node
        }

        private mutating func parseOperand() throws(SyntaxError) -> Node {
            guard let token = peek else {
                throw SyntaxError("the expression ends where a value is expected")
            }
            position += 1
            switch token {
            case .number(let number): return .literal(.number(number))
            case .string(let text): return .literal(.string(text))
            case .word("true"): return .literal(true)
            case .word("false"): return .literal(false)
            case .word("null"): return .literal(nil)
            case .word(let word):
                guard let path = StatePath(word) else { throw SyntaxError("\"\(word)\" is not a valid state key or path") }
                return .path(path)
            case .leftParen:
                let inner = try nested { (parser: inout Parser) throws(SyntaxError) in try parser.parseOr() }
                guard take(.rightParen) else { throw SyntaxError("\"(\" is not closed") }
                return inner
            case .or, .and, .not, .rightParen, .comparison, .arithmetic:
                throw SyntaxError("unexpected \(token.description) where a value is expected")
            }
        }
    }
}
