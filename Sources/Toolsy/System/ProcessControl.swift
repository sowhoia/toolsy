import AppKit
import Observation
import os
import ToolsyShared

/// Why a program is slowed down.
nonisolated enum SlowReason: String, Codable, Sendable {
    /// The user chose it.
    case user
    /// Overload protection did, and undoes it by itself.
    case overload
}

/// A program Toolsy has slowed down.
nonisolated struct SlowedProgram: Identifiable, Equatable, Sendable {
    /// The id of its `ProcessGroup`.
    let id: String
    var name: String
    var reason: SlowReason
    var since: Date
}

/// What the overload guard needs of `ProcessControl`, so that tests can stand in for it.
protocol ProcessSlowing: AnyObject {
    /// What is slowed down now, the longest first.
    var slowed: [SlowedProgram] { get }
    /// Slows down the group's processes and whatever they start from now on. False when nothing was slowed: the group
    /// may not be, or its processes are gone.
    @discardableResult func slowDown(_ group: ProcessGroup, because reason: SlowReason) -> Bool
    /// Back to full speed: the group's processes and everything they started meanwhile.
    func restore(_ id: ProcessGroup.ID)
    /// Takes a new sample: programs that are gone are forgotten, and a slowed app's new processes are slowed too.
    func follow(_ groups: [ProcessGroup])
}

/// Slows programs down and ends them, at the user's word or the overload guard's. One for the whole run of Toolsy.
///
/// Slowed down means macOS's background state (`PRIO_DARWIN_BG`): the lowest priority, on Apple silicon the efficiency cores
/// alone, throttled disk and network. The program goes on working. The state belongs to the process, not to Toolsy: it is
/// handed down to whatever the process starts and stays when Toolsy is gone. Hence the record (`SlowRecord`), written before
/// anything is slowed down, and the search for heirs whenever a program is restored (`SlowedLineage`).
///
/// A process that is just turning into another program (exec) can take a change back: the new program begins with the state
/// from before it, and nothing tells. So what was restored stays in the books, and in the record, for some seconds, and is
/// looked at again.
///
/// Every process is looked up again right before something is done to it: since the last sample it may have ended and its
/// pid been given to another, or it may run another program by now.
@Observable
final class ProcessControl: ProcessSlowing {
    /// What is slowed down now, the longest first.
    private(set) var slowed: [SlowedProgram] = []
    /// The apps that were asked to quit and will be opened again as soon as they are gone.
    var reopening: Set<ProcessGroup.ID> = []

    @ObservationIgnored let calls: any ProcessCalls
    @ObservationIgnored private let file: SlowRecordFile
    @ObservationIgnored private var programs: [Program] = []
    /// When the first of `programs` was slowed down; nil while there is none.
    @ObservationIgnored private var began: UInt64?
    @ObservationIgnored private var hasRecovered = false
    @ObservationIgnored private var isEnding = false
    /// The second and the third look at what was restored last.
    @ObservationIgnored private(set) var looks: Task<Void, Never>?

    static let logger = Logger(subsystem: ToolsyPaths.bundleIdentifier, category: "processes")

    private struct Program {
        var slowed: SlowedProgram
        /// When it was first slowed down, by the clock processes tell their start by.
        var since: UInt64
        /// The processes Toolsy slowed down.
        var processes: Set<ProcessKey> = []
        /// What those started later, which has inherited the state.
        var heirs: Set<ProcessKey> = []
        /// Every process of its group Toolsy has looked at, so that one that is not to be slowed down is not tried again.
        var seen: Set<ProcessKey> = []
        /// Back at full speed, and only here until it is certain that all of it is.
        var isRestored = false

        var known: Set<ProcessKey> { processes.union(heirs) }
    }

    /// `dataRoot` is Toolsy's data folder, where the record is kept.
    init(dataRoot: URL, calls: any ProcessCalls = MacProcessCalls()) {
        file = SlowRecordFile(dataRoot: dataRoot)
        self.calls = calls
    }

    // MARK: Slowing down

