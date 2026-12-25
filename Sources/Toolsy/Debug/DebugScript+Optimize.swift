#if DEBUG
import Foundation

/// What a script puts in place of the truth on the Optimise page, as a debug run cannot wait for a hot Mac, a full disk or
/// apps nobody has used for hours.
@MainActor
enum OptimizeStage {
    static var condition: MacCondition?
    static var waiting = 0.0
    /// The advice for the programs of a sample.
    static var advice: (([ProcessGroup]) -> [Advice])?
}

extension DebugScript.Runner {
    /// Sets the Optimise page: how the Mac is said to be doing, the advice, what is slowed down and what must not be, and what
    /// quitting apps came to. `menu` chooses the item of the menu bar icon's menu at an index.
    func optimize(_ arguments: [String]) async throws {
        let usage = ScriptError("optimize condition|advice|slow|protect|scan|quit|menu")
        guard let command = arguments.first else { throw usage }
        let values = Array(arguments.dropFirst())
        switch command {
        case "condition":
            guard let name = values.first else { throw usage }
            OptimizeStage.condition = name == "real" ? nil : try condition(name)
            OptimizeStage.waiting = name == "overloaded" ? 5.1 : 0
        case "advice":
            guard !values.isEmpty else { throw usage }
            OptimizeStage.advice = values == ["real"] ? nil : try advice(values.filter { $0 != "none" })
        case "slow":
            guard let count = values.first.flatMap({ Int($0) }) else { throw usage }
            for group in subjects().prefix(count) {
                app.processControl.slowDown(group, because: values.last == "overload" ? .overload : .user)
            }
            say("SLOWED \(app.processControl.slowed.count)")
        case "protect":
            guard let count = values.first.flatMap({ Int($0) }) else { throw usage }
            for group in subjects().prefix(count) { app.overload.protect(group.id, name: group.name) }
        case "quit":
            let open = subjects().prefix(values.last == "still-open" ? 2 : 0).map(\.name)
            let before = 14 * Self.gigabyte, fall = values.first == "freed" ? 2 * Self.gigabyte + Self.gigabyte / 5 : 0
            AppQuitting.shared.show(.init(quit: values == ["still-open"] ? [] : ["A"], stillOpen: open, usedBefore: before,
                                          usedAfter: before - fall))
        case "menu":
            guard let index = values.first.flatMap({ Int($0) }) else { throw usage }
            app.makeMenu().performActionForItem(at: index)
        case "scan":
            app.cleanUp.scan()
            try await waitFor("the end of the scan", timeout: 30) { !app.cleanUp.isBusy }
        default:
            throw usage
        }
        try await Task.sleep(for: .milliseconds(500))
    }

    private static let gigabyte: UInt64 = 1 << 30
    private static let littleSpace = StorageReading(volumeName: "", total: 494_380_000_000, available: 18_300_000_000)
    private static let hardlyAnySpace = StorageReading(volumeName: "", total: 494_380_000_000, available: 6_200_000_000)

    private func condition(_ name: String) throws -> MacCondition {
        switch name {
        case "smooth": .smooth(free: 212_400_000_000)
        case "busy": .busy
        case "overloaded": .overloaded(times: 6.1)
        case "hot": .hot
        case "memory": .memoryShort(swapped: 5 * Self.gigabyte + Self.gigabyte / 3)
        case "pressure": .memoryShort(swapped: nil)
        case "disk": .diskNearlyFull(Self.littleSpace)
        case "disk-full": .diskNearlyFull(Self.hardlyAnySpace)
        default: throw ScriptError("no condition \(name)")
        }
    }

    /// The programs of the last sample that Toolsy may act on, the largest first. What is done to them is only pretended, so
    /// those in `Programs` beside the scratch data, which are really slowed down and ended (`SimulatedProcessCalls`), are not
    /// among them: they may be somebody else's. A script gets its own by the beginning of their names, and no others then.
    private func subjects(named prefix: String? = nil) -> [ProcessGroup] {
        app.processes.groups.filter { group in
            let isTestProgram = group.members.contains { $0.executable.contains("/Programs/") }
            return group.role.isControllable && group.memory != nil && !app.processControl.isInFront(group)
                && (prefix.map { isTestProgram && group.name.hasPrefix($0) } ?? !isTestProgram)
        }.sorted { ($0.memory ?? 0) > ($1.memory ?? 0) }
    }

