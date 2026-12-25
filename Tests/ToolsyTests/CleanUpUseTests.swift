import Darwin
import Foundation
import Synchronization
import Testing
@testable import Toolsy

@MainActor
struct CleanUpUseTests {
    private let test: CleanUpTestHome

    init() throws {
        test = try CleanUpTestHome()
    }

    private func use(_ path: String, by executable: String) -> FileUse.Use {
        FileUse.Use(path: path, program: RunningProgram(executable: executable))
    }

    private func target(programs: Set<String> = [], locks: [CleanUpPath] = [], contents: CleanUpContents = .everything,
                        app: CleanUpApp? = nil) -> CleanUpTarget {
        CleanUpTarget(
            rule: CleanUpRule(id: "test", section: .packages, title: "Test", cost: "", preselection: .always,
                              programs: programs, locks: locks) { _ in [] },
            candidate: CleanUpCandidate(path: "cache", title: "Cache", contents: contents, app: app),
            identity: FileIdentity(device: 0, inode: 0)
        )
    }

    // MARK: Who is in the way

    @Test func itKnowsWhoWorksBelowAFolder() {
        let use = FileUse(programs: [RunningProgram(executable: "/bin/zsh")], uses: [
            use("/home/cache/a/b", by: "/usr/local/bin/node"),
            use("/home/cache", by: "/bin/bash"),
            use("/home/cache-of-others/a", by: "/usr/bin/tail"),
        ])
        #expect(Set(use.programs(below: "/home/cache").map(\.title)) == ["node", "bash"])
        #expect(use.programs(below: "/home/cache/a/b").map(\.title) == ["node"])
        #expect(use.programs(below: "/home/cache/a/b/c").isEmpty)
        // As seen from the folder.
        #expect(use.programs(below: "/home/cache") { $0 == "a/b" }.map(\.title) == ["node"])
        #expect(use.programs(below: "/home/cache") { $0.isEmpty }.map(\.title) == ["bash"])
    }

    @Test func aProgramGoesByTheNameOfItsApp() {
        #expect(RunningProgram(executable: "/Applications/Some Editor.app/Contents/MacOS/Electron").title == "Some Editor")
        let helper = "/Applications/Some Editor.app/Contents/Frameworks/Helper.app/Contents/MacOS/Helper"
        #expect(RunningProgram(executable: helper).title == "Some Editor")
        #expect(RunningProgram(executable: "/opt/homebrew/bin/node").title == "node")
    }

    @Test func onlyThePartThatWouldGoMatters() {
        let use = FileUse(programs: [], uses: [
            use(test.path("cache/keep/a"), by: "/bin/keeper"),
            use(test.path("cache"), by: "/bin/bystander"),
            use(test.path("cache/go/a"), by: "/bin/user"),
        ])
        func users(_ contents: CleanUpContents) -> [String] {
            target(contents: contents).users(in: test.path("cache"), among: use, runningApps: [:], home: test.home)
        }
        #expect(users(.only(["go"])) == ["user"])
        #expect(users(.all(except: ["keep"])) == ["user"])
        #expect(users(.only(["other"])) == [])
        #expect(users(.everything) == ["bystander", "keeper", "user"])
    }

    /// What is written to is open as well, but it is not old.
    @Test func aLogThatIsStillWrittenToIsInNobodysWay() throws {
        let limit = Date(timeIntervalSince1970: 1_700_000_000)
        try test.file("cache/new.log")
        try test.file("cache/old.log", changed: limit.addingTimeInterval(-1))
        let target = target(contents: .files(unchangedSince: limit))
        func users(_ path: String) -> [String] {
            let use = FileUse(of: test.path(path), by: "/bin/writer")
            return target.users(in: test.path("cache"), among: use, runningApps: [:], home: test.home)
        }
        #expect(users("cache/new.log") == [])
        #expect(users("cache") == [])
        #expect(users("cache/old.log") == ["writer"])
    }

    @Test func aProgramThatWorksInThePlaceIsInTheWayByItsNameOrItsLock() {
        let target = target(programs: ["cargo"], locks: [".cargo/.lock"])
        func users(_ use: FileUse) -> [String] {
            target.users(in: test.path("cache"), among: use, runningApps: [:], home: test.home)
        }
        #expect(users(FileUse(programs: [RunningProgram(executable: "/bin/zsh")], uses: [])) == [])
        #expect(users(FileUse(programs: [RunningProgram(executable: "/bin/cargo")], uses: [])) == ["cargo"])
        #expect(users(FileUse(of: test.path(".cargo/.lock"), by: "/bin/builder")) == ["builder"])
    }

