import Darwin
import Foundation
import Testing
@testable import Toolsy

/// Says nothing about the Mac: the protection is only asked for its settings here.
private final class SilentSensor: LoadSensing {
    func vitals(startingOver: Bool) -> OverloadPolicy.Vitals? { nil }
    func sample(startingOver: Bool) async -> LoadSample? { nil }
}

/// The actions on a made-up Mac, in a panel that is open. Its data folder is removed by the tests.
@MainActor
private final class Bench {
    let root = FileManager.default.temporaryDirectory.appending(path: "ToolsyActions-\(UUID().uuidString)", directoryHint: .isDirectory)
    let mac = MadeUpMac()
    let panel = PanelState(announce: { _ in })
    let control: ProcessControl
    let overload: OverloadGuard
    var folders: [pid_t: String] = [:]
    var dockApplications: Set<pid_t> = []
    private(set) var announced: [String] = []
    /// What the button heard about the wait for processes to end.
    var waits: [Bool] = []
    private(set) var actions: ProgramActions!

    init(hasEfficiencyCores: Bool = true) {
        control = ProcessControl(dataRoot: root, calls: mac)
        let activity = AppActivity(center: NotificationCenter(), frontmost: { nil }, isDisplayAwake: { true }, isSessionInFront: { true })
        overload = OverloadGuard(settings: AppSettings(file: root.appending(path: "Settings.json")), slowing: control,
                                 sensor: SilentSensor(), activity: activity, askToNotify: {}, notify: { _, _ in })
        panel.isPresented = true
        actions = ProgramActions(monitor: ProcessMonitor(panel: PanelState()), control: control, overload: overload, panel: panel,
                                 hasEfficiencyCores: hasEfficiencyCores, readFolder: { [weak self] in self?.folders[$0] },
                                 dockApplications: { [weak self] in self?.dockApplications ?? [] },
                                 announce: { [weak self] in self?.announced.append($0) })
    }

    /// `count` processes of node, each in a folder of its own, except that the first two share one.
    func startNode(_ count: Int = 1) -> ProcessGroup {
        for pid in 1...pid_t(count) {
            mac.start(100 + pid, "node")
            folders[100 + pid] = "/work/\(max(pid, 2))"
        }
        let members = (1...pid_t(count)).compactMap { mac.group("program:node", 100 + $0).members.first }
        return ProcessGroup(id: "program:node", name: "node", icon: nil, memory: 0, cpu: 0, processCount: count, canQuit: false,
                            applicationPID: nil, role: .program, members: members)
    }

    func startEditor() -> (group: ProcessGroup, app: MadeUpMac.App) {
        let bundle = "/Applications/Editor.app", app = MadeUpMac.App()
        mac.start(50, "Editor")
        mac.applications[bundle] = app
        var group = mac.group(bundle, 50, role: .app, application: 50)
        group.name = "Editor"
        group.canQuit = true
        return (group, app)
    }

    /// The question or notice that comes up next.
    func dialog() async throws -> ConfirmationRequest {
        for _ in 0..<400 {
            if let dialog = panel.dialog { return dialog }
            try await Task.sleep(for: .milliseconds(5))
        }
        throw CancellationError()
    }

    func answer(_ isConfirmed: Bool) {
        panel.dismissDialog(confirmed: isConfirmed)
    }

    func isRunning(_ pids: pid_t...) -> Bool {
        pids.allSatisfy { mac.table[$0] != nil }
    }
}

@MainActor
struct ProgramEndingTests {
    private func group(role: ProcessRole, application: pid_t? = nil, inDock: Bool = false, _ executables: String...) -> ProcessGroup {
        let members = executables.enumerated().map { index, executable in
            ProcessMember(key: ProcessKey(pid: pid_t(index + 1), start: 1), executable: executable, parent: 1, cpu: 0)
        }
        return ProcessGroup(id: "x", name: "x", icon: nil, memory: 0, cpu: 0, processCount: members.count, canQuit: inDock,
                            applicationPID: application, role: role, members: members)
    }

