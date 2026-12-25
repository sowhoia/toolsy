import Darwin
import Foundation
@testable import Toolsy

/// A made-up Mac for `ProcessControl`: a process hands the background state down to what it starts, and what has lost its
/// parent becomes launchd's, as the kernel does it.
final class MadeUpMac: ProcessCalls {
    struct Entry {
        var process: LiveProcess
        var isStartedByLaunchd: Bool
        var responsible: pid_t?
    }

    final class App: QuittableApplication {
        enum Request { case quit, forceQuit }
        private(set) var requests: [Request] = []
        /// Called when it is asked.
        var onRequest: (Request) -> Void = { _ in }

        func terminate() -> Bool { ask(.quit) }
        func forceTerminate() -> Bool { ask(.forceQuit) }

        private func ask(_ request: Request) -> Bool {
            requests.append(request)
            onRequest(request)
            return true
        }
    }

    var table: [pid_t: Entry] = [:]
    var time: UInt64 = 1_000
    var session: String? = "today"
    var front: (pid: pid_t, bundle: String?)?
    var applications: [String: App] = [:]
    /// Processes macOS does not let anybody change.
    var refusing: Set<pid_t> = []
    /// macOS does not say which processes there are.
    var isSilent = false
    /// Processes that take no notice of SIGTERM.
    var stubborn: Set<pid_t> = []
    /// Called right before and right after every change of a process's state.
    var onChange: (pid_t, Bool) -> Void = { _, _ in }
    /// Whether time passes when Toolsy waits for it to: then at once. Otherwise Toolsy never gets to what it does later.
    var timePasses = false
    /// Called when some time passes.
    var onPause: () -> Void = {}
    private(set) var changes = 0
    private(set) var signals: [pid_t: [Int32]] = [:]
    private(set) var opened: [String] = []
    private(set) var waits: [Duration] = []
    private(set) var pauses: [Duration] = []

    /// The processes in the background state.
    var slow: Set<pid_t> { Set(table.values.filter(\.process.facts.isInBackground).map(\.process.key.pid)) }

    /// Starts a process: from another one, or by launchd.
    @discardableResult
    func start(_ pid: pid_t, _ name: String = "node", from parent: pid_t = 1, job: pid_t? = nil, responsible: pid_t? = nil) -> ProcessKey {
        time += 10
        let key = ProcessKey(pid: pid, start: time), starter = table[parent]?.process.facts
        table[pid] = Entry(process: LiveProcess(key: key, facts: ProcessFacts(
            parent: parent, processGroup: job ?? starter?.processGroup ?? pid, user: 501, shortName: name,
            isInBackground: starter?.isInBackground ?? false
        )), isStartedByLaunchd: parent == 1, responsible: responsible)
        return key
    }

    func end(_ pid: pid_t) {
        table[pid] = nil
        for child in table.keys where table[child]?.process.facts.parent == pid { table[child]?.process.facts.parent = 1 }
    }

    /// Changes the state of a process as something other than Toolsy does it.
    func set(_ pid: pid_t, inBackground: Bool) {
        table[pid]?.process.facts.isInBackground = inBackground
    }

    /// Ends an exec that had begun before the process was restored: the new program has the state the old one had then.
    func finishExec(_ pid: pid_t, _ name: String) {
        table[pid]?.process.facts.shortName = name
        set(pid, inBackground: true)
    }

    /// The processes as a sample groups them.
    func group(_ id: String, _ pids: pid_t..., role: ProcessRole = .program, application: pid_t? = nil) -> ProcessGroup {
        let members = pids.compactMap { table[$0]?.process }.map { process in
            ProcessMember(key: process.key, executable: "/bin/" + process.facts.shortName, parent: process.facts.parent, cpu: 0,
                          shortName: process.facts.shortName)
        }
        return ProcessGroup(id: id, name: id, icon: nil, memory: 0, cpu: 0, processCount: pids.count, canQuit: false,
                            applicationPID: application, role: role, members: members)
    }

    // MARK: ProcessCalls

    func processes() -> [LiveProcess] { isSilent ? [] : table.values.map(\.process) }
    func process(_ pid: pid_t) -> LiveProcess? { table[pid]?.process }

    func setBackground(_ isInBackground: Bool, of pid: pid_t) -> Bool {
        onChange(pid, isInBackground)
        guard table[pid] != nil, !refusing.contains(pid) else { return false }
        changes += 1
        set(pid, inBackground: isInBackground)
        onChange(pid, isInBackground)
        return true
    }

    func signal(_ signal: Int32, to pid: pid_t) -> Bool {
        signals[pid, default: []].append(signal)
        guard table[pid] != nil else { return false }
        if signal == SIGKILL || !stubborn.contains(pid) { end(pid) }
        return true
    }

    func canHaveInherited(_ pid: pid_t) -> Bool { table[pid]?.isStartedByLaunchd == false }
    func responsiblePID(for pid: pid_t) -> pid_t? { table[pid]?.responsible }
    func frontmostApplication() -> (pid: pid_t, bundle: String?)? { front }
    func application(of group: ProcessGroup) -> (any QuittableApplication)? { applications[group.id] }

    func open(app bundle: String) async -> Bool {
        opened.append(bundle)
        return true
    }

    func waitForExit(of pid: pid_t, within limit: Duration) async { waits.append(limit) }

    func pause(for duration: Duration) async {
        guard timePasses else {
            try? await Task.sleep(for: .seconds(3_600))
            return
        }
        pauses.append(duration)
        onPause()
    }

    func bootSession() -> String? { session }

    func now() -> UInt64 {
        time += 1
        return time
    }
}
