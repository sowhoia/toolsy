import Darwin
import Foundation
import Testing
@testable import Toolsy

/// A `ProcessControl` on a made-up Mac, with a data folder of its own that the tests remove. A terminal (10) runs a shell (11),
/// from which programs are started, and one process (90) is in the background state already, put there by the user.
@MainActor
private final class Bench {
    let root = FileManager.default.temporaryDirectory.appending(path: "ToolsyControl-\(UUID().uuidString)", directoryHint: .isDirectory)
    let mac = MadeUpMac()
    let control: ProcessControl
    var record: URL { root.appending(path: "Slowed.json") }
    var hasRecord: Bool { FileManager.default.fileExists(atPath: record.path(percentEncoded: false)) }

    init() {
        control = ProcessControl(dataRoot: root, calls: mac)
        mac.start(10, "Terminal")
        mac.start(11, "zsh", from: 10, job: 11, responsible: 10)
        mac.start(90, "rsync", from: 11, job: 90, responsible: 10)
        mac.set(90, inBackground: true)
    }

    /// Some seconds later, when Toolsy, this one or the next, has looked again at what it restored.
    func later(_ next: ProcessControl? = nil) async {
        mac.timePasses = true
        await (next ?? control).looks?.value
    }

    /// `npm run dev` (100), the shell it runs that in (101) and vite (102): one job of the terminal's shell.
    func startVite() {
        mac.start(100, "npm", from: 11, job: 100, responsible: 10)
        mac.start(101, "sh", from: 100, responsible: 10)
        mac.start(102, "node", from: 101, responsible: 10)
    }
}

@MainActor
final class SlowingTests {
    private let bench = Bench()

    deinit { try? FileManager.default.removeItem(at: bench.root) }