    /// Slows down the group's processes and whatever they start from now on. False when nothing was slowed: the group is
    /// not the user's to control, is the app in front, its processes are gone or are in the background state already by
    /// somebody else's doing, the record cannot be written, or Toolsy quits. A program that overload protection slowed down
    /// becomes the user's when the user asks for the same.
    @discardableResult
    func slowDown(_ group: ProcessGroup, because reason: SlowReason) -> Bool {
        // The record of an earlier Toolsy is not to be overwritten before it was put to use.
        recover()
        guard hasRecovered, !isEnding, group.role.isControllable, !isInFront(group) else { return false }
        if index(of: group.id) == nil {
            // Restored a moment ago, it can still be in the books.
            let known = programs.first { $0.slowed.id == group.id }
            programs.removeAll { $0.slowed.id == group.id }
            let now = calls.now(), slowed = SlowedProgram(id: group.id, name: group.name, reason: reason, since: .now)
            programs.append(Program(slowed: slowed, since: known?.since ?? now, heirs: known?.known ?? []))
            began = began ?? now
        }
        let count = slow(group.members, of: group.id)
        guard let index = index(of: group.id), programs[index].processes.contains(where: isRunning) else {
            restore(group.id)
            return false
        }
        if reason == .user { programs[index].slowed.reason = .user }
        settle()
        if count > 0 {
            Self.logger.notice("""
                slowed down \(group.name, privacy: .public) (\(reason.rawValue, privacy: .public)): processes \(count)
                """)
        }
        return true
    }

    /// Puts those of `members` in the background state that are not in it, as part of the slowed program with this id, and takes
    /// over those that are because of another one. Returns how many processes that made.
    private func slow(_ members: [ProcessMember], of id: String) -> Int {
        guard let index = index(of: id) else { return 0 }
        var targets: [ProcessMember] = [], heirs: Set<ProcessKey> = []
        for member in members {
            programs[index].seen.insert(member.key)
            guard let process = running(member) else { continue }
            if !process.facts.isInBackground {
                targets.append(member)
            } else if isToolsysDoing(process), !programs[index].processes.contains(member.key) {
                heirs.insert(member.key)
            }
        }
        var taken = heirs.union(targets.map(\.key))
        guard !taken.isEmpty else { return 0 }
        // First the record: were Toolsy to die in between, the next one would only undo what was never done.
        let before = programs[index].processes
        programs[index].processes.formUnion(taken)
        guard save() else {
            programs[index].processes = before
            return 0
        }
        let refused = targets.filter { running($0) == nil || !calls.setBackground(true, of: $0.key.pid) }.map(\.key)
        taken.subtract(refused)
        programs[index].processes.subtract(refused)
        programs[index].heirs.subtract(taken)
        for other in programs.indices where other != index && !programs[other].known.isDisjoint(with: taken) {
            programs[other].processes.subtract(taken)
            programs[other].heirs.subtract(taken)
            // The same processes under another name: a program can turn into another one, or give itself a title.
            if programs[other].processes.isEmpty {
                programs[index].heirs.formUnion(programs[other].heirs)
                programs[other].heirs = []
            }
        }
        settle()
        return taken.count
    }

    /// Where the slowed program with this id is in the books.
    private func index(of id: String) -> Int? {
        programs.firstIndex { $0.slowed.id == id && !$0.isRestored }
    }

    /// The process a sample saw, if it still runs the same program.
    func running(_ member: ProcessMember) -> LiveProcess? {
        guard member.key.pid > 1, let process = calls.process(member.key.pid), process.key == member.key,
              member.shortName.isEmpty || process.facts.shortName == member.shortName else { return nil }
        return process
    }

    private func isRunning(_ key: ProcessKey) -> Bool {
        calls.process(key.pid)?.key == key
    }

    /// Whether a process in the background state has it from Toolsy or from something Toolsy slowed down, rather than from
    /// macOS or the user (`taskpolicy`), whose doing is not Toolsy's to undo.
    private func isToolsysDoing(_ process: LiveProcess) -> Bool {
        if programs.contains(where: { $0.known.contains(process.key) }) { return true }
        guard let began, process.key.start >= began else { return false }
        return calls.canHaveInherited(process.key.pid)
    }

    /// Whether the user works in this app right now, which is why it cannot be slowed down.
    func isInFront(_ group: ProcessGroup) -> Bool {
        guard let front = calls.frontmostApplication() else { return false }
        return front.bundle == group.id || group.members.contains { $0.key.pid == front.pid }
    }

    // MARK: Full speed

    /// Back to full speed: the program's processes and everything they started meanwhile. In the unlikely case that macOS
    /// does not let Toolsy, the program stays in `slowed`, as it is slow, and in the record, to be tried again.
    func restore(_ id: ProcessGroup.ID) {
        release { $0.slowed.id == id }
    }

    /// The same for everything slowed down for this reason, or for any, as when overload protection is switched off.
    func restoreAll(because reason: SlowReason? = nil) {
        release { reason == nil || $0.slowed.reason == reason }
    }

