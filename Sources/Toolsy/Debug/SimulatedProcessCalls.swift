#if DEBUG
import Foundation

/// Stands in for macOS's side of `ProcessControl` in debug runs on scratch data (`--data-root`): the user's programs are
/// seen as they are, but slowing, quitting, ending and opening them is only pretended. Programs in the
/// folder `Programs` beside the scratch data are there to try it on, and are really slowed down and ended. (What runs from
/// the scratch data itself counts as Toolsy's own.)
final class SimulatedProcessCalls: ProcessCalls {
    private struct PretendedApplication: QuittableApplication {
        let end: () -> Void

        func terminate() -> Bool {
            end()
            return true
        }

        func forceTerminate() -> Bool { terminate() }
    }

    private let mac = MacProcessCalls()
    private let ownFolder: String
    private var slowed: Set<ProcessKey> = []
    private var ended: Set<ProcessKey> = []

    init(dataRoot: URL) {
        ownFolder = dataRoot.resolvingSymlinksInPath().deletingLastPathComponent().path(percentEncoded: false) + "Programs/"
    }

    private func isOwn(_ pid: pid_t) -> Bool {
        ProcessFacts.executable(of: pid)?.hasPrefix(ownFolder) == true
    }

    private func pretended(_ process: LiveProcess) -> LiveProcess? {
        guard !ended.contains(process.key) else { return nil }
        var process = process
        if slowed.contains(process.key) { process.facts.isInBackground = true }
        return process
    }

    func processes() -> [LiveProcess] { mac.processes().compactMap(pretended) }

    func process(_ pid: pid_t) -> LiveProcess? { mac.process(pid).flatMap(pretended) }

    func setBackground(_ isInBackground: Bool, of pid: pid_t) -> Bool {
        if isOwn(pid) { return mac.setBackground(isInBackground, of: pid) }
        guard let key = process(pid)?.key else { return false }
        if isInBackground { slowed.insert(key) } else { slowed.remove(key) }
        log("\(isInBackground ? "slows down" : "restores") \(pid)")
        return true
    }

    func signal(_ signal: Int32, to pid: pid_t) -> Bool {
        if isOwn(pid) { return mac.signal(signal, to: pid) }
        guard let key = process(pid)?.key else { return false }
        ended.insert(key)
        log("sends signal \(signal) to \(pid)")
        return true
    }

    func canHaveInherited(_ pid: pid_t) -> Bool { mac.canHaveInherited(pid) }

    func responsiblePID(for pid: pid_t) -> pid_t? { mac.responsiblePID(for: pid) }

    func frontmostApplication() -> (pid: pid_t, bundle: String?)? { mac.frontmostApplication() }

    func application(of group: ProcessGroup) -> (any QuittableApplication)? {
        guard mac.application(of: group) != nil, let pid = group.applicationPID else { return nil }
        return PretendedApplication { [weak self] in
            guard let self, let key = self.process(pid)?.key else { return }
            self.ended.insert(key)
            self.log("quits \(group.name)")
        }
    }

    func open(app bundle: String) async -> Bool {
        log("opens \(bundle)")
        return true
    }

    func waitForExit(of pid: pid_t, within limit: Duration) async {
        guard process(pid) != nil else { return }
        await mac.waitForExit(of: pid, within: limit)
    }

    func now() -> UInt64 { mac.now() }

    func bootSession() -> String? { mac.bootSession() }

    private func log(_ message: String) {
        FileHandle.standardOutput.write(Data("Toolsy simulated processes: \(message)\n".utf8))
    }
}
#endif