    @Test func aProgramIsSlowedDownAndRestored() async throws {
        let mac = bench.mac, control = bench.control
        bench.startVite()
        mac.onChange = { [bench] _, isSlowing in
            // Were Toolsy to die right here, the next one could still undo it.
            if isSlowing { #expect(bench.hasRecord) }
        }
        #expect(control.slowDown(mac.group("vite", 100, 102), because: .user))
        #expect(mac.slow == [90, 100, 102])
        let slowed = try #require(control.slowed.first)
        #expect(control.slowed.count == 1 && slowed.id == "vite" && slowed.reason == .user && abs(slowed.since.timeIntervalSinceNow) < 5)
        let record = try JSONDecoder().decode(SlowRecord.self, from: Data(contentsOf: bench.record))
        #expect(record.bootSession == "today" && record.programs.map { $0.processes.map(\.pid) } == [[100, 102]])

        control.restore("vite")
        #expect(mac.slow == [90] && control.slowed.isEmpty)
        control.restore("vite")
        control.restore("never heard of")
        await bench.later()
        #expect(mac.changes == 4 && !bench.hasRecord)
    }

    @Test func theLongestSlowedComesFirst() {
        let mac = bench.mac, control = bench.control
        for pid: pid_t in [100, 200, 300] {
            mac.start(pid, "p\(pid)", from: 11)
            #expect(control.slowDown(mac.group("p\(pid)", pid), because: .overload))
        }
        #expect(control.slowed.map(\.id) == ["p100", "p200", "p300"])
        control.restore("p100")
        #expect(control.slowed.map(\.id) == ["p200", "p300"])
    }

    @Test(arguments: [ProcessRole.system, .otherUser, .toolsy])
    func whatIsNotTheUsersIsLeftAlone(role: ProcessRole) {
        let mac = bench.mac
        bench.startVite()
        #expect(!bench.control.slowDown(mac.group("vite", 100, role: role), because: .user))
        #expect(mac.changes == 0 && bench.control.slowed.isEmpty && !bench.hasRecord)
    }

    @Test func theAppInFrontIsLeftAlone() {
        let mac = bench.mac, app = "/Applications/Xcode.app"
        mac.start(100, "Xcode")
        mac.start(101, "Simulator")
        let xcode = mac.group(app, 100, 101, role: .app)
        for front: (pid_t, String?) in [(100, app), (101, app + "/Contents/Developer/Applications/Simulator.app"), (555, app)] {
            mac.front = front
            #expect(bench.control.isInFront(xcode))
            #expect(!bench.control.slowDown(xcode, because: .user))
        }
        #expect(mac.changes == 0)
        mac.front = (10, "/Applications/Terminal.app")
        #expect(bench.control.slowDown(xcode, because: .user))
    }

    @Test func aProcessThatIsNoLongerTheOneOfTheSampleIsLeftAlone() {
        let mac = bench.mac
        bench.startVite()
        let sampled = mac.group("vite", 100, 101, 102)
        // Its pid belongs to another process, it runs another program, it is gone.
        mac.end(100)
        mac.start(100, "npm", from: 11)
        mac.table[101]?.process.facts.shortName = "ssh"
        mac.end(102)
        #expect(!bench.control.slowDown(sampled, because: .user))
        #expect(mac.changes == 0 && bench.control.slowed.isEmpty && !bench.hasRecord)
    }

    @Test func aProcessThatEndsBetweenTheRecordAndTheActIsNotKept() throws {
        let mac = bench.mac
        bench.startVite()
        mac.onChange = { pid, _ in if pid == 100 { mac.end(102) } }
        #expect(bench.control.slowDown(mac.group("vite", 100, 102), because: .user))
        #expect(mac.slow == [90, 100])
        #expect(try JSONDecoder().decode(SlowRecord.self, from: Data(contentsOf: bench.record)).programs[0].processes.map(\.pid) == [100])
    }

    @Test func whatIsInTheBackgroundAlreadyIsNotToolsysToUndo() {
        let mac = bench.mac, control = bench.control
        #expect(!control.slowDown(mac.group("rsync", 90), because: .user), "there is nothing left to do")
        mac.start(100, "rsync", from: 11)
        #expect(control.slowDown(mac.group("rsync", 90, 100), because: .user))
        // An extension macOS starts in that state by itself, while something is slowed down.
        mac.start(300, "Widget", responsible: 100)
        mac.set(300, inBackground: true)
        control.restore("rsync")
        #expect(mac.slow == [90, 300])
    }

    @Test func withoutARecordNothingIsSlowedDown() throws {
        let mac = bench.mac
        bench.startVite()
        mac.session = nil
        #expect(!bench.control.slowDown(mac.group("vite", 100), because: .user))
        mac.session = "today"
        // A file stands where the data folder should be.
        try Data().write(to: bench.root)
        #expect(!bench.control.slowDown(mac.group("vite", 100), because: .user))
        #expect(mac.changes == 0 && bench.control.slowed.isEmpty)
    }

    @Test func aProcessMacOSRefusesToSlowDownIsNotKept() throws {
        let mac = bench.mac
        bench.startVite()
        mac.refusing = [100]
        #expect(!bench.control.slowDown(mac.group("vite", 100), because: .user))
        #expect(bench.control.slowed.isEmpty && !bench.hasRecord)
        #expect(bench.control.slowDown(mac.group("vite", 100, 102), because: .user))
        #expect(try JSONDecoder().decode(SlowRecord.self, from: Data(contentsOf: bench.record)).programs[0].processes.map(\.pid) == [102])
    }

    @Test func theUsersWordOutlastsTheOverload() {
        let mac = bench.mac, control = bench.control
        bench.startVite()
        mac.start(200, "make", from: 11)
        #expect(control.slowDown(mac.group("vite", 100), because: .overload) && control.slowDown(mac.group("make", 200), because: .overload))
        #expect(control.slowDown(mac.group("vite", 100), because: .user), "slowed already, but now the user wants it")
        #expect(control.slowDown(mac.group("vite", 100), because: .overload))
        #expect(control.slowed.map(\.reason) == [.user, .overload])
        control.restoreAll(because: .overload)
        #expect(control.slowed.map(\.id) == ["vite"] && mac.slow == [90, 100])
        control.restoreAll()
        #expect(control.slowed.isEmpty && mac.slow == [90])
    }

    @Test func aProgramThatSomebodyElseRestoredCanBeSlowedDownAgain() {
        let mac = bench.mac
        bench.startVite()
        #expect(bench.control.slowDown(mac.group("vite", 100), because: .user))
        mac.set(100, inBackground: false)
        #expect(bench.control.slowDown(mac.group("vite", 100), because: .user))
        #expect(mac.slow == [90, 100])
    }

    @Test func aProgramUnderAnotherNameIsStillTheSameProcesses() {
        let mac = bench.mac, control = bench.control
        bench.startVite()
        #expect(control.slowDown(mac.group("npm-cli", 100), because: .overload))
        mac.start(103, "node", from: 100)
        control.follow([])
        // It has given itself a title meanwhile.
        #expect(control.slowDown(mac.group("npm", 100), because: .user))
        #expect(control.slowed.map(\.id) == ["npm"])
        control.restore("npm")
        #expect(mac.slow == [90])
    }
}

@MainActor
final class InheritedSlownessTests {
    private let bench = Bench()

