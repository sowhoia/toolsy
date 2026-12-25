import Darwin
import Foundation
import Testing
@testable import Toolsy

/// The real system calls, on a Mac that has no processes but those a test started: whatever `ProcessControl` looks for, it
/// can find and touch nobody else's.
private final class OwnProcesses: ProcessCalls {
    private let mac = MacProcessCalls()
    var pids: Set<pid_t>

    init(_ pids: Set<pid_t>) {
        self.pids = pids
    }

    func processes() -> [LiveProcess] { pids.compactMap(mac.process) }
    func process(_ pid: pid_t) -> LiveProcess? { pids.contains(pid) ? mac.process(pid) : nil }
    func setBackground(_ isInBackground: Bool, of pid: pid_t) -> Bool { pids.contains(pid) && mac.setBackground(isInBackground, of: pid) }
    func signal(_ signal: Int32, to pid: pid_t) -> Bool { pids.contains(pid) && mac.signal(signal, to: pid) }
    func canHaveInherited(_ pid: pid_t) -> Bool { mac.canHaveInherited(pid) }
    func responsiblePID(for pid: pid_t) -> pid_t? { mac.responsiblePID(for: pid) }
    func frontmostApplication() -> (pid: pid_t, bundle: String?)? { nil }
    func application(of group: ProcessGroup) -> (any QuittableApplication)? { nil }
    func open(app bundle: String) async -> Bool { false }
    func waitForExit(of pid: pid_t, within limit: Duration) async { await mac.waitForExit(of: pid, within: limit) }
    func pause(for duration: Duration) async { await mac.pause(for: min(duration, .milliseconds(200))) }
    func now() -> UInt64 { mac.now() }
    func bootSession() -> String? { mac.bootSession() }
}

@MainActor
struct ProcessControlLiveTests {
    private let root = FileManager.default.temporaryDirectory.appending(path: "ToolsyLive-\(UUID().uuidString)", directoryHint: .isDirectory)

    private func waitUntil(_ what: String, _ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(20)
        while !condition() {
            guard ContinuousClock.now < deadline else {
                Issue.record("timed out waiting for \(what)")
                throw CancellationError()
            }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    private func isSlow(_ pid: pid_t) -> Bool? { ProcessFacts(of: pid)?.isInBackground }

    /// Children as the sampler would describe them, once they run what they were started for.
    private func group(_ pids: pid_t..., running name: String = "sleep") async throws -> ProcessGroup {
        try await waitUntil("the children to run \(name)") { pids.allSatisfy { ProcessFacts(of: $0)?.shortName == name } }
        // The name changes a moment before the exec is over.
        try await Task.sleep(for: .milliseconds(50))
        let members = try pids.map { pid in
            ProcessMember(key: try #require(ProcessSampler.key(of: pid)), executable: "/bin/\(name)", parent: getpid(), cpu: 0, shortName: name)
        }
        return ProcessGroup(id: "program:\(name)", name: name, icon: nil, memory: 0, cpu: 0, processCount: pids.count, canQuit: false,
                            role: .program, members: members)
    }

    @Test func aRealProcessIsSlowedDownAndRestored() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let shell = try ChildShell("/bin/sleep 30 & echo $!; read line")
        let pid = try shell.child()
        let control = ProcessControl(dataRoot: root, calls: OwnProcesses([pid]))
        let sleep = try await group(pid)
        #expect(isSlow(pid) == false)
        #expect(control.slowDown(sleep, because: .user))
        #expect(isSlow(pid) == true, "the kernel says so")
        control.follow([sleep])
        #expect(control.slowed.map(\.id) == ["program:sleep"])
        control.restore("program:sleep")
        #expect(isSlow(pid) == false && control.slowed.isEmpty)
    }

    @Test func whatARealProcessStartsInheritsAndIsRestored() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        // The shell starts one child that ends before the restore, leaving its own child to launchd.
        let shell = try ChildShell("read line; (/bin/sleep 30 & echo $!); /bin/sleep 30 & echo $!; read line")
        let calls = OwnProcesses([shell.pid])
        let control = ProcessControl(dataRoot: root, calls: calls)
        #expect(control.slowDown(try await group(shell.pid, running: "bash"), because: .user))
        shell.goOn()
        let orphan = try shell.child(), child = try shell.child()
        calls.pids.formUnion([orphan, child])
        try await waitUntil("the orphan to be launchd's") { ProcessFacts(of: orphan)?.parent == 1 }
        #expect(isSlow(orphan) == true && isSlow(child) == true, "both inherited the state")
        control.restore("program:bash")
        // One that was just turning into sleep is only restored at the next look.
        await control.looks?.value
        #expect([shell.pid, orphan, child].map(isSlow) == [false, false, false])
    }

    @Test func aRealProcessLeftSlowIsRestoredByTheNextToolsy() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let shell = try ChildShell("/bin/sleep 30 & echo $!; read line")
        let pid = try shell.child()
        let calls = OwnProcesses([pid])
        #expect(ProcessControl(dataRoot: root, calls: calls).slowDown(try await group(pid), because: .overload))
        #expect(isSlow(pid) == true, "the Toolsy that did it is gone, the state is not")
        let next = ProcessControl(dataRoot: root, calls: calls)
        next.recover()
        #expect(isSlow(pid) == false)
        await next.looks?.value
        #expect(!FileManager.default.fileExists(atPath: root.appending(path: "Slowed.json").path(percentEncoded: false)))
    }

