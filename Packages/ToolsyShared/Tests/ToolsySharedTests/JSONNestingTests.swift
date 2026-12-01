import Foundation
import Testing
@testable import ToolsyShared

@Suite struct JSONNestingTests {
    private func nested(_ depth: Int) -> Data {
        Data((String(repeating: "[", count: depth) + String(repeating: "]", count: depth)).utf8)
    }

    @Test func countsBracketsOutsideStringsOnly() {
        #expect(JSONValue.nesting(of: Data(#"{"a": [1, {"b": "]]]}{{"}]}"#.utf8)) == 3)
        #expect(JSONValue.nesting(of: Data(#"["\"[[[", "\\", "{"]"#.utf8)) == 1)
        #expect(JSONValue.nesting(of: Data("42".utf8)) == 0)
        #expect(JSONValue.nesting(of: nested(1000)) == JSONValue.maxNesting + 1, "stops counting past the limit")
        // Unbalanced closing brackets must not drive depth negative to hide deep nesting afterwards.
        let disguised = Data((String(repeating: "]", count: 100) + String(repeating: "[", count: JSONValue.maxNesting + 1)).utf8)
        #expect(JSONValue.nesting(of: disguised) == JSONValue.maxNesting + 1)
    }

    @Test func decodesNativeJSONValuesAccurately() throws {
        let sample = #"""
        {
            "null": null,
            "bools": [true, false],
            "nums": [0, -0, 42, -1234567890123, 3.14159, -1e-5, 2.5E+10],
            "str": "hello \"world\" \\ \/ \b\f\n\r\t \u0041 \uD83D\uDE00",
            "empty": {"arr": [], "obj": {}, "s": ""}
        }
        """#
        let data = Data(sample.utf8)
        let native = try JSONValue.decode(JSONValue.self, from: data)
        let foundation = try JSONDecoder().decode(JSONValue.self, from: data)
        #expect(native == foundation)
        #expect(native.objectValue?["str"] == .string("hello \"world\" \\ / \u{08}\u{0C}\n\r\t A 😀"))
        let dup = try JSONValue.decode(JSONValue.self, from: Data(#"{"dup": 1, "dup": 2}"#.utf8))
        #expect(dup == ["dup": 2])

        for invalid in [
            "", " ", "tru", "fals", "nul", "01", "-01", "+1", "1.", ".5", "1e", "1e+",
            "[1,]", #"{"a": 1,}"#, #"{"a" 1}"#, #""unterminated"#, "\"bad\nctrl\"",
            #""\x20""#, #""\uD800""#, #""\uDC00""#, #""\uD800\u0041""#, "1 2", "{]",
        ] {
            #expect(throws: (any Error).self, "\(invalid.debugDescription)") {
                _ = try JSONParser.parse(Data(invalid.utf8), maxNesting: JSONValue.maxNesting)
            }
        }
        // Invalid UTF-8 inside a string is rejected.
        #expect(throws: (any Error).self) {
            _ = try JSONParser.parse(Data([0x22, 0xFF, 0xFE, 0x22]), maxNesting: JSONValue.maxNesting)
        }
    }

    /// Command output Toolsy 1.1 applied keeps being applied: what the strict parser refuses goes to `JSONDecoder`.
    @Test func takesWhatTheFoundationDecoderTook() throws {
        for lenient in [#"{"level": "ok",}"#, "[1,]", "\u{FEFF}{\"level\": \"ok\"}"] {
            let data = Data(lenient.utf8)
            #expect(try JSONValue.decode(JSONValue.self, from: data) == JSONDecoder().decode(JSONValue.self, from: data))
        }
        #expect(throws: DecodingError.self) { _ = try JSONValue.decode(JSONValue.self, from: Data("Working...".utf8)) }
    }

    @Test func decodesUpToTheLimitAndRefusesDeeper() throws {
        _ = try JSONValue.decode(JSONValue.self, from: nested(JSONValue.maxNesting))
        #expect {
            try JSONValue.decode(JSONValue.self, from: nested(JSONValue.maxNesting + 1))
        } throws: { error in
            guard case DecodingError.dataCorrupted(let context) = error else { return false }
            return context.debugDescription == "the JSON is nested more than 64 levels deep"
        }
    }

    /// Five hundred levels, under the decoder's own limit, overflowed the 512 KB stack of a task that decoded them.
    @Test func aDeeplyNestedManifestIsAnError() {
        let data = Data((#"{"schema": 1, "id": "deep", "name": "Deep", "version": "1", "settings": {"x": "#
            + String(repeating: "[", count: 500) + String(repeating: "]", count: 500) + "}}").utf8)
        #expect(throws: ManifestError("the JSON is nested more than 64 levels deep")) {
            try ModManifest.load(from: data)
        }
    }
}