    deinit { try? FileManager.default.removeItem(at: bench.root) }

    @Test func whatASlowedProgramStartsIsRestoredWithIt() {
        let mac = bench.mac
        mac.start(100, "npm", from: 11, job: 100)
        #expect(bench.control.slowDown(mac.group("npm", 100), because: .user))
        mac.start(101, "sh", from: 100)
        mac.start(102, "node", from: 101)
        mac.start(103, "esbuild", from: 102, job: 103)
        #expect(mac.slow == [90, 100, 101, 102, 103])
        bench.control.restore("npm")
        #expect(mac.slow == [90])
    }

    @Test func evenWhenTheOnesBetweenAreGone() {
        let mac = bench.mac, control = bench.control
        mac.start(200, "make", from: 11, job: 200)
        #expect(control.slowDown(mac.group("make", 200), because: .user))
        mac.start(100, "npm", from: 11, job: 100)
        #expect(control.slowDown(mac.group("npm", 100), because: .user))
        // By its job, by the process responsible for it, and by an ancestor that is known only from an earlier sample.
        mac.start(101, "sh", from: 100)
        mac.start(102, "node", from: 101)
        mac.end(101)
        mac.start(103, "sh", from: 100, job: 103)
        mac.start(104, "helper", from: 103, job: 104, responsible: 100)
        mac.end(103)
        mac.start(105, "sh", from: 100, job: 105)
        control.follow([])
        mac.start(106, "worker", from: 105, job: 105)
        mac.end(105)
        control.follow([])
        control.restore("npm")
        #expect(mac.slow == [90, 200], "though another program is still slowed down")
    }

    @Test func anOrphanWithoutALinkIsRestoredThoughItMayBeSomebodyElses() {
        let mac = bench.mac, control = bench.control
        mac.start(100, "npm", from: 11, job: 100)
        #expect(control.slowDown(mac.group("npm", 100), because: .user))
        mac.start(101, "sh", from: 100, job: 101)
        mac.start(102, "early", from: 101, job: 102)
        mac.end(101)
        mac.start(200, "make", from: 11, job: 200)
        #expect(control.slowDown(mac.group("make", 200), because: .user))
        mac.start(103, "sh", from: 100, job: 103)
        mac.start(104, "late", from: 103, job: 104)
        mac.end(103)
        control.restore("npm")
        // 104 could just as well have been started by make. Nobody would bring it back while that is slowed down.
        #expect(mac.slow == [90, 200])
        control.restore("make")
        #expect(mac.slow == [90])
    }