    private typealias Maker = ([ProcessGroup.ID: ProcessGroup]) -> Advice

    /// Advice about the programs that run now: those picked here stay the same from sample to sample, with their numbers.
    private func advice(_ kinds: [String]) throws -> ([ProcessGroup]) -> [Advice] {
        let makers = try kinds.map { word in
            let parts = word.split(separator: ":", maxSplits: 1).map(String.init)
            return try maker(parts[0], for: subjects(named: parts.count > 1 ? parts[1] : nil))
        }
        return { groups in
            let byID = Dictionary(groups.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            return makers.map { $0(byID) }
        }
    }

    private func maker(_ kind: String, for programs: [ProcessGroup], at now: Date = .now) throws -> Maker {
        let apps = programs.filter { $0.canQuit && $0.role == .app }.map(\.id)
        guard let busiest = programs.prefix(5).max(by: { $0.cpu < $1.cpu }) else {
            throw ScriptError("no program for \(kind) in the last sample; only a page that shows processes takes some")
        }
        switch kind {
        case "disk":
            return { _ in Advice(id: "disk", severity: .notice, kind: .diskNearlyFull(Self.littleSpace)) }
        case "disk-full":
            return { _ in Advice(id: "disk", severity: .serious, kind: .diskNearlyFull(Self.hardlyAnySpace)) }
        case "memory":
            let memory = MemoryReading(used: 15 * Self.gigabyte, total: 16 * Self.gigabyte, app: 0, wired: 0, compressed: 0,
                                       cachedFiles: 0, free: 0, swapUsed: 5 * Self.gigabyte, pressure: .warning)
            return { groups in
                Advice(id: "memory", severity: .warning,
                       kind: .memoryShort(memory, largest: programs.prefix(3).compactMap { groups[$0.id] }))
            }
        case "busy":
            return { groups in
                Advice(id: "busy:\(busiest.id)", severity: .warning,
                       kind: .busyInBackground(groups[busiest.id] ?? busiest, cpu: 423))
            }
        case "idle", "idle-one":
            return { groups in
                let idle = apps.prefix(kind == "idle" ? 5 : 1).compactMap { groups[$0] }.enumerated().map { place, group in
                    let since = now - TimeInterval((place + 2) * 9_000)
                    return Advice.IdleApp(group: group, lastUse: place == 1 ? .sinceWatching(since) : .until(since))
                }
                return Advice(id: "idle", severity: .notice, kind: .idleApps(idle))
            }
        case "left-running":
            return { groups in
                let left = programs.filter { $0.role == .program }.prefix(3).compactMap { groups[$0.id] }
                    .map { Advice.LeftRunning(group: $0, members: Array($0.members.prefix(2))) }
                return Advice(id: "left-running", severity: .notice, kind: .leftRunning(left))
            }
        case "crowd":
            return { _ in Self.crowd(at: now) }
        default:
            throw ScriptError("no advice \(kind)")
        }
    }

    /// 300 processes that do not exist, with names no row has room for.
    private static func crowd(at now: Date) -> Advice {
        let programs = (1...30).map { number in
            let members = (1...10).map { place in
                // No process has a pid this high, so none can be ended by mistake.
                ProcessMember(key: ProcessKey(pid: pid_t(200_000 + number * 100 + place), start: UInt64(place)),
                              executable: "", parent: 1, started: now - TimeInterval(number * place * 4_000),
                              memory: UInt64(place) * 1_234_567_890, cpu: 0, isLeftRunning: true)
            }
            let name = "language-server-with-quite-a-long-name-\(number)"
            return Advice.LeftRunning(
                group: ProcessGroup(id: name, name: name, icon: nil, memory: 0, cpu: 0, processCount: members.count,
                                    canQuit: false, applicationPID: nil, role: .program, members: members),
                members: members
            )
        }
        return Advice(id: "left-running", severity: .notice, kind: .leftRunning(programs))
    }
}
#endif
