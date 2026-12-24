import Foundation
import Testing

/// Verifies 100% parity between localized strings in `Sources/Toolsy/**` and `Resources/ru.lproj/Localizable.strings`:
/// zero missing keys, zero unused keys, zero duplicates, and zero format-specifier mismatches.
struct LocalizationTests {
    private static let repositoryRoot = URL(filePath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()

    private static var sourcesDirectory: URL {
        repositoryRoot.appending(path: "Sources/Toolsy", directoryHint: .isDirectory)
    }

    private static var russianStringsFile: URL {
        repositoryRoot.appending(path: "Resources/ru.lproj/Localizable.strings")
    }

    @Test func russianLocalizationMatchesAllSourceKeys() throws {
        let fm = FileManager.default
        guard fm.fileExists(atPath: Self.sourcesDirectory.path(percentEncoded: false)),
              fm.fileExists(atPath: Self.russianStringsFile.path(percentEncoded: false)) else {
            return
        }

        let stringsContent = try String(contentsOf: Self.russianStringsFile, encoding: .utf8)
        let parsed = parseStringsFile(stringsContent)
        #expect(parsed.duplicates.isEmpty, "Duplicate keys in Localizable.strings: \(parsed.duplicates.joined(separator: ", "))")

        let sourceKeys = try collectLocalizedKeys(in: Self.sourcesDirectory)
        let ruKeys = Set(parsed.entries.map(\.key))

        let missing = sourceKeys.subtracting(ruKeys).sorted()
        let unused = ruKeys.subtracting(sourceKeys).sorted()
        #expect(missing.isEmpty, "Missing Russian translations for: \(missing.joined(separator: ", "))")
        #expect(unused.isEmpty, "Unused keys in Localizable.strings: \(unused.joined(separator: ", "))")

        var mismatches: [String] = []
        for entry in parsed.entries {
            if !formatSpecifiersMatch(key: entry.key, value: entry.value) {
                mismatches.append("\(entry.key) => \(entry.value)")
            }
        }
        #expect(mismatches.isEmpty, "Format-specifier mismatches in Localizable.strings: \(mismatches.joined(separator: "; "))")
    }

    // MARK: - .strings parsing

    private struct ParsedStrings {
        var entries: [(key: String, value: String)]
        var duplicates: [String]
    }

    private func parseStringsFile(_ content: String) -> ParsedStrings {
        let scalars = Array(content.unicodeScalars)
        var i = 0
        var entries: [(String, String)] = []
        var seen: Set<String> = []
        var duplicates: [String] = []

        func skipTrivia() {
            while i < scalars.count {
                let c = scalars[i]
                if c == " " || c == "\t" || c == "\n" || c == "\r" {
                    i += 1
                } else if c == "/", i + 1 < scalars.count, scalars[i + 1] == "*" {
                    i += 2
                    while i + 1 < scalars.count, !(scalars[i] == "*" && scalars[i + 1] == "/") {
                        i += 1
                    }
                    i = min(i + 2, scalars.count)
                } else if c == "/", i + 1 < scalars.count, scalars[i + 1] == "/" {
                    i += 2
                    while i < scalars.count, scalars[i] != "\n" { i += 1 }
                } else {
                    break
                }
            }
        }

        func readQuotedString() -> String? {
            guard i < scalars.count, scalars[i] == "\"" else { return nil }
            i += 1
            var result = ""
            while i < scalars.count {
                let c = scalars[i]
                if c == "\\" {
                    i += 1
                    guard i < scalars.count else { break }
                    let esc = scalars[i]
                    switch esc {
                    case "n": result.append("\n")
                    case "r": result.append("\r")
                    case "t": result.append("\t")
                    case "\"": result.append("\"")
                    case "\\": result.append("\\")
                    default: result.append(Character(esc))
                    }
                    i += 1
                } else if c == "\"" {
                    i += 1
                    return result
                } else {
                    result.append(Character(c))
                    i += 1
                }
            }
            return nil
        }

        while true {
            skipTrivia()
            guard i < scalars.count else { break }
            guard let key = readQuotedString() else {
                i += 1
                continue
            }
            skipTrivia()
            guard i < scalars.count, scalars[i] == "=" else { continue }
            i += 1
            skipTrivia()
            guard let value = readQuotedString() else { continue }
            skipTrivia()
            if i < scalars.count, scalars[i] == ";" { i += 1 }
            if !seen.insert(key).inserted {
                duplicates.append(key)
            }
            entries.append((key, value))
        }
        return ParsedStrings(entries: entries, duplicates: duplicates)
    }

    // MARK: - Swift source key extraction

    private func collectLocalizedKeys(in directory: URL) throws -> Set<String> {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(at: directory, includingPropertiesForKeys: nil) else { return [] }
        var keys: Set<String> = []
        for case let fileURL as URL in enumerator where fileURL.pathExtension == "swift" {
            let source = try String(contentsOf: fileURL, encoding: .utf8)
            keys.formUnion(extractLocalizedKeys(from: source))
        }
        return keys
    }

    private func extractLocalizedKeys(from source: String) -> [String] {
        let stripped = stripSwiftComments(source)
        let pattern = #"(?:String\(\s*localized:\s*|(?<![A-Za-z0-9_])Text\(\s*)""#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let nsRange = NSRange(stripped.startIndex..., in: stripped)
        var results: [String] = []
        for match in regex.matches(in: stripped, range: nsRange) {
            guard let range = Range(match.range, in: stripped) else { continue }
            let quoteIndex = stripped.index(before: range.upperBound)
            if let key = parseSwiftStringLiteralAsLocalizationKey(in: stripped, startingAt: quoteIndex) {
                results.append(key)
            }
        }
        return results
    }

    private func stripSwiftComments(_ source: String) -> String {
        let chars = Array(source)
        var out = ""
        out.reserveCapacity(chars.count)
        var i = 0
        var inString = false
        while i < chars.count {
            let c = chars[i]
            if inString {
                out.append(c)
                if c == "\\", i + 1 < chars.count {
                    i += 1
                    out.append(chars[i])
                } else if c == "\"" {
                    inString = false
                }
                i += 1
                continue
            }
            if c == "\"" {
                inString = true
                out.append(c)
                i += 1
            } else if c == "/", i + 1 < chars.count, chars[i + 1] == "/" {
                while i < chars.count, chars[i] != "\n" { i += 1 }
            } else if c == "/", i + 1 < chars.count, chars[i + 1] == "*" {
                i += 2
                var depth = 1
                while i + 1 < chars.count, depth > 0 {
                    if chars[i] == "/", chars[i + 1] == "*" {
                        depth += 1
                        i += 2
                    } else if chars[i] == "*", chars[i + 1] == "/" {
                        depth -= 1
                        i += 2
                    } else {
                        i += 1
                    }
                }
            } else {
                out.append(c)
                i += 1
            }
        }
        return out
    }

    private func parseSwiftStringLiteralAsLocalizationKey(in source: String, startingAt quoteIndex: String.Index) -> String? {
        var i = source.index(after: quoteIndex)
        var key = ""
        while i < source.endIndex {
            let c = source[i]
            if c == "\\" {
                let next = source.index(after: i)
                guard next < source.endIndex else { return nil }
                let esc = source[next]
                if esc == "(" {
                    var j = source.index(after: next)
                    var depth = 1
                    var inNestedString = false
                    let exprStart = j
                    while j < source.endIndex, depth > 0 {
                        let ch = source[j]
                        if inNestedString {
                            if ch == "\\" {
                                j = source.index(after: j)
                            } else if ch == "\"" {
                                inNestedString = false
                            }
                        } else {
                            if ch == "\"" {
                                inNestedString = true
                            } else if ch == "(" {
                                depth += 1
                            } else if ch == ")" {
                                depth -= 1
                            }
                        }
                        if j < source.endIndex {
                            j = source.index(after: j)
                        }
                    }
                    let exprEnd = source.index(before: j)
                    let expr = String(source[exprStart..<exprEnd])
                    key.append(placeholder(forInterpolation: expr))
                    i = j
                    continue
                }
                switch esc {
                case "n": key.append("\n")
                case "r": key.append("\r")
                case "t": key.append("\t")
                case "\"": key.append("\"")
                case "\\": key.append("\\")
                default: key.append(esc)
                }
                i = source.index(after: next)
            } else if c == "\"" {
                return key
            } else {
                key.append(c)
                i = source.index(after: i)
            }
        }
        return nil
    }

    private func placeholder(forInterpolation expr: String) -> String {
        let trimmed = expr.trimmingCharacters(in: .whitespacesAndNewlines)
        let integerPrefixes = ["Int(", "Int64(", "Int32("]
        let integerNames = ["code", "status", "processCount", "exitCode", "count"]
        let isInteger = integerPrefixes.contains { trimmed.hasPrefix($0) }
            || integerNames.contains { name in
                trimmed == name || trimmed.hasSuffix(".\(name)")
            }
        return isInteger ? "%lld" : "%@"
    }

    // MARK: - Format specifier parity

    private func formatSpecifiersMatch(key: String, value: String) -> Bool {
        let pattern = #"%(?:(\d+)\$)?(lld|llu|ld|lu|[@dDuUxXoOfeEgGcCsSpaAF])"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return true }

        func extract(_ text: String) -> [(position: Int?, spec: String)] {
            let range = NSRange(text.startIndex..., in: text)
            return regex.matches(in: text, range: range).compactMap { match in
                guard let specRange = Range(match.range(at: 2), in: text) else { return nil }
                let pos: Int? = Range(match.range(at: 1), in: text).flatMap { Int(text[$0]) }
                return (pos, String(text[specRange]))
            }
        }

        let keySpecs = extract(key).map(\.spec)
        let valSpecs = extract(value)
        if keySpecs.isEmpty && valSpecs.isEmpty { return true }
        guard keySpecs.count == valSpecs.count else { return false }

        if valSpecs.contains(where: { $0.position != nil }) {
            var mapped: [Int: String] = [:]
            for item in valSpecs {
                guard let pos = item.position else { return false }
                let idx = pos - 1
                guard keySpecs.indices.contains(idx), keySpecs[idx] == item.spec else { return false }
                mapped[idx] = item.spec
            }
            return mapped.count == keySpecs.count
        }
        return keySpecs == valSpecs.map(\.spec)
    }
}