    @Test func aChildThatWasSlowedDownItselfStaysWhenItsParentIsRestored() {
        let mac = bench.mac, control = bench.control
        bench.startVite()
        #expect(control.slowDown(mac.group("npm", 100), because: .overload))
        #expect(control.slowDown(mac.group("vite", 102), because: .user))
        mac.start(103, "esbuild", from: 102)
        mac.start(104, "node", from: 100)
        control.restore("npm")
        #expect(mac.slow == [90, 102, 103])
        #expect(control.slowed.map(\.id) == ["vite"])
    }

    @Test func aHeirCanBeSlowedDownAndRestoredInItsOwnRight() {
        let mac = bench.mac, control = bench.control
        mac.start(100, "claude", from: 11)
        #expect(control.slowDown(mac.group("claude", 100), because: .overload))
        mac.start(101, "node", from: 100)
        #expect(control.slowDown(mac.group("server", 101), because: .user), "it is slow already, but now on its own account")
        control.restore("claude")
        #expect(mac.slow == [90, 101])
        control.restore("server")
        #expect(mac.slow == [90])
    }

    @Test func aProcessStartedWhileItsParentIsRestoredIsFound() {
        let mac = bench.mac
        mac.start(100, "make", from: 11)
        #expect(bench.control.slowDown(mac.group("make", 100), because: .user))
        var next: pid_t = 101
        mac.onChange = { pid, _ in
            // Right before each of the first three is restored it starts another.
            if next < 104, mac.slow.contains(pid) {
                mac.start(next, "clang", from: pid)
                next += 1
            }
        }
        bench.control.restore("make")
        #expect(next == 104 && mac.slow == [90])
    }

    @Test func whatMacOSRefusesToRestoreIsStillListedAndTriedAgain() async {
        let mac = bench.mac, control = bench.control
        bench.startVite()
        mac.start(200, "make", from: 11)
        #expect(control.slowDown(mac.group("vite", 100, 102), because: .user) && control.slowDown(mac.group("make", 200), because: .user))
        mac.refusing = [100]
        control.restore("vite")
        #expect(mac.slow == [90, 100, 200] && control.slowed.map(\.id) == ["vite", "make"], "it is slow, so it is said to be")
        control.restoreAll()
        #expect(mac.slow == [90, 100] && control.slowed.map(\.id) == ["vite"] && bench.hasRecord)
        mac.refusing = []
        control.restoreAll()
        #expect(mac.slow == [90] && control.slowed.isEmpty)
        await bench.later()
        #expect(!bench.hasRecord)
    }

    @Test func aListOfProcessesThatCannotBeReadIsNoReasonToForgetAnything() async {
        let mac = bench.mac, control = bench.control
        bench.startVite()
        #expect(control.slowDown(mac.group("vite", 100, 102), because: .user))
        mac.start(103, "esbuild", from: 102)
        control.follow([])
        mac.start(104, "late", from: 102)
        mac.isSilent = true
        control.follow([])
        #expect(control.slowed.count == 1)
        control.restore("vite")
        #expect(mac.slow == [90, 104], "those that are known are looked up one by one")
        #expect(control.slowed.count == 1 && bench.hasRecord)
        mac.isSilent = false
        control.follow([])
        #expect(mac.slow == [90] && control.slowed.isEmpty)
        await bench.later()
        #expect(!bench.hasRecord)
    }
}

/// A process that is inside exec while it is restored comes out of it slowed down as before, and nothing tells.
@MainActor
final class SecondLookTests {
    private let bench = Bench()

    deinit { try? FileManager.default.removeItem(at: bench.root) }

    @Test func whatWasTurningIntoAnotherProgramIsRestoredAfterAll() async {
        let mac = bench.mac, control = bench.control
        mac.start(100, "sh", from: 11, job: 100)
        #expect(control.slowDown(mac.group("sh", 100), because: .user))
        mac.start(101, "sh", from: 100, job: 101)
        mac.start(102, "sh", from: 100, job: 102)
        control.restore("sh")
        #expect(mac.slow == [90] && control.slowed.isEmpty)
        #expect(bench.hasRecord, "were Toolsy to die now, the next one would look")
        // One soon, the other after a long wait for the disk.
        mac.onPause = { mac.finishExec(mac.pauses.count == 1 ? 101 : 102, "node") }
        await bench.later()
        #expect(mac.pauses == [.seconds(1), .seconds(9)])
        #expect(mac.slow == [90] && control.slowed.isEmpty && !bench.hasRecord)
    }

