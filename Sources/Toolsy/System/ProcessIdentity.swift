import Darwin
import Foundation

/// What does not change while a process runs the same program, looked up once.
nonisolated struct ProcessIdentity: Sendable, Equatable {
    /// The executable's path, or the process name when the path cannot be read.
    let executable: String
    /// The app the executable is part of, by the path of its bundle.
    let bundle: String?
    /// For an XPC service, the process macOS holds responsible for it (the app it serves).
    let responsible: ProcessKey?
    /// A process of another user: root, a system daemon, another account.
    let isOfAnotherUser: Bool
    /// Toolsy, or started by it or from its data folder.
    let isToolsys: Bool
    /// What it is called outside an app.
    let program: ProgramName
    /// The kernel's short name of the process when this was looked up. Another one now means that it runs another program.
    let shortName: String
    let started: Date?
    /// Nil when that is not known.
    let isStartedByLaunchd: Bool?
    /// Looked up right after it started, when it may not have settled: a wrapper script goes on as the program it starts, and
    /// a program may still give itself a title.
    let isProvisional: Bool
    let role: ProcessRole
    /// The group of its own, before an XPC service is counted with its app.
    let kind: ProcessGroupReading.Kind

    init(executable: String, bundle: String? = nil, responsible: ProcessKey? = nil, isOfAnotherUser: Bool = false,
         isToolsys: Bool = false, program: ProgramName? = nil, shortName: String = "", started: Date? = nil,
         isStartedByLaunchd: Bool? = nil, isProvisional: Bool = false) {
        self.executable = executable
        self.bundle = bundle
        self.responsible = responsible
        self.isOfAnotherUser = isOfAnotherUser
        self.isToolsys = isToolsys
        self.program = program ?? ProgramName(name: ProcessGrouping.executableName(of: executable))
        self.shortName = shortName
        self.started = started
        self.isStartedByLaunchd = isStartedByLaunchd
        self.isProvisional = isProvisional
        role = ProcessRules.role(of: executable, isInApp: bundle != nil, isOfAnotherUser: isOfAnotherUser, isToolsys: isToolsys)
        kind = bundle.map { .bundle($0) } ?? .program(self.program, role: role)
    }

    /// The same process, known to have been started by Toolsy: a tool that a mod runs from inside an app is no part of the app.
    var startedByToolsy: ProcessIdentity {
        ProcessIdentity(executable: executable, responsible: responsible, isToolsys: true, program: program, shortName: shortName,
                        started: started, isStartedByLaunchd: isStartedByLaunchd, isProvisional: isProvisional)
    }

    /// Of a process of another user: what the kernel's table of processes and its path tell. Its arguments, and so the
    /// script of an interpreter, are told to that user alone.
    static func ofAnotherUser(executable: String, shortName: String, started: Date) -> ProcessIdentity {
        ProcessIdentity(
            executable: executable, isOfAnotherUser: true,
            program: ProgramNaming.name(executable: executable, arguments: { [] }, workingDirectory: { nil }).program,
            shortName: shortName, started: started
        )
    }
}