    /// Undoes what an earlier Toolsy that was killed or crashed left slowed down. For the launch; `slowDown` makes sure of it.
    func recover() {
        // Without the boot session a record can be neither trusted nor thrown away, and nothing be slowed down.
        guard !hasRecovered, let bootSession = calls.bootSession() else { return }
        hasRecovered = true
        guard let record = file.load(bootSession: bootSession) else { return }
        Self.logger.notice("an earlier Toolsy left programs slowed down: \(record.programs.count)")
        began = record.began
        programs = record.programs.map { program in
            Program(slowed: SlowedProgram(id: program.id, name: program.name, reason: program.reason, since: program.since),
                    since: program.sinceTime, processes: Set(program.processes))
        }
        restoreAll()
        // A record without programs.
        if programs.isEmpty { settle() }
    }

    /// For when Toolsy quits: restores everything at once and then makes sure of it, which takes a second when there was
    /// anything to restore. Nothing is slowed down from then on.
    func shutdown() async {
        isEnding = true
        restoreAll()
        guard !programs.isEmpty else { return }
        looks?.cancel()
        await calls.pause(for: .seconds(1))
        lift()
        forgetRestored()
    }

    /// The user has switched to this app: at once it is back at full speed, whoever slowed it down.
    func activated(_ application: NSRunningApplication) {
        activated(pid: application.processIdentifier, bundle: application.bundleURL?.path)
    }

    func activated(pid: pid_t, bundle: String?) {
        guard !slowed.isEmpty else { return }
        if let bundle, index(of: bundle) != nil {
            restore(bundle)
        } else if let process = calls.process(pid), process.facts.isInBackground, isToolsysDoing(process) {
            // An app inside another one (Simulator in Xcode), a program that has a window, or an app that a slowed program
            // started.
            let lineage = lineage(among: userProcesses() ?? [pid: process])
            if let source = lineage.source(of: process, responsible: calls.responsiblePID) { restore(programs[source].slowed.id) }
        }
    }

    private func release(where isReleased: (Program) -> Bool) {
        let released = programs.indices.filter { !programs[$0].isRestored && isReleased(programs[$0]) }
        guard !released.isEmpty else { return }
        let restored = released.map { programs[$0] }.filter { !$0.known.isEmpty }.map(\.slowed)
        for index in released { programs[index].isRestored = true }
        lift()
        for program in restored where index(of: program.id) == nil {
            Self.logger.notice("back at full speed: \(program.name, privacy: .public)")
        }
        looks?.cancel()
        looks = Task { [weak self, calls] in
            // To turn into another program takes a millisecond, but a slowed one on a busy Mac can need much longer.
            for pause in [Duration.seconds(1), .seconds(9)] {
                guard self?.programs.contains(where: \.isRestored) == true else { return }
                await calls.pause(for: pause)
                guard !Task.isCancelled else { return }
                self?.lift()
            }
            self?.forgetRestored()
        }
    }

    /// Takes the processes of the restored programs, and all that has or may have the state from them, out of it. What macOS does not let Toolsy restore counts
    /// as slowed down again, as it is.
    private func lift() {
        let restored = programs.indices.filter { programs[$0].isRestored }
        guard let anyRestored = restored.first else { return }
        var left = Set(restored)
        // A process can start another while this goes on, which then has inherited the state: looked at again until none has.
        for _ in 0..<8 {
            guard let running = userProcesses() else {
                // Without a list those that are known can still be looked up one by one.
                for key in restored.flatMap({ programs[$0].known }) {
                    guard let process = calls.process(key.pid), process.key == key, process.facts.isInBackground else { continue }
                    _ = calls.setBackground(false, of: key.pid)
                }
                left = Set(restored)
                break
            }
            let lineage = lineage(among: running)
            var targets: [(key: ProcessKey, program: Int)] = []
            for process in running.values where process.facts.isInBackground && isToolsysDoing(process) {
                if let source = lineage.source(of: process, responsible: calls.responsiblePID) {
                    if programs[source].isRestored { targets.append((process.key, source)) }
                } else {
                    // No link is left. It may be another program's that is still slowed down, but better one at full speed
                    // too many than one that stays slow though its program was restored.
                    targets.append((process.key, anyRestored))
                }
            }
            left = Set(targets.map(\.program))
            guard !targets.isEmpty else { break }
            for (key, program) in targets where isRunning(key) {
                // Known from now on, should the links to it be gone at the next look.
                programs[program].heirs.insert(key)
                _ = calls.setBackground(false, of: key.pid)
            }
        }
        if !left.isEmpty {
            Self.logger.error("some processes could not be brought back to full speed")
            for index in left { programs[index].isRestored = false }
        }
        settle()
    }

