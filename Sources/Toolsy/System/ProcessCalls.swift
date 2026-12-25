import AppKit
import Darwin

/// A process of the user as it is right now, not as the last sample saw it.
nonisolated struct LiveProcess: Equatable, Sendable {
    var key: ProcessKey
    var facts: ProcessFacts
}

/// What quitting an app takes of `NSRunningApplication`.
protocol QuittableApplication {
    /// Asks it to quit, as its menu does.
    func terminate() -> Bool
    /// Ends it at once, with whatever it has not saved.
    func forceTerminate() -> Bool
}

extension NSRunningApplication: QuittableApplication {}

/// What `ProcessControl` asks of macOS. A protocol, so that its rules can be tested on made-up processes and no process has
/// to suffer for it.
protocol ProcessCalls {
    /// The user's processes.
    func processes() -> [LiveProcess]
    /// One of them; nil when none runs under this pid.
    func process(_ pid: pid_t) -> LiveProcess?
    /// Puts a process in the background state or takes it out. False when macOS refuses, or it has ended.
    func setBackground(_ isInBackground: Bool, of pid: pid_t) -> Bool
    /// Sends a signal. False when macOS refuses, or the process has ended.
    func signal(_ signal: Int32, to pid: pid_t) -> Bool
    /// Whether a process that is in the background state can have it from the one that started it. What launchd started
    /// cannot: macOS puts app extensions in that state by itself.
    func canHaveInherited(_ pid: pid_t) -> Bool
    /// The other process macOS holds responsible for this one.
    func responsiblePID(for pid: pid_t) -> pid_t?
    /// The app the user is working in.
    func frontmostApplication() -> (pid: pid_t, bundle: String?)?
    /// The running application of a group; nil when it has quit, or was never one.
    func application(of group: ProcessGroup) -> (any QuittableApplication)?
    /// Opens an app without bringing it to the front. False when that failed.
    func open(app bundle: String) async -> Bool
    /// Waits for a process to end, at most for `limit`.
    func waitForExit(of pid: pid_t, within limit: Duration) async
    /// Lets this much time pass, less when the task is cancelled.
    func pause(for duration: Duration) async
    /// Mach absolute time, the clock processes tell their start by.
    func now() -> UInt64
    /// macOS's name for the time since the Mac started.
    func bootSession() -> String?
}

extension ProcessCalls {
    func pause(for duration: Duration) async {
        try? await Task.sleep(for: duration, tolerance: duration / 5)
    }
}

struct MacProcessCalls: ProcessCalls {
    func processes() -> [LiveProcess] {
        var pids: [pid_t] = []
        let count = ProcessFacts.listUserProcesses(into: &pids)
        return pids.prefix(count).compactMap(process)
    }

    func process(_ pid: pid_t) -> LiveProcess? {
        guard pid > 0, let key = ProcessSampler.key(of: pid), let facts = ProcessFacts(of: pid) else { return nil }
        return LiveProcess(key: key, facts: facts)
    }

    func setBackground(_ isInBackground: Bool, of pid: pid_t) -> Bool {
        // For the kernel 0 is the process that asks.
        pid > 1 && setpriority(PRIO_DARWIN_PROCESS, id_t(pid), isInBackground ? PRIO_DARWIN_BG : 0) == 0
    }

    func signal(_ signal: Int32, to pid: pid_t) -> Bool {
        // 0 and negative numbers address whole process groups.
        pid > 1 && kill(pid, signal) == 0
    }

    func canHaveInherited(_ pid: pid_t) -> Bool {
        if let isStartedByLaunchd = ProcessFacts.isStartedByLaunchd(pid) { return !isStartedByLaunchd }
        // A kernel that does not tell: what launchd starts and is put in that state are parts of macOS, extensions and services.
        guard let executable = ProcessFacts.executable(of: pid) else { return false }
        return !executable.contains(".appex/") && !ProcessGrouping.isXPCService(executable)
            && ProcessRules.role(of: executable, isInApp: false, isOfAnotherUser: false, isToolsys: false) != .system
    }

    func responsiblePID(for pid: pid_t) -> pid_t? {
        ProcessFacts.responsiblePID(for: pid)
    }

    func frontmostApplication() -> (pid: pid_t, bundle: String?)? {
        NSWorkspace.shared.frontmostApplication.map { ($0.processIdentifier, $0.bundleURL?.path) }
    }

    func application(of group: ProcessGroup) -> (any QuittableApplication)? {
        ProcessMonitor.application(of: group)
    }

    func open(app bundle: String) async -> Bool {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        configuration.addsToRecentItems = false
        configuration.promptsUserIfNeeded = false
        // Right after an app has ended macOS can still take it for running, and then opens nothing.
        for _ in 0..<3 {
            do {
                try await Task.sleep(for: .milliseconds(500))
                _ = try await NSWorkspace.shared.openApplication(at: URL(filePath: bundle), configuration: configuration)
                return true
            } catch is CancellationError {
                return false
            } catch {
                continue
            }
        }
        return false
    }

    func waitForExit(of pid: pid_t, within limit: Duration) async {
        let (ended, end) = AsyncStream.makeStream(of: Void.self)
        let source = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .main)
        source.setEventHandler { end.finish() }
        source.activate()
        // Gone before anything watched it.
        if ProcessFacts(of: pid) == nil { end.finish() }
        let timeout = Task {
            try? await Task.sleep(for: limit)
            end.finish()
        }
        for await _ in ended {}
        timeout.cancel()
        source.cancel()
    }

    func now() -> UInt64 {
        mach_absolute_time()
    }

    func bootSession() -> String? {
        Sysctl.string("kern.bootsessionuuid")
    }
}