/// Looks up what the processes of a sample are, for those not known yet. This is the expensive part of a sample, some
/// microseconds per process, so it is done once for each.
nonisolated struct ProcessIdentification: Sendable {
    let toolsy: ToolsyPresence

    /// A process that is new, runs another program than before, or has settled since it was first looked at.
    struct Newcomer {
        /// Its place among the readings.
        var index: Int
        var facts: ProcessFacts
        /// What it was in the previous sample.
        var known: ProcessIdentity?
        var isSettled: Bool
    }

    /// Whether `known` still tells what a process is.
    static func isCurrent(_ known: ProcessIdentity, shortName: String, isSettled: Bool) -> Bool {
        known.shortName == shortName && !(known.isProvisional && isSettled)
    }

    /// Completes the identities of `newcomers`, of which `readings` hold no more than the executable. `executable` looks up
    /// that of another process.
    func identify(_ newcomers: [Newcomer], in readings: inout [ProcessReading], executable: (pid_t) -> String?) {
        guard !newcomers.isEmpty else { return }
        // By the pids of this sample, so that a reused pid cannot be mistaken for the process that was responsible.
        let indexByPID = Dictionary(readings.indices.map { (readings[$0].key.pid, $0) }, uniquingKeysWith: { first, _ in first })
        for newcomer in newcomers {
            let pid = readings[newcomer.index].key.pid, path = readings[newcomer.index].identity.executable
            readings[newcomer.index].identity = identity(of: newcomer, pid: pid, path: path, executable) { pid in
                indexByPID[pid].map { readings[$0].key }
            }
        }
        // Once all are known: what started a process may stand behind it in the list.
        for newcomer in newcomers where !readings[newcomer.index].identity.isToolsys {
            if descendsFromToolsy(readings[newcomer.index], among: readings, indexByPID) {
                readings[newcomer.index].identity = readings[newcomer.index].identity.startedByToolsy
            }
        }
    }

    private func identity(of newcomer: Newcomer, pid: pid_t, path: String, _ executable: (pid_t) -> String?,
                          keyOf: (pid_t) -> ProcessKey?) -> ProcessIdentity {
        let responsible = ProcessFacts.responsiblePID(for: pid)
        var app: String?
        var program: ProgramName?
        var script: String?
        switch ProcessRules.package(of: path, responsible: { responsible.flatMap(executable) }) {
        case .app(let bundle):
            app = bundle
        case .tool(let name):
            program = ProgramName(name: name)
        case nil:
            let named = ProgramNaming.name(executable: path, arguments: { ProcessArguments.read(of: pid) },
                                           workingDirectory: { ProcessFacts.workingDirectory(of: pid) })
            (program, script) = (named.program, named.script)
        }
        let isCopyOfToolsy = app.map(ToolsyPresence.isToolsy(bundle:)) ?? false
        let isToolsys = isCopyOfToolsy || newcomer.known?.isToolsys == true || pid == toolsy.pid
            || toolsy.holds(path) || script.map(toolsy.holds) == true
            // What started it has ended. macOS still knows on whose behalf it runs while that Toolsy does; after that a mod's
            // command can be told by where it works.
            || newcomer.facts.parent == 1
            && (responsible == toolsy.pid || ProcessFacts.workingDirectory(of: pid).map(toolsy.holds) == true)
        // What launchd starts answers for itself, so where the kernel does not tell, this does.
        let isStartedByLaunchd = newcomer.known?.isStartedByLaunchd ?? ProcessFacts.isStartedByLaunchd(pid)
            ?? (responsible == nil ? nil : false)
        return ProcessIdentity(
            executable: path, bundle: isToolsys && !isCopyOfToolsy ? nil : app,
            responsible: ProcessGrouping.isXPCService(path) ? responsible.flatMap(keyOf) : nil, isToolsys: isToolsys,
            program: program, shortName: newcomer.facts.shortName, started: newcomer.known?.started ?? ProcessFacts.started(pid),
            isStartedByLaunchd: isStartedByLaunchd, isProvisional: !newcomer.isSettled
        )
    }

    private func descendsFromToolsy(_ process: ProcessReading, among readings: [ProcessReading],
                                    _ indexByPID: [pid_t: Int]) -> Bool {
        var parent = process.parent
        // Bounded, as pids that were reused while they were read could form a ring.
        for _ in 0..<64 {
            guard parent > 1 else { return false }
            if parent == toolsy.pid { return true }
            if let index = indexByPID[parent] {
                if readings[index].identity.isToolsys { return true }
                parent = readings[index].parent
            } else if let facts = ProcessFacts(of: parent) {
                // Another user's, as `login` of root is between a terminal and its shell.
                parent = facts.parent
            } else {
                return false
            }
        }
        return false
    }
}