    @Test func itIsKnownEvenWhenNothingLeadsToItAnyMore() async {
        let mac = bench.mac, control = bench.control
        mac.start(200, "make", from: 11, job: 200)
        #expect(control.slowDown(mac.group("make", 200), because: .user))
        mac.start(100, "npm", from: 11, job: 100)
        #expect(control.slowDown(mac.group("npm", 100), because: .user))
        mac.start(101, "sh", from: 100, job: 101)
        control.restore("npm")
        mac.end(100)
        // It could just as well be the doing of make, which is still slowed down.
        mac.onPause = { mac.finishExec(101, "node") }
        control.follow([])
        await bench.later()
        #expect(mac.slow == [90, 200] && control.slowed.map(\.id) == ["make"])
        let record = try? JSONDecoder().decode(SlowRecord.self, from: Data(contentsOf: bench.record))
        #expect(record?.programs.map(\.id) == ["make"])
    }

    @Test func whatIsSlowedDownAgainMeanwhileStaysSlow() async {
        let mac = bench.mac, control = bench.control
        bench.startVite()
        mac.start(103, "esbuild", from: 102)
        let vite = mac.group("vite", 100, 102)
        #expect(control.slowDown(vite, because: .overload))
        control.restore("vite")
        mac.onPause = {
            mac.onPause = {}
            mac.finishExec(102, "node")
            #expect(control.slowDown(vite, because: .user))
        }
        await bench.later()
        #expect(mac.slow == [90, 100, 102])
        #expect(control.slowed.map(\.id) == ["vite"] && control.slowed.map(\.reason) == [.user] && bench.hasRecord)
        // In vain, as they have ended: then all is as before.
        control.restore("vite")
        mac.end(100)
        mac.end(102)
        #expect(!control.slowDown(vite, because: .user))
        #expect(control.slowed.isEmpty && bench.hasRecord)
        await bench.later()
        #expect(mac.slow == [90] && !bench.hasRecord)
    }

    @Test func whatMacOSRefusesOnlyThenIsListedAgain() async {
        let mac = bench.mac, control = bench.control
        bench.startVite()
        #expect(control.slowDown(mac.group("vite", 100, 102), because: .overload))
        control.restore("vite")
        #expect(control.slowed.isEmpty)
        mac.onPause = {
            mac.finishExec(100, "node")
            mac.refusing = [100]
        }
        await bench.later()
        #expect(mac.slow == [90, 100] && control.slowed.map(\.id) == ["vite"] && bench.hasRecord)
    }

    @Test(arguments: [false, true])
    func quittingWaitsForThatLook(isRestoredBefore: Bool) async {
        let mac = bench.mac, control = bench.control
        bench.startVite()
        let vite = mac.group("vite", 100, 102)
        #expect(control.slowDown(vite, because: .user))
        if isRestoredBefore { control.restore("vite") }
        mac.timePasses = true
        mac.onPause = {
            #expect(mac.slow == [90] && !control.slowDown(vite, because: .overload), "at once, and for good")
            mac.finishExec(102, "ruby")
        }
        await control.shutdown()
        #expect(mac.pauses == [.seconds(1)])
        #expect(mac.slow == [90] && control.slowed.isEmpty && !bench.hasRecord)
    }

    @Test func quittingTakesNoTimeWhenNothingWasSlowedDown() async {
        bench.mac.timePasses = true
        await bench.control.shutdown()
        #expect(bench.mac.pauses.isEmpty && bench.mac.changes == 0)
    }
}

@MainActor
final class FollowingTests {
    private let bench = Bench()
    private let app = "/Applications/Browser.app"

