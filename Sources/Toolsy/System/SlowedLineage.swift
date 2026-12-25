import Darwin

/// Tells from which slowed program a process has its background state. A process inherits the state from the one that starts
/// it and keeps it whatever happens to that one, so restoring a program means finding all it started. Pure.
nonisolated struct SlowedLineage {
    /// A slowed program as far as this is concerned.
    struct Program {
        /// When it was slowed down. Nothing that started earlier can have inherited from it.
        var since: UInt64
        /// Its processes, those that have ended included: a process group and responsibility still lead to them.
        var processes: Set<ProcessKey>
    }

    private let programs: [Program]
    private let running: [pid_t: LiveProcess]
    private var indexByKey: [ProcessKey: Int] = [:]
    private var indexByPID: [pid_t: Int] = [:]

    init(_ programs: [Program], running: [pid_t: LiveProcess]) {
        self.programs = programs
        self.running = running
        for (index, program) in programs.enumerated() {
            for key in program.processes {
                indexByKey[key] = index
                // A pid that is another process's by now leads nowhere.
                if running[key.pid].map({ $0.key == key }) ?? true { indexByPID[key.pid] = index }
            }
        }
    }

    /// The index of the program that `process` has the state from: the one it is a process of, or an ancestor is. `responsible`
    /// looks up the process macOS holds responsible for another. Nil when nothing leads to any.
    func source(of process: LiveProcess, responsible: (pid_t) -> pid_t?) -> Int? {
        indexByKey[process.key] ?? ancestor(of: process, responsible: responsible)
    }

    /// The nearest of its ancestors decides: what a slowed program started may have been slowed down in its own right. Where
    /// one between them has ended, launchd is the parent; the job it belongs to and the process responsible for it still tell.
    private func ancestor(of process: LiveProcess, responsible: (pid_t) -> pid_t?) -> Int? {
        var top = process
        // Bounded, as pids reused while they were read could form a ring.
        for _ in 0..<64 {
            guard top.facts.parent > 1, let parent = running[top.facts.parent] else { break }
            if let index = indexByKey[parent.key] { return inherited(process, from: index) }
            top = parent
        }
        let index = indexByPID[process.facts.processGroup] ?? indexByPID[top.facts.processGroup]
            ?? responsible(process.key.pid).flatMap { indexByPID[$0] }
        return index.flatMap { inherited(process, from: $0) }
    }

    private func inherited(_ process: LiveProcess, from index: Int) -> Int? {
        process.key.start >= programs[index].since ? index : nil
    }
}