    private func forgetRestored() {
        programs.removeAll(where: \.isRestored)
        settle()
    }

    /// The user's processes by pid; nil when macOS does not tell, as Toolsy itself is always among them.
    private func userProcesses() -> [pid_t: LiveProcess]? {
        let processes = calls.processes()
        return processes.isEmpty ? nil : Dictionary(processes.map { ($0.key.pid, $0) }, uniquingKeysWith: { first, _ in first })
    }

    /// Its programs are those of the books, by their indices.
    private func lineage(among running: [pid_t: LiveProcess]) -> SlowedLineage {
        SlowedLineage(programs.map { .init(since: $0.since, processes: $0.known) }, running: running)
    }

    // MARK: A new sample

    /// Takes a new sample: programs that are gone are forgotten, and a slowed app's new processes are slowed too. Those of a
    /// program outside apps are not, unless a slowed one started them: another run of it is another matter.
    func follow(_ groups: [ProcessGroup]) {
        guard !slowed.isEmpty, let running = takeStock() else { return }
        // What a program that is gone left behind is brought back to full speed: nobody could do so later.
        release { program in !program.processes.contains { running[$0.pid]?.key == $0 } }
        for group in groups where group.role == .app {
            guard let index = index(of: group.id) else { continue }
            if isInFront(group) {
                restore(group.id)
            } else {
                let known = programs[index].seen.union(programs[index].heirs)
                let newcomers = group.members.filter { !known.contains($0.key) }
                if !newcomers.isEmpty { _ = slow(newcomers, of: group.id) }
            }
        }
    }

    /// Looks at what became of the slowed programs' processes and what those have started since. Returns the processes of
    /// the user; nil when macOS does not tell them, which is no reason to forget anything.
    private func takeStock() -> [pid_t: LiveProcess]? {
        guard let running = userProcesses() else { return nil }
        let jobs = Set(running.values.map(\.facts.processGroup))
        for index in programs.indices {
            // One that has ended is kept while a job it led runs, to recognise what is left of it. One that somebody else took
            // out of the state is no longer Toolsy's.
            let isRestored = programs[index].isRestored
            let isKept = { (key: ProcessKey) in
                running[key.pid].map { $0.key == key && ($0.facts.isInBackground || isRestored) } ?? jobs.contains(key.pid)
            }
            programs[index].processes = programs[index].processes.filter(isKept)
            programs[index].heirs = programs[index].heirs.filter(isKept)
            programs[index].seen = programs[index].seen.filter { running[$0.pid]?.key == $0 }
        }
        let lineage = lineage(among: running)
        for process in running.values where process.facts.isInBackground && isToolsysDoing(process) {
            guard let source = lineage.source(of: process, responsible: calls.responsiblePID),
                  !programs[source].processes.contains(process.key) else { continue }
            programs[source].heirs.insert(process.key)
        }
        return running
    }

    /// Takes processes that are about to end out of the state, so that they can do it quickly, and out of the books.
    func letGo(_ keys: Set<ProcessKey>) {
        guard programs.contains(where: { !$0.known.isDisjoint(with: keys) }) else { return }
        // What they started must be known before the link to it is gone.
        _ = takeStock()
        for index in programs.indices {
            for key in programs[index].known.intersection(keys) where isRunning(key) {
                _ = calls.setBackground(false, of: key.pid)
            }
            programs[index].processes.subtract(keys)
            programs[index].heirs.subtract(keys)
        }
        release(where: \.processes.isEmpty)
        settle()
    }

    // MARK: Bookkeeping

    /// After a change: the record and `slowed` say what is slowed down now. The record goes when the books are empty.
    private func settle() {
        programs.removeAll(where: \.known.isEmpty)
        if programs.isEmpty {
            began = nil
            file.remove()
        } else {
            _ = save()
        }
        publish()
    }

    private func save() -> Bool {
        guard let began, let bootSession = calls.bootSession() else { return false }
        return file.save(SlowRecord(bootSession: bootSession, began: began, programs: programs.map { program in
            let slowed = program.slowed
            return SlowRecord.Program(id: slowed.id, name: slowed.name, reason: slowed.reason, since: slowed.since,
                                      sinceTime: program.since, processes: program.processes.sorted { $0.start < $1.start })
        }))
    }

    private func publish() {
        let current = programs.filter { !$0.isRestored }.map(\.slowed)
        if current != slowed { slowed = current }
    }
}