    @Test func anAppIsQuitAndCanBeOpenedAgain() {
        let app = group(role: .app, application: 1, inDock: true, "/Applications/A.app/Contents/MacOS/A", "/Applications/A.app/Contents/Helper")
        #expect(app.ending == .quit && app.canReopen && app.stoppableMembers.isEmpty, "its helpers are parts of it")
        let inMenuBar = group(role: .app, application: 1, "/Applications/B.app/Contents/MacOS/B")
        #expect(inMenuBar.ending == .quit && inMenuBar.canReopen, "it has no Dock icon and still quits")
    }

    @Test func whatAnAppLeftBehindIsStopped() {
        let left = group(role: .app, "/Applications/A.app/Contents/Helper", "/Applications/A.app/Contents/XPCServices/S.xpc/Contents/MacOS/S")
        #expect(left.ending == .stop && !left.canReopen)
        #expect(left.stoppableMembers.map(\.key.pid) == [1], "macOS starts its services again")
        #expect(group(role: .app, "/Applications/A.app/Contents/XPCServices/S.xpc/Contents/MacOS/S").ending == nil)
    }

    @Test func aProgramIsStopped() {
        #expect(group(role: .program, "/bin/a", "/bin/a").ending == .stop)
        #expect(group(role: .program, "/bin/a", "/bin/a").stoppableMembers.count == 2)
        // A script that opened a window: that process is quit, the others can be stopped.
        let windowed = group(role: .program, application: 1, inDock: true, "/bin/python3", "/bin/python3")
        #expect(windowed.ending == .quit && !windowed.canReopen && windowed.stoppableMembers.map(\.key.pid) == [2])
        // One that is registered as an application without having a window.
        #expect(group(role: .program, application: 1, "/bin/osascript").ending == .stop)
    }

    @Test(arguments: [ProcessRole.system, .otherUser, .toolsy])
    func whatIsNotTheUsersIsNotEnded(role: ProcessRole) {
        let group = group(role: role, application: 1, "/bin/a")
        #expect(group.ending == nil && group.stoppableMembers.isEmpty && !group.canReopen)
    }
}

@MainActor
final class QuitActionTests {
    private let bench = Bench()

    deinit { try? FileManager.default.removeItem(at: bench.root) }

    @Test func quittingAsksFirst() async throws {
        let (editor, app) = bench.startEditor()
        bench.actions.quit(editor)
        #expect(bench.panel.dialog?.title == "Quit “Editor”?" && bench.panel.dialog?.isDestructive == false)
        bench.answer(false)
        #expect(app.requests.isEmpty && bench.panel.dialog == nil)
        bench.actions.quit(editor)
        bench.answer(true)
        #expect(app.requests == [.quit] && bench.panel.dialog == nil)
    }

    @Test func forcingWarnsOfWhatIsLost() {
        let (editor, app) = bench.startEditor()
        bench.actions.forceQuit(editor)
        #expect(bench.panel.dialog?.isDestructive == true && bench.panel.dialog?.warning == "What isn’t saved is lost.")
        bench.answer(true)
        #expect(app.requests == [.forceQuit])
    }

    @Test func whatHasQuitAlreadyIsSaid() {
        let (editor, _) = bench.startEditor()
        bench.mac.applications = [:]
        for act in [bench.actions.quit, bench.actions.reopen, bench.actions.forceQuit] {
            act(editor)
            bench.answer(true)
            #expect(bench.panel.dialog?.title.contains("Editor") == true && bench.panel.dialog?.cancelTitle == nil, "a notice")
            #expect(bench.panel.dialog?.message == "It may have quit already.")
            bench.answer(true)
        }
    }

    @Test func reopeningAsksAndShowsThatItWaits() async throws {
        let (editor, app) = bench.startEditor()
        bench.actions.reopen(editor)
        #expect(app.requests.isEmpty)
        bench.answer(true)
        #expect(app.requests == [.quit] && bench.control.reopening == [editor.id])
        #expect(bench.actions.note(on: editor) == "It opens again as soon as it has quit.")
        bench.mac.end(50)
        for _ in 0..<400 where !bench.control.reopening.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        #expect(bench.mac.opened == [editor.id])
    }
}

@MainActor
final class StopActionTests {
    private let bench = Bench()

    deinit { try? FileManager.default.removeItem(at: bench.root) }

