import Foundation

/// Arithmetic only. Exponents associate to the right and bind more tightly than a leading sign.
struct CommandCalculator {
    private var rest: Substring
    private var operated = false

    static func evaluate(_ input: String) -> Double? {
        guard input.utf8.count <= 512 else { return nil }
        var parser = Self(rest: input.lowercased()[...])
        guard let answer = parser.sum(0), parser.operated, answer.isFinite else { return nil }
        parser.spaces()
        return parser.rest.isEmpty ? answer : nil
    }

    static func result(_ input: String) -> String? {
        guard let answer = evaluate(input) else { return nil }
        let digits = String(format: "%.14g", answer == 0 ? 0 : answer)
        return digits.replacingOccurrences(of: ".", with: Locale.current.decimalSeparator ?? ".")
    }

    private mutating func spaces() {
        while rest.first?.isWhitespace == true { rest.removeFirst() }
    }

    private mutating func take(_ token: String) -> Bool {
        spaces()
        guard rest.hasPrefix(token) else { return false }
        rest.removeFirst(token.count)
        return true
    }

    private mutating func sum(_ depth: Int) -> Double? {
        guard var value = product(depth) else { return nil }
        while true {
            let plus = take("+")
            guard plus || take("-") || take("−") else { return value }
            guard let rhs = product(depth) else { return nil }
            value += plus ? rhs : -rhs
            operated = true
        }
    }

    private mutating func product(_ depth: Int) -> Double? {
        guard var value = factor(depth) else { return nil }
        while true {
            let multiply = take("*") || take("×") || take("of") || take("от")
            guard multiply || take("/") || take("÷") else { return value }
            guard let rhs = factor(depth), multiply || rhs != 0 else { return nil }
            value = multiply ? value * rhs : value / rhs
            operated = true
        }
    }

    private mutating func factor(_ depth: Int) -> Double? {
        guard depth < 48 else { return nil }
        if take("-") || take("−") { return factor(depth + 1).map { -$0 } }
        if take("+") { return factor(depth + 1) }
        var value: Double
        if take("(") {
            guard let inside = sum(depth + 1), take(")") else { return nil }
            value = inside
        } else {
            let digits = rest.prefix { $0.isNumber || $0 == "." || $0 == "," }
            guard !digits.isEmpty, let number = Double(digits.replacingOccurrences(of: ",", with: ".")),
                  number.isFinite else { return nil }
            rest.removeFirst(digits.count)
            value = number
        }
        if take("%") {
            operated = true
            value /= 100
        }
        if take("^") {
            guard let exponent = factor(depth + 1) else { return nil }
            operated = true
            value = pow(value, exponent)
        }
        return value.isFinite ? value : nil
    }
}