    @Test func aRealProcessIsStopped() async throws {
        let shell = try ChildShell("/bin/sleep 30 & echo $!; read line")
        let pid = try shell.child()
        let control = ProcessControl(dataRoot: root, calls: OwnProcesses([pid]))
        let sleep = try await group(pid)
        let start = ContinuousClock.now
        #expect(await control.stop(sleep.members, of: sleep, patience: .seconds(20)).isEmpty)
        #expect(ContinuousClock.now - start < .seconds(15), "it is told as soon as the process ends")
        #expect(ProcessFacts(of: pid) == nil)
    }

    @Test func aRealProcessThatIgnoresTheSignalIsReportedAndCanBeForced() async throws {
        // An ignored signal stays ignored in what the shell turns into.
        let shell = try ChildShell("trap '' TERM; /bin/sleep 30 & echo $!; read line")
        let pid = try shell.child()
        let control = ProcessControl(dataRoot: root, calls: OwnProcesses([pid]))
        let sleep = try await group(pid)
        #expect(await control.stop(sleep.members, of: sleep, patience: .milliseconds(300)).map(\.key.pid) == [pid])
        #expect(ProcessFacts(of: pid) != nil)
        #expect(await control.stop(sleep.members, of: sleep, force: true, patience: .seconds(20)).isEmpty)
        #expect(ProcessFacts(of: pid) == nil)
    }

    /// What the rules rest on, asked of the kernel this runs on.
    @Test func theKernelTellsWhatTheRulesNeed() async throws {
        let calls = MacProcessCalls()
        #expect(calls.process(getpid())?.facts.user == getuid())
        #expect(calls.process(getpid())?.facts.isInBackground == false)
        #expect(calls.process(1) == nil, "launchd is root's")
        #expect(calls.process(0) == nil && calls.process(-1) == nil)
        #expect(!calls.setBackground(true, of: 0) && !calls.setBackground(true, of: 1) && !calls.setBackground(true, of: -1))
        #expect(!calls.signal(0, to: 0) && !calls.signal(0, to: 1) && !calls.signal(0, to: -1), "0 and below mean many processes")
        #expect(calls.bootSession()?.isEmpty == false && calls.bootSession() == calls.bootSession())
        #expect(calls.now() > (try #require(calls.process(getpid()))).key.start)
        #expect(calls.processes().contains { $0.key == ProcessSampler.key(of: getpid()) })
        #expect(ProcessFacts.isStartedByLaunchd(getpid()) != true && calls.canHaveInherited(getpid()))
        #expect(ProcessFacts.workingDirectory(of: getpid()) == FileManager.default.currentDirectoryPath)
        #expect(ProcessFacts.executable(of: getpid()) != nil && ProcessFacts.executable(of: -1) == nil)
        // Every session has agents that launchd started: no other process can have handed them anything down.
        #expect(calls.processes().contains { $0.facts.parent == 1 && !calls.canHaveInherited($0.key.pid) })
        await calls.waitForExit(of: getpid(), within: .milliseconds(50))
    }
}