    deinit { try? FileManager.default.removeItem(at: bench.root) }

    @Test func aProgramThatIsGoneIsForgottenAndWhatItLeftIsRestored() async {
        let mac = bench.mac, control = bench.control
        mac.start(100, "npm", from: 11, job: 100)
        #expect(control.slowDown(mac.group("npm", 100), because: .overload))
        mac.start(101, "node", from: 100, job: 101)
        control.follow([mac.group("npm", 100)])
        #expect(control.slowed.count == 1)
        mac.end(100)
        control.follow([])
        #expect(control.slowed.isEmpty)
        #expect(mac.slow == [90], "nobody could bring 101 back to full speed any more")
        await bench.later()
        #expect(!bench.hasRecord)
    }

    @Test func theNewProcessesOfASlowedAppAreSlowedToo() {
        let mac = bench.mac, control = bench.control
        mac.start(100, "Browser")
        #expect(control.slowDown(mac.group(app, 100, role: .app), because: .user))
        mac.start(101, "Helper", from: 100)
        // launchd starts its XPC services, so they inherit nothing.
        mac.start(102, "WebContent", responsible: 100)
        control.follow([mac.group(app, 100, 101, 102, role: .app)])
        #expect(mac.slow == [90, 100, 101, 102])
        control.restore(app)
        #expect(mac.slow == [90])
    }

    @Test func aNewRunOfASlowedProgramIsAnotherMatter() {
        let mac = bench.mac, control = bench.control
        bench.startVite()
        #expect(control.slowDown(mac.group("vite", 102), because: .user))
        mac.start(200, "node", from: 11)
        control.follow([mac.group("vite", 102, 200)])
        #expect(mac.slow == [90, 102])
    }

    @Test func whatSomebodyTookOutOfTheStateIsNotPutBack() {
        let mac = bench.mac, control = bench.control
        mac.start(100, "Browser")
        mac.start(101, "Helper", from: 100)
        #expect(control.slowDown(mac.group(app, 100, 101, role: .app), because: .user))
        mac.set(101, inBackground: false)
        control.follow([mac.group(app, 100, 101, role: .app)])
        control.follow([mac.group(app, 100, 101, role: .app)])
        #expect(mac.slow == [90, 100])
        mac.set(100, inBackground: false)
        control.follow([mac.group(app, 100, 101, role: .app)])
        #expect(control.slowed.isEmpty, "it does not run slowly any more, so it is not said to")
    }

    @Test func anAppThatCameToTheFrontIsRestored() {
        let mac = bench.mac, control = bench.control
        mac.start(100, "Browser")
        #expect(control.slowDown(mac.group(app, 100, role: .app), because: .overload))
        mac.front = (100, app)
        control.follow([mac.group(app, 100, role: .app)])
        #expect(control.slowed.isEmpty && mac.slow == [90])
    }

    @Test func switchingToASlowedAppRestoresItAtOnce() {
        let mac = bench.mac, control = bench.control
        mac.start(100, "Browser")
        mac.start(101, "Simulator", from: 100)
        mac.start(200, "claude", from: 11)
        control.activated(pid: 100, bundle: app)
        func slowDownBoth() {
            #expect(control.slowDown(mac.group(app, 100, 101, role: .app), because: .user))
            #expect(control.slowDown(mac.group("claude", 200), because: .overload))
        }
        slowDownBoth()
        control.activated(pid: 10, bundle: "/Applications/Terminal.app")
        control.activated(pid: 90, bundle: nil)
        #expect(control.slowed.count == 2, "another app is no reason")
        control.activated(pid: 100, bundle: app)
        #expect(control.slowed.map(\.id) == ["claude"] && mac.slow == [90, 200])
        // An app inside the slowed one.
        slowDownBoth()
        control.activated(pid: 101, bundle: app + "/Contents/Applications/Simulator.app")
        #expect(control.slowed.map(\.id) == ["claude"])
        // An app that a slowed program started, seen in a sample since or not.
        mac.start(201, "Editor", from: 200)
        control.activated(pid: 201, bundle: "/Applications/Editor.app")
        #expect(control.slowed.isEmpty && mac.slow == [90])
    }
}

@MainActor
final class SlowRecoveryTests {
    private let bench = Bench()

