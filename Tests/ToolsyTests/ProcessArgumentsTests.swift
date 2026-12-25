import Darwin
import Foundation
import Testing
@testable import Toolsy

/// What the kernel returns for `KERN_PROCARGS2`.
private func area(count: Int32, path: String, padding: Int? = nil, _ rest: [UInt8]) -> [UInt8] {
    var bytes = withUnsafeBytes(of: count) { Array($0) } + Array(path.utf8)
    // At least one zero, then up to a multiple of 8 counted from the path.
    bytes += Array(repeating: 0, count: padding ?? (path.utf8.count + 8) / 8 * 8 - path.utf8.count)
    return bytes + rest
}

private func strings(_ values: String...) -> [UInt8] {
    values.flatMap { Array($0.utf8) + [0] }
}

private func parse(_ bytes: [UInt8]) -> [String] {
    bytes.withUnsafeBytes { ProcessArguments.parse($0) }
}

struct ProcessArgumentsTests {
    @Test func exactlyTheArgumentsAreRead() {
        for path in ["/bin/a", "/bin/ab", "/bin/abc", "/bin/abcd", "/usr/bin/thing", ""] {
            #expect(parse(area(count: 3, path: path, strings("node", "a b", "x.js", "TOKEN=hunter2"))) == ["node", "a b", "x.js"], "\(path)")
        }
    }

    @Test func emptyArgumentsDoNotLeadIntoTheEnvironment() {
        // A program that wiped its arguments leaves zeros; whoever skips them all lands in the environment.
        #expect(parse(area(count: 3, path: "/bin/node", [0, 0, 0] + strings("TOKEN=hunter2"))) == ["", "", ""])
        #expect(parse(area(count: 3, path: "/bin/node", strings("title", "", "", "TOKEN=hunter2"))) == ["title", "", ""])
    }

    @Test func aDamagedOrHostileAreaHasNoArguments() {
        #expect(parse([]) == [])
        #expect(parse([1, 0, 0]) == [])
        #expect(parse([1, 0, 0, 0]) == [])
        #expect(parse(area(count: 0, path: "/bin/node", strings("TOKEN=hunter2"))) == [])
        #expect(parse(area(count: -1, path: "/bin/node", strings("TOKEN=hunter2"))) == [])
        // No zero anywhere, and a path that ends with the buffer.
        #expect(parse(withUnsafeBytes(of: Int32(2)) { Array($0) } + Array("/bin/node".utf8)) == [])
        #expect(parse(area(count: 1, path: "/bin/node", padding: 1, [])) == [])
        // Not laid out as the kernel does it: something else may stand there.
        #expect(parse(area(count: 1, path: "/bin/node", padding: 2, strings("TOKEN=hunter2"))) == [])
    }

    @Test func moreArgumentsThanThereAreEndWithTheArea() {
        #expect(parse(area(count: .max, path: "/bin/node", strings("node", "x.js"))) == ["node", "x.js"])
        // The last one is cut off: half a name is worse than none.
        #expect(parse(area(count: 3, path: "/bin/node", strings("node") + Array("x.j".utf8))) == ["node"])
    }

    @Test func aHugeAreaIsReadOnlyAsFarAsAScriptCanBe() {
        let many = parse(area(count: 100_000, path: "/bin/node", Array(repeating: [UInt8(ascii: "x"), 0], count: 100_000).flatMap(\.self)))
        #expect(many.count == 256 && many.allSatisfy { $0 == "x" })
    }

    @Test func bytesThatAreNoTextAreReplaced() {
        #expect(parse(area(count: 2, path: "/bin/node", [0xFF, 0xFE, 0] + strings("x.js"))) == ["\u{FFFD}\u{FFFD}", "x.js"])
    }

    @Test func theArgumentsOfARunningProcessAreReadWithoutItsEnvironment() async throws {
        let child = Process()
        child.executableURL = URL(filePath: "/bin/sleep")
        child.arguments = ["30"]
        child.environment = ["TOOLSY_TEST": "in the environment"]
        try child.run()
        defer { child.terminate() }
        #expect(ProcessArguments.read(of: child.processIdentifier) == ["/bin/sleep", "30"])
        #expect(ProcessArguments.read(of: 1) == [], "launchd's are root's alone")
        #expect(ProcessArguments.read(of: -1) == [])
    }
}
