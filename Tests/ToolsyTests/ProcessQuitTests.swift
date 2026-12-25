import Darwin
import Foundation
import Testing
@testable import Toolsy

@MainActor
struct ProcessQuitTests {
    private let root = FileManager.default.temporaryDirectory.appending(path: "ToolsyQuit-\(UUID().uuidString)", directoryHint: .isDirectory)
    private let mac = MadeUpMac()
    private let app = MadeUpMac.App()
    private let id = "/Applications/Notes.app"
    private let control: ProcessControl

    init() {
        control = ProcessControl(dataRoot: root, calls: mac)
        mac.start(100, "Notes")
        mac.start(101, "Helper", from: 100)
        mac.applications[id] = app
    }

    private var notes: ProcessGroup { mac.group(id, 100, 101, role: .app, application: 100) }

    private func waitUntil(_ what: String, _ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        while !condition() {
            guard ContinuousClock.now < deadline else {
                Issue.record("timed out waiting for \(what)")
                throw CancellationError()
            }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    @Test func anAppIsAskedToQuitOrForced() {
        #expect(control.quit(notes) && control.forceQuit(notes))
        #expect(app.requests == [.quit, .forceQuit])
        for role in [ProcessRole.system, .otherUser, .toolsy] {
            let other = mac.group(id, 100, role: role, application: 100)
            #expect(!control.quit(other) && !control.forceQuit(other) && !control.reopen(other))
        }
        mac.applications = [:]
        #expect(!control.quit(notes) && !control.forceQuit(notes), "it has quit already")
        #expect(app.requests.count == 2)
    }

    @Test func aSlowedAppGetsItsSpeedBackToQuit() {
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(control.slowDown(notes, because: .user))
        app.onRequest = { [mac] _ in #expect(mac.slow.isEmpty) }
        #expect(control.quit(notes))
        #expect(control.slowed.isEmpty)
    }

    @Test func anAppIsOpenedAgainOnceItHasQuit() async throws {
        app.onRequest = { [mac] _ in mac.end(100) }
        #expect(control.reopen(notes))
        #expect(control.reopening == [id])
        #expect(!control.reopen(notes), "it is being done")
        try await waitUntil("the app to be opened") { control.reopening.isEmpty }
        #expect(mac.opened == [id] && app.requests == [.quit])
        #expect(mac.waits == [.seconds(120)])
    }

    @Test func anAppThatDoesNotQuitIsNotOpenedAgain() async throws {
        // It asks about a document, or declines: still there when the time is up.
        #expect(control.reopen(notes))
        try await waitUntil("the wait to end") { control.reopening.isEmpty }
        #expect(mac.opened.isEmpty)
        #expect(control.reopen(notes), "it can be tried again")
    }

    @Test func onlyAnAppIsReopened() {
        #expect(!control.reopen(mac.group("program:node/vite", 101)))
        #expect(!control.reopen(mac.group(id, 101, role: .app)), "its application does not run")
        #expect(control.reopening.isEmpty)
    }

    // MARK: Stopping

    @Test func aProgramIsStoppedAndWhatIsLeftIsReported() async {
        mac.start(200, "node")
        mac.start(201, "node")
        mac.stubborn = [201]
        let vite = mac.group("program:node/vite", 200, 201)
        let left = await control.stop(vite.members, of: vite)
        #expect(left.map(\.key.pid) == [201])
        #expect(mac.signals == [200: [SIGTERM], 201: [SIGTERM]])
        #expect(mac.waits.allSatisfy { $0 <= .seconds(4) } && mac.waits.count == 1, "only for the one that did not end at once")
        #expect(await control.stop(left, of: vite, force: true).isEmpty)
        #expect(mac.signals[201] == [SIGTERM, SIGKILL])
    }

    @Test func oneProcessCanBeStoppedAlone() async {
        mac.start(200, "node")
        mac.start(201, "node")
        let vite = mac.group("program:node/vite", 200, 201)
        #expect(await control.stop([vite.members[0]], of: vite).isEmpty)
        #expect(mac.signals == [200: [SIGTERM]] && mac.table[201] != nil)
    }

    @Test func nothingIsSignalledThatIsNotTheUsersOrNoLongerTheSame() async {
        mac.start(200, "node")
        mac.start(201, "node")
        mac.start(202, "node")
        let vite = mac.group("program:node/vite", 200, 201, 202)
        for role in [ProcessRole.system, .otherUser, .toolsy] {
            var group = vite
            group.role = role
            #expect(await control.stop(group.members, of: group, force: true).count == 3)
        }
        // The pid of the first is another process's by now, the second runs another program, the third is gone.
        mac.end(200)
        mac.start(200, "node")
        mac.table[201]?.process.facts.shortName = "ssh"
        mac.end(202)
        #expect(await control.stop(vite.members, of: vite).map(\.key.pid) == [201], "it runs, but it is not what the user saw")
        // A process of no group in hand, launchd, everything.
        for pid: pid_t in [300, 1, 0, -1] {
            mac.table[pid] = MadeUpMac.Entry(process: LiveProcess(key: ProcessKey(pid: pid, start: 5), facts: ProcessFacts(parent: 1, processGroup: 1, user: 501, shortName: "x")),
                                           isStartedByLaunchd: true)
        }
        let stray = mac.group("other", 300)
        _ = await control.stop(stray.members, of: vite, force: true)
        let forbidden = mac.group("other", 1, 0, -1)
        _ = await control.stop(forbidden.members, of: forbidden, force: true)
        #expect(mac.signals.isEmpty)
    }

    @Test func anAppAndItsServicesAreNotStoppedBySignal() async {
        mac.start(102, "WebContent")
        var group = mac.group(id, 100, 101, 102, role: .app, application: 100)
        for index in group.members.indices where group.members[index].key.pid == 102 {
            group.members[index].executable = "/System/Library/Frameworks/WebKit.framework/XPCServices/WebContent.xpc/Contents/MacOS/WebContent"
        }
        let left = await control.stop(group.members, of: group)
        #expect(left.map(\.key.pid) == [100, 102] && mac.signals == [101: [SIGTERM]], "quitting lets the app save, and macOS starts a service again")
    }

    @Test func aSlowedProgramIsStoppedAtFullSpeed() async {
        defer { try? FileManager.default.removeItem(at: root) }
        mac.start(200, "node", from: 100, job: 200)
        mac.start(201, "node", from: 100, job: 201)
        let vite = mac.group("program:node/vite", 200, 201)
        #expect(control.slowDown(vite, because: .user))
        mac.start(202, "esbuild", from: 200, job: 202)
        mac.stubborn = [200]
        #expect(await control.stop([vite.members[0]], of: vite).count == 1)
        #expect(mac.slow == [201, 202], "it needs its speed to end; the rest of the program stays as it was")
        #expect(control.slowed.count == 1)
        #expect(await control.stop(vite.members, of: vite, force: true).isEmpty)
        #expect(control.slowed.isEmpty && mac.slow.isEmpty, "what they left behind is not slow for good")
    }
}