    @Test func aSingleProcessIsStoppedAfterAsking() async throws {
        let bench = bench, node = bench.startNode()
        async let stopped: Void = bench.actions.stop(of: node) { bench.waits.append($0) }
        let question = try await bench.dialog()
        #expect(question.title == "Stop “node”?" && question.details == ["/work/2"] && question.warning == nil)
        #expect(bench.isRunning(101) && bench.waits.isEmpty)
        bench.answer(true)
        await stopped
        #expect(!bench.isRunning(101) && bench.mac.signals == [101: [SIGTERM]])
        #expect(bench.waits == [true, false] && bench.announced == ["Processes stopped: 1"] && bench.panel.dialog == nil)
    }

    @Test func aRefusalStopsNothing() async throws {
        let node = bench.startNode(2)
        async let stopped: Void = bench.actions.stop(of: node)
        _ = try await bench.dialog()
        bench.answer(false)
        await stopped
        #expect(bench.isRunning(101, 102) && bench.mac.signals.isEmpty && bench.announced.isEmpty)
    }

    @Test func allOfAProgramSaysHowManyAndWhere() async throws {
        let node = bench.startNode(9)
        async let stopped: Void = bench.actions.stop(of: node)
        let question = try await bench.dialog()
        #expect(question.title == "Stop all of “node”?" && question.message?.contains("(9)") == true)
        #expect(question.details == ["/work/2 ×2", "/work/3", "/work/4", "/work/5", "/work/6", "/work/7", "…"])
        bench.answer(true)
        await stopped
        #expect(bench.mac.signals.count == 9 && bench.announced == ["Processes stopped: 9"])
    }

    @Test func oneOfSeveralIsStoppedAndTheOthersGoOn() async throws {
        let node = bench.startNode(3)
        async let stopped: Void = bench.actions.stop(node.members[1], of: node)
        let question = try await bench.dialog()
        #expect(question.title == "Stop one process of “node”?" && question.details == ["/work/2"])
        bench.answer(true)
        await stopped
        #expect(bench.isRunning(101, 103) && !bench.isRunning(102))
    }

    @Test func whatTakesNoNoticeCanBeForced() async throws {
        let node = bench.startNode(3)
        bench.mac.stubborn = [102]
        async let stopped: Void = bench.actions.stop(of: node)
        _ = try await bench.dialog()
        bench.answer(true)
        try await Task.sleep(for: .milliseconds(20))
        let question = try await bench.dialog()
        #expect(question.title == "“node” is still running" && question.message?.contains(": 1.") == true)
        #expect(question.isDestructive && question.warning != nil && question.details == ["/work/2"])
        #expect(!bench.isRunning(101) && bench.isRunning(102))
        bench.answer(true)
        await stopped
        #expect(bench.mac.signals[102] == [SIGTERM, SIGKILL] && !bench.isRunning(102))
        #expect(bench.announced == ["Processes stopped: 1"])
    }

    @Test func forcingAsksAndWarnsToo() async throws {
        let node = bench.startNode(2)
        async let stopped: Void = bench.actions.forceStop(node)
        let question = try await bench.dialog()
        #expect(question.title == "Force “node” to stop?" && question.isDestructive && question.warning == "What isn’t saved is lost.")
        bench.answer(true)
        await stopped
        #expect(bench.mac.signals == [101: [SIGKILL], 102: [SIGKILL]])
    }

    @Test func aClosedPanelIsNotAskedAnything() async throws {
        let node = bench.startNode()
        bench.mac.stubborn = [101]
        async let stopped: Void = bench.actions.stop(of: node)
        _ = try await bench.dialog()
        bench.answer(true)
        bench.panel.isPresented = false
        await stopped
        #expect(bench.panel.dialog == nil && bench.isRunning(101) && bench.announced.isEmpty)
    }

    @Test func aQuestionOnScreenIsNotReplaced() async throws {
        let node = bench.startNode(), (editor, app) = bench.startEditor()
        bench.mac.stubborn = [101]
        async let stopped: Void = bench.actions.stop(of: node)
        _ = try await bench.dialog()
        bench.answer(true)
        bench.actions.quit(editor)
        await stopped
        #expect(bench.panel.dialog?.title == "Quit “Editor”?", "or Return would force what the user has not read yet")
        bench.answer(true)
        #expect(app.requests == [.quit] && bench.mac.signals[101] == [SIGTERM])
    }