    @Test func aRunningAppUsesItsCache() {
        let app = CleanUpApp(bundleID: "com.example.editor", path: "/Applications/Editor.app")
        func users(_ runningApps: [String: String], _ executables: [String] = []) -> [String] {
            let use = FileUse(programs: Set(executables.map(RunningProgram.init)), uses: [])
            return target(app: app).users(in: test.path("cache"), among: use, runningApps: runningApps, home: test.home)
        }
        #expect(users([:]) == [])
        #expect(users(["com.example.Editor": "Editor"]) == ["Editor"])
        #expect(users(["com.example.editor.helper": "Editor Helper"]) == ["Editor Helper"])
        #expect(users(["com.example.editorial": "Editorial"]) == [])
        // A helper that is no app of its own.
        #expect(users([:], ["/Applications/Editor.app/Contents/MacOS/agent"]) == ["Editor"])
        #expect(users([:], ["/Applications/Other.app/Contents/MacOS/agent"]) == [])
    }

    @Test func anAnswerIsKeptForAWhile() {
        let asked = Counter()
        let memory = FileUseMemory { root in
            asked.count()
            return FileUse(programs: [RunningProgram(executable: root + "/program")], uses: [])
        }
        _ = memory.use(below: "/a", notOlderThan: .seconds(60))
        _ = memory.use(below: "/a", notOlderThan: .seconds(60))
        #expect(asked.value == 1)
        _ = memory.use(below: "/a", notOlderThan: .zero)
        #expect(asked.value == 2)
        #expect(memory.use(below: "/b", notOlderThan: .seconds(60)).programs.map(\.name) == ["program"])
        #expect(asked.value == 3)
        memory.forget()
        _ = memory.use(below: "/b", notOlderThan: .seconds(60))
        #expect(asked.value == 4)
    }

    // MARK: What the kernel tells

    @Test func itFindsWhoHasAFileOpenOrStandsInAFolder() throws {
        let file = try test.file("cache/open/a")
        try test.folder("cache/standing/deeper")
        let watched = try test.file("cache/watched/a")
        let mine = try test.file("cache/mine/a")

        let reading = try CleanUpTestHome.program(reading: file)
        defer { reading.terminate() }
        let standing = try CleanUpTestHome.program(in: test.path("cache/standing/deeper"))
        defer { standing.terminate() }
        // Finder and editors watch folders like this, and need nothing in them.
        let watching = try CleanUpTestHome.program(reading: watched, O_EVTONLY)
        defer { watching.terminate() }
        // Toolsy's own process, which has open what it is looking through.
        let own = try #require(FileHandle(forReadingAtPath: mine))
        defer { try? own.close() }

        let use = FileUse.read(below: test.home.path)
        #expect(use.programs(below: test.path("cache/open")).map(\.name) == ["sleep"])
        #expect(use.programs(below: test.path("cache/standing")).map(\.name) == ["sleep"])
        #expect(use.programs(below: test.path("cache/watched")).isEmpty)
        #expect(use.programs(below: test.path("cache/mine")).isEmpty)
        #expect(!use.programs(named: ["sleep"]).isEmpty)

        // Under its new name after its folder was moved, or the second look of a removal would be blind.
        try FileManager.default.moveItem(atPath: test.path("cache/open"), toPath: test.path("aside"))
        let after = FileUse.read(below: test.home.path)
        #expect(after.programs(below: test.path("aside")).map(\.name) == ["sleep"])
        #expect(after.programs(below: test.path("cache/open")).isEmpty)
    }

    /// Without the file, nobody would find that program any more until it is started again.
    @Test func itFindsWhoListensAtASocket() async throws {
        // The path of a socket has at most 104 characters, and the temporary folder's alone has more than sixty.
        let test = try CleanUpTestHome(in: URL(filePath: "/private/tmp"), named: "ToolsyTests-\(UInt32.random(in: 0 ... .max))")
        try test.folder("cache")
        let daemon = Process()
        daemon.executableURL = URL(filePath: "/usr/bin/nc")
        daemon.arguments = ["-lU", test.path("cache/socket")]
        try daemon.run()
        defer { daemon.terminate() }
        try await test.waitUntil("the socket") { test.exists("cache/socket") }
        #expect(FileUse.read(below: test.home.path).programs(below: test.path("cache")).map(\.name) == ["nc"])
    }
}

/// Counts from any thread.
private nonisolated final class Counter: Sendable {
    private let number = Mutex(0)
    var value: Int { number.withLock { $0 } }
    func count() { number.withLock { $0 += 1 } }
}