    deinit { try? FileManager.default.removeItem(at: bench.root) }

    @Test func theNextToolsyRestoresWhatADeadOneLeft() async {
        let mac = bench.mac
        bench.startVite()
        #expect(bench.control.slowDown(mac.group("vite", 100, 102), because: .user))
        mac.start(103, "esbuild", from: 102)
        mac.start(104, "orphan", from: 103, job: 104)
        mac.end(103)
        let next = ProcessControl(dataRoot: bench.root, calls: mac)
        next.recover()
        #expect(mac.slow == [90] && next.slowed.isEmpty)
        await bench.later(next)
        #expect(mac.slow == [90] && !bench.hasRecord)
    }

    @Test func aReusedPidIsNotRestoredForAnother() {
        let mac = bench.mac
        bench.startVite()
        #expect(bench.control.slowDown(mac.group("vite", 102), because: .user))
        mac.end(102)
        // launchd gave the pid to an extension that macOS keeps in the background.
        mac.start(102, "Widget")
        mac.set(102, inBackground: true)
        ProcessControl(dataRoot: bench.root, calls: mac).recover()
        #expect(mac.slow == [90, 102])
    }

    @Test func afterARestartNothingIsTouched() {
        let mac = bench.mac
        bench.startVite()
        #expect(bench.control.slowDown(mac.group("vite", 100), because: .user))
        mac.session = "tomorrow"
        let changes = mac.changes
        ProcessControl(dataRoot: bench.root, calls: mac).recover()
        #expect(mac.changes == changes && !bench.hasRecord)
    }

    @Test func aRecordIsKeptWhileItCannotBeToldWhetherTheMacRestarted() async {
        let mac = bench.mac
        bench.startVite()
        #expect(bench.control.slowDown(mac.group("vite", 100), because: .user))
        let next = ProcessControl(dataRoot: bench.root, calls: mac)
        mac.session = nil
        next.recover()
        #expect(!next.slowDown(mac.group("vite", 102), because: .user))
        #expect(mac.slow == [90, 100] && bench.hasRecord)
        mac.session = "today"
        next.recover()
        await bench.later(next)
        #expect(mac.slow == [90] && !bench.hasRecord)
    }

    @Test func whatTheNextToolsyCannotRestoreItListsAsSlowedDown() async {
        let mac = bench.mac
        bench.startVite()
        #expect(bench.control.slowDown(mac.group("vite", 100, 102), because: .user))
        mac.refusing = [100]
        let next = ProcessControl(dataRoot: bench.root, calls: mac)
        next.recover()
        #expect(mac.slow == [90, 100] && next.slowed.map(\.id) == ["vite"] && bench.hasRecord)
        mac.refusing = []
        next.restore("vite")
        #expect(mac.slow == [90] && next.slowed.isEmpty)
        await bench.later(next)
        #expect(!bench.hasRecord)
    }

    @Test func anOldRecordIsPutToUseBeforeItIsOverwritten() {
        let mac = bench.mac
        bench.startVite()
        #expect(bench.control.slowDown(mac.group("vite", 100), because: .user))
        // A Toolsy that forgets to recover at launch.
        let next = ProcessControl(dataRoot: bench.root, calls: mac)
        mac.start(200, "make", from: 11)
        #expect(next.slowDown(mac.group("make", 200), because: .user))
        #expect(mac.slow == [90, 200])
        next.recover()
        #expect(mac.slow == [90, 200], "once is enough")
    }