    @Test func aProcessWithAWindowIsNotStoppedByASignal() async throws {
        let node = bench.startNode(2)
        bench.dockApplications = [101, 102]
        await bench.actions.stop(of: node)
        #expect(bench.panel.dialog?.title == "“node” has a window open" && bench.panel.dialog?.cancelTitle == nil)
        bench.answer(true)
        bench.dockApplications = [101]
        async let stopped: Void = bench.actions.stop(of: node)
        _ = try await bench.dialog()
        bench.answer(true)
        await stopped
        #expect(bench.isRunning(101) && !bench.isRunning(102))
    }
}

@MainActor
final class PaceActionTests {
    private let bench = Bench()

    deinit { try? FileManager.default.removeItem(at: bench.root) }

    @Test func slowingDownIsUndoneWithoutAQuestion() {
        let node = bench.startNode()
        #expect(bench.actions.pace(of: node) == .full)
        bench.actions.slowDown(node)
        #expect(bench.actions.pace(of: node) == .slowed(.user) && bench.mac.slow == [101] && bench.panel.dialog == nil)
        bench.actions.restore(node)
        #expect(bench.actions.pace(of: node) == .full && bench.mac.slow.isEmpty && bench.panel.dialog == nil)
    }

    @Test func theAppInFrontIsNotSlowedDownAndSaysWhy() {
        let (editor, _) = bench.startEditor()
        bench.mac.front = (50, editor.id)
        #expect(bench.actions.pace(of: editor) == .inFront)
        bench.actions.slowDown(editor)
        #expect(bench.panel.dialog?.title == "“Editor” can’t be slowed down now")
        #expect(bench.panel.dialog?.message == bench.actions.note(on: editor))
        #expect(bench.mac.slow.isEmpty)
    }

    @Test func aProgramThatHasEndedSaysSo() {
        let node = bench.startNode()
        bench.mac.end(101)
        bench.actions.slowDown(node)
        #expect(bench.panel.dialog?.title == "“node” couldn’t be slowed down" && bench.panel.dialog?.cancelTitle == nil)
    }

    @Test func theNoteSaysWhatItMeansHereAndHowLongItLasts() {
        let node = bench.startNode(), (editor, _) = bench.startEditor()
        #expect(bench.actions.note(on: node) == "Slowed down, it goes on working, but only on the efficiency cores.")
        let intel = Bench(hasEfficiencyCores: false)
        #expect(intel.actions.note(on: intel.startNode()) == "Slowed down, it goes on working, but with the lowest priority.")
        bench.actions.slowDown(node)
        bench.actions.slowDown(editor)
        #expect(bench.actions.note(on: node) == "Slowed down until you choose Full Speed.")
        #expect(bench.actions.note(on: editor) == "Slowed down until you choose Full Speed or switch to it.")
        bench.actions.restore(node)
        #expect(bench.control.slowDown(node, because: .overload))
        #expect(bench.actions.note(on: node) == "Slowed down by overload protection until the Mac catches up.")
    }

    @Test func protectionIsOfferedOnlyWhereItMeansSomething() {
        let node = bench.startNode()
        #expect(!bench.actions.offersProtection(of: node))
        bench.overload.set(on: true)
        #expect(bench.actions.offersProtection(of: node) && !bench.actions.isProtected(node))
        bench.actions.setProtected(true, node)
        #expect(bench.overload.protected == [ProtectedProgram(id: "program:node", name: "node")])
        bench.overload.set(on: false)
        #expect(bench.actions.offersProtection(of: node), "so that it can be taken back")
        bench.actions.setProtected(false, node)
        #expect(bench.overload.protected.isEmpty && !bench.actions.offersProtection(of: node))
    }

    @Test func finderShowsWhatTheUserWouldLookFor() {
        var node = bench.startNode()
        #expect(bench.actions.file(of: bench.startEditor().group) == "/Applications/Editor.app")
        #expect(bench.actions.file(of: node) == "/bin/node", "the program itself")
        node.interpreter = "node"
        #expect(bench.actions.file(of: node) == "/work/2", "not the interpreter, but where the script runs")
        bench.folders = [:]
        #expect(bench.actions.file(of: node) == "/bin/node")
        node.members = []
        #expect(bench.actions.file(of: node) == nil)
        bench.actions.showInFinder(node)
        #expect(bench.panel.dialog?.title == "“node” can’t be shown in Finder")
    }
}
