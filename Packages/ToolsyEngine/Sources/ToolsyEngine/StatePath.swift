import Foundation
import ToolsyShared

/// `key` or `key.step.…`, as templates and expressions name a value: the first segment is a state key,
/// each further one indexes an object by key or an array by a non-negative integer.
struct StatePath: Sendable, Equatable {
    struct Step: Sendable, Equatable {
        let key: String
        let index: Int?
    }

    let key: String
    let steps: [Step]

    /// Nil unless `text` is a valid key followed by steps of 1–64 letters, digits or `_`.
    init?(_ text: String) {
        self.init(text[...])
    }

    init?(_ text: Substring) {
        let utf8 = text.utf8
        guard !utf8.isEmpty else { return nil }
        if let dot = utf8.firstIndex(of: 0x2E) {
            let first = utf8[..<dot]
            guard Self.isValidKeyBytes(first) else { return nil }
            var parsedSteps: [Step] = []
            var start = utf8.index(after: dot)
            while true {
                let nextDot = utf8[start...].firstIndex(of: 0x2E)
                let end = nextDot ?? utf8.endIndex
                let segment = utf8[start..<end]
                guard Self.isValidStepBytes(segment) else { return nil }
                let stepKey = String(text[start..<end])
                parsedSteps.append(Step(key: stepKey, index: Int(stepKey)))
                guard let nextDot else { break }
                start = utf8.index(after: nextDot)
            }
            key = String(text[..<dot])
            steps = parsedSteps
        } else {
            guard Self.isValidKeyBytes(utf8) else { return nil }
            key = String(text)
            steps = []
        }
    }

    /// Nil when a step finds nothing: a missing key or index, or a value that is not a container.
    func value(in state: ModState) -> JSONValue? {
        var value = state[key]
        if steps.isEmpty { return value }
        for step in steps {
            switch value {
            case .object(let object)?:
                value = object[step.key]
            case .array(let array)?:
                guard let index = step.index, array.indices.contains(index) else { return nil }
                value = array[index]
            default:
                return nil
            }
        }
        return value
    }

    private static func isValidKeyBytes(_ bytes: Substring.UTF8View) -> Bool {
        var iterator = bytes.makeIterator()
        guard let first = iterator.next(), isKeyStart(first) else { return false }
        var count = 1
        while let byte = iterator.next() {
            count += 1
            guard count <= 64, isStepByte(byte) else { return false }
        }
        return true
    }

    private static func isValidStepBytes(_ bytes: Substring.UTF8View) -> Bool {
        var count = 0
        for byte in bytes {
            count += 1
            guard count <= 64, isStepByte(byte) else { return false }
        }
        return count >= 1
    }

    @inline(__always)
    private static func isKeyStart(_ byte: UInt8) -> Bool {
        (byte >= 0x41 && byte <= 0x5A) || (byte >= 0x61 && byte <= 0x7A) || byte == 0x5F
    }

    @inline(__always)
    private static func isStepByte(_ byte: UInt8) -> Bool {
        isKeyStart(byte) || (byte >= 0x30 && byte <= 0x39)
    }
}