    /// Slows down, follows and restores a few programs, and kills Toolsy before and after every single change of a process,
    /// and while it waits to look again.
    @Test func aToolsyKilledAtAnyMomentLeavesNothingSlow() async throws {
        let bench = bench, mac = bench.mac, control = bench.control, app = "/Applications/Browser.app"
        var moments: [(table: [pid_t: MadeUpMac.Entry], time: UInt64, record: Data?)] = []
        func remember() { moments.append((mac.table, mac.time, try? Data(contentsOf: bench.record))) }
        mac.onChange = { _, _ in remember() }
        mac.onPause = {
            remember()
            mac.finishExec(105, "node")
            remember()
        }

        bench.startVite()
        #expect(control.slowDown(mac.group("vite", 100, 102), because: .overload))
        mac.start(103, "esbuild", from: 102, job: 103)
        mac.start(104, "worker", from: 103, job: 104)
        mac.end(103)
        mac.start(200, "Browser")
        #expect(control.slowDown(mac.group(app, 200, role: .app), because: .user))
        mac.start(201, "WebContent", responsible: 200)
        control.follow([mac.group(app, 200, 201, role: .app)])
        mac.end(100)
        mac.start(105, "late", from: 102)
        control.restore("vite")
        mac.start(202, "Helper", from: 200)
        control.restoreAll()
        await bench.later()
        #expect(mac.slow == [90] && !bench.hasRecord)

        #expect(moments.count > 20 && moments.contains { $0.table[105]?.process.facts.shortName == "node" })
        for (index, moment) in moments.enumerated() {
            let next = Bench()
            defer { try? FileManager.default.removeItem(at: next.root) }
            next.mac.table = moment.table
            next.mac.time = moment.time
            if let record = moment.record {
                try FileManager.default.createDirectory(at: next.root, withIntermediateDirectories: true)
                try record.write(to: next.record)
            }
            next.control.recover()
            #expect(next.mac.slow == [90], "moment \(index)")
            await next.later()
            #expect(next.mac.slow == [90] && !next.hasRecord, "moment \(index)")
        }
    }
}

struct SlowedLineageTests {
    private func process(_ pid: pid_t, start: UInt64 = 10, parent: pid_t, job: pid_t = 0) -> LiveProcess {
        LiveProcess(key: ProcessKey(pid: pid, start: start), facts: ProcessFacts(parent: parent, processGroup: job, user: 501, shortName: "", isInBackground: true))
    }

    private func source(of process: LiveProcess, among others: [LiveProcess], since: UInt64 = 5, slowed: Set<ProcessKey>) -> Int? {
        let running = Dictionary(uniqueKeysWithValues: (others + [process]).map { ($0.key.pid, $0) })
        return SlowedLineage([.init(since: since, processes: slowed)], running: running).source(of: process) { _ in nil }
    }

    @Test func nothingInheritsFromWhatWasSlowedDownLater() {
        let parent = process(1_000, start: 1, parent: 1), child = process(1_001, start: 10, parent: 1_000)
        #expect(source(of: child, among: [parent], since: 5, slowed: [parent.key]) == 0)
        #expect(source(of: child, among: [parent], since: 11, slowed: [parent.key]) == nil)
        #expect(source(of: parent, among: [], since: 11, slowed: [parent.key]) == 0, "it did not have to inherit anything")
    }

    @Test func aJobLedByAReusedPidLeadsNowhere() {
        let gone = ProcessKey(pid: 1_000, start: 1)
        let child = process(1_001, parent: 1, job: 1_000)
        #expect(source(of: child, among: [], slowed: [gone]) == 0)
        #expect(source(of: child, among: [process(1_000, start: 8, parent: 1, job: 1_000)], slowed: [gone]) == nil)
    }

    @Test func aRingOfParentsEnds() {
        // Pids that were reused while they were read.
        let one = process(1_001, parent: 1_002), two = process(1_002, parent: 1_001)
        #expect(source(of: one, among: [two], slowed: [ProcessKey(pid: 5_000, start: 1)]) == nil)
    }
}
