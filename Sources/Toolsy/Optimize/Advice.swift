import Foundation

/// A suggestion on the Optimise page: something that would help this Mac now, with what its card shows and its one action
/// needs. It has no text: the page words it.
struct Advice: Identifiable, Equatable {
    enum Severity: Int, Comparable {
        /// Worth a word.
        case notice
        /// The Mac is worse off for it already.
        case warning
        /// Work may be lost or come to a halt.
        case serious

        static func < (lhs: Severity, rhs: Severity) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    /// An app that has not been in front for a long time.
    struct IdleApp: Identifiable, Equatable {
        var group: ProcessGroup
        /// Tells “not used for 3 hours” from “not used since Toolsy started”.
        var lastUse: AppActivity.LastUse

        var id: ProcessGroup.ID { group.id }
    }

    /// Processes of a program that whoever started them has left behind.
    struct LeftRunning: Identifiable, Equatable {
        var group: ProcessGroup
        /// Those of its processes, which need not be all of them.
        var members: [ProcessMember]

        var id: ProcessGroup.ID { group.id }
        var memory: UInt64 { members.reduce(0) { $0 + ($1.memory ?? 0) } }
        /// 100 = one core.
        var cpu: Double { members.reduce(0) { $0 + $1.cpu } }
    }

    enum Kind: Equatable {
        /// Action: clean up.
        case diskNearlyFull(StorageReading)
        /// Apps want more memory than the Mac has: `largest` hold the most of it, apart from those that the suggestions beside
        /// it offer to end.
        /// Freeing up memory helps little then. Action: look at the processes by memory.
        case memoryShort(MemoryReading, largest: [ProcessGroup])
        /// `cpu` is its average over the last samples, 100 = one core, without processes that `leftRunning` names. Action:
        /// slow down.
        case busyInBackground(ProcessGroup, cpu: Double)
        /// Action: review and stop.
        case leftRunning([LeftRunning])
        /// Action: quit them.
        case idleApps([IdleApp])
        /// Action: full speed.
        case slowedDown([SlowedProgram])
    }

    /// The same suggestion has the same id from sample to sample.
    let id: String
    var severity: Severity
    var kind: Kind
}

/// Turns samples of the Mac into advice: at most four suggestions, the most pressing first, and none at all when there is
/// nothing worth doing. It remembers the last samples and what it has said, so that nothing comes and goes with every sample.
struct Advisor {
    /// The Mac at one moment. What rests on a reading that is missing is not said.
    struct Reading {
        var time: Date
        var groups: [ProcessGroup]
        var cpu: CPULoad?
        var memory: MemoryReading?
        /// Toolsy holds the memory pressure up itself (`MemoryOptimizer.isReclaiming`), so it says nothing.
        var isReclaimingMemory = false
        var storage: StorageReading?
        var thermalState = ProcessInfo.ThermalState.nominal
        var lastUse: [ProcessGroup.ID: AppActivity.LastUse] = [:]
        /// Since when the user has been at the Mac: what lay idle overnight has not been idle for ten hours of theirs.
        var presentSince: Date?
        var assertions: PowerAssertions?
        var slowed: [SlowedProgram] = []
        var neverSlowDown: Set<ProcessGroup.ID> = []
        /// Whether other programs' connections run through this one (`ConnectionCarrier`), which the user would lose. It takes
        /// a look at the files its processes have open, so it is asked last.
        var carriesConnections: (ProcessGroup) -> Bool = { _ in false }
    }

    // MARK: Limits

    static let mostSuggestions = 4
    /// More is a list, and the CPU details have it.
    static let mostBusyPrograms = 2

    /// What makes an app idle and worth quitting. A gigabyte is an eighth of a small Mac's memory and nothing to a large one,
    /// so memory counts by its share.
    private struct IdleLimits {
        var time: TimeInterval
        /// An app that holds less is not worth starting again later.
        var app: Double
        /// What the idle apps must hold together to be worth a word.
        var together: Double

        /// Longer than a meeting or a film: an app the user comes back to within that time is one they work with. Of 16 GB,
        /// 256 MB for an app and 2 GB for all.
        static let usual = IdleLimits(time: 2 * 60 * 60, app: 1.0 / 64, together: 1.0 / 8)
        /// Every app that is only open costs the others time now: 128 MB and 512 MB of 16 GB.
        static let underPressure = IdleLimits(time: 30 * 60, app: 1.0 / 128, together: 1.0 / 32)
    }

    /// An app using this much of a core (100) is doing something, whether or not the user looks at it.
    static let workingHard = 20.0
    /// A core or more in the background is work the user may not know of; less is what apps do.
    static let busy = 100.0
    /// The Mac is as good as full: what a busy program uses, others wait for.
    static let fullLoad = 0.9
    /// Half a core for nothing is worth a word even where memory is no matter: it heats the Mac and drains its battery.
    static let leftRunningCPU = 50.0
    /// Or this share of the memory. What is left running serves nobody, so less of it will do than of idle apps: 512 MB of
    /// 16 GB.
    static let leftRunningMemory = 1.0 / 32
    /// Whatever was started this recently may well be meant to run on its own.
    static let leftRunningFor: TimeInterval = 30 * 60
    /// macOS puts away a gigabyte or two at any time. With a quarter as much on the disk as the Mac has memory, apps want
    /// more than there is.
    static let muchSwap = 1.0 / 4
    /// The pressure goes up and down by the second when memory is short; it counts until it has been normal for this long.
    static let pressureLinger: TimeInterval = 30
    /// Pressure this soon after Toolsy's own reclaim may still be its own: the reading can be a moment old.
    static let reclaimLinger: TimeInterval = 5
    /// What has been said holds until the number has come this much further back than it took to say it.
    static let slack = 0.8

    /// Less free space than this is little: a tenth of the disk as a rule, but 20 GB on a small one, which an update of macOS
    /// takes, and no more than 100 GB on a large one, which nobody fills overnight.
    static func littleSpace(on disk: StorageReading) -> Int64 {
        min(max(disk.total / 10, 20_000_000_000), 100_000_000_000)
    }

    // MARK: Memory of earlier samples

    /// The last samples of a number that jumps about. It counts as high once all of them are, and until none is.
    private struct Recent {
        /// Ten seconds at the pace of `ProcessMonitor`.
        static let count = 4
        private var values: [Double] = []

        var average: Double { values.reduce(0, +) / Double(max(values.count, 1)) }

        mutating func add(_ value: Double) {
            values = values.suffix(Self.count - 1) + [value]
        }

        func isHigh(_ limit: Double, wasHigh: Bool) -> Bool {
            wasHigh ? values.contains { $0 >= limit } : values.count == Self.count && values.allSatisfy { $0 >= limit }
        }
    }

    /// Samples further apart than this do not belong together: the page was closed meanwhile.
    private static let longestGap: TimeInterval = 15

    private var lastSample: Date?
    /// CPU use while in the background, by group, without the processes that stopping what was left running would end.
    private var usage: [ProcessGroup.ID: Recent] = [:]
    /// CPU use of an app in the background together with all that it has started, such as what runs in the terminal of an
    /// editor: another program in the list, but one that ends with the app.
    private var work: [ProcessGroup.ID: Recent] = [:]
    private var leftRunningUsage = Recent()
    private var load = Recent()
    private var isFull = false
    private var lastPressure: Date?
    private var lastReclaim: Date?
    /// What was said last time.
    private var said: [Advice] = []

    // MARK: Advice

    /// The suggestions for a new sample. To be called for each one while the page is on screen.
    mutating func advice(on reading: Reading) -> [Advice] {
        if let lastSample, !(0...Self.longestGap).contains(reading.time.timeIntervalSince(lastSample)) { self = Advisor() }
        lastSample = reading.time

        // A program is offered one action, the one that helps most: stopping what nobody needs rather than slowing it down,
        // quitting an idle app rather than looking at it among the largest. What the user has slowed down they have dealt with, but what
        // overload protection has may still be something nobody needs.
        let slowed = Set(reading.slowed.map(\.id)), dealtWith = Set(reading.slowed.filter { $0.reason == .user }.map(\.id))
        let isShort = notePressure(reading)
        let left = leftRunning(reading, except: dealtWith, isShort: isShort)
        let started = startedByApps(reading)
        noteLoad(reading, leftRunning: left, started: started)
        let idle = idleApps(reading, except: dealtWith.union(left?.names ?? []), started: started, isShort: isShort)
        let busy = busyPrograms(reading, except: slowed.union(reading.neverSlowDown))
        let memory = memoryShort(reading, isShort: isShort)
        let ranked = ([diskNearlyFull(reading), memory] + busy + [left, idle, slowedDown(reading)]).compactMap(\.self)
        // Sorting is stable: among equals the order above holds.
        var advice = Array(ranked.sorted { $0.severity > $1.severity }.prefix(Self.mostSuggestions))
        if let index = advice.firstIndex(where: { $0.id == memory?.id }) {
            // Only now is it certain which of the others the user gets to see.
            let toEnd = advice.filter { [left?.id, idle?.id].contains($0.id) }.flatMap(\.names)
            advice[index] = naming(largest: reading.groups.filter { !toEnd.contains($0.id) }, in: advice[index])
        }
        said = advice
        return said
    }

    /// The processes that the user's apps have started, and those these have, outside the app itself.
    private func startedByApps(_ reading: Reading) -> [ProcessGroup.ID: [ProcessMember]] {
        let children = Dictionary(grouping: reading.groups.flatMap(\.members), by: \.parent)
        var started: [ProcessGroup.ID: [ProcessMember]] = [:]
        for app in reading.groups where app.role == .app {
            var seen = Set(app.members.map(\.key.pid)), next = app.members
            while let member = next.popLast() {
                for child in children[member.key.pid] ?? [] where seen.insert(child.key.pid).inserted {
                    started[app.id, default: []].append(child)
                    next.append(child)
                }
            }
        }
        return started
    }

    /// Whether the apps are short of memory, or were a moment ago.
    private mutating func notePressure(_ reading: Reading) -> Bool {
        if reading.isReclaimingMemory { lastReclaim = reading.time }
        if let memory = reading.memory, memory.pressure != .normal, !isOwnPressure(at: reading.time) { lastPressure = reading.time }
        return lastPressure.map { reading.time.timeIntervalSince($0) < Self.pressureLinger } ?? false
    }

    private func isOwnPressure(at time: Date) -> Bool {
        lastReclaim.map { time.timeIntervalSince($0) < Self.reclaimLinger } ?? false
    }

    private mutating func noteLoad(_ reading: Reading, leftRunning: Advice?, started: [ProcessGroup.ID: [ProcessMember]]) {
        var stoppable: [ProcessGroup.ID: Double] = [:]
        if case .leftRunning(let programs) = leftRunning?.kind {
            stoppable = Dictionary(programs.map { ($0.id, $0.cpu) }, uniquingKeysWith: +)
        }
        var recent: [ProcessGroup.ID: Recent] = [:], recentWork: [ProcessGroup.ID: Recent] = [:]
        // What an app does in front is not background work, so leaving it starts the count anew.
        for group in reading.groups where reading.lastUse[group.id] != .now {
            recent[group.id] = usage[group.id] ?? Recent()
            recent[group.id]?.add(group.cpu - (stoppable[group.id] ?? 0))
            guard group.role == .app else { continue }
            recentWork[group.id] = work[group.id] ?? Recent()
            recentWork[group.id]?.add((started[group.id] ?? []).reduce(group.cpu) { $0 + $1.cpu })
        }
        usage = recent
        work = recentWork
        if let total = reading.cpu?.total {
            load.add(total)
            isFull = load.isHigh(Self.fullLoad, wasHigh: isFull)
        }
    }

    private func previous(_ id: String) -> Advice? {
        said.first { $0.id == id }
    }

    private func isPerceptible(_ use: PowerAssertions.Use) -> Bool {
        !use.isDisjoint(with: .perceptible)
    }

    private func diskNearlyFull(_ reading: Reading) -> Advice? {
        let id = "disk"
        guard let disk = reading.storage, disk.total > 0 else { return nil }
        let enough = Double(Self.littleSpace(on: disk)) / (previous(id) == nil ? 1 : Self.slack)
        guard Double(disk.available) < enough else { return nil }
        return Advice(id: id, severity: disk.available < MacAlert.lowFreeSpace ? .serious : .notice, kind: .diskNearlyFull(disk))
    }

    /// Without the largest programs: see `naming(largest:in:)`.
    private func memoryShort(_ reading: Reading, isShort: Bool) -> Advice? {
        let id = "memory", previous = previous(id)
        guard let memory = reading.memory else { return nil }
        let swap = Double(memory.total) * Self.muchSwap * (previous == nil ? 1 : Self.slack)
        guard isShort || Double(memory.swapUsed) >= swap else { return nil }
        let isCritical = memory.pressure == .critical && !isOwnPressure(at: reading.time)
        return Advice(id: id, severity: isCritical ? .serious : isShort ? .warning : .notice, kind: .memoryShort(memory, largest: []))
    }

    /// `advice` about short memory with those of `groups` that hold the most.
    private func naming(largest groups: [ProcessGroup], in advice: Advice) -> Advice {
        guard case .memoryShort(let memory, _) = advice.kind else { return advice }
        let candidates = groups.filter { $0.role.isControllable && $0.memory != nil }
        let named = previous(advice.id)?.names ?? []
        let largest = ProcessRow.members(of: Self.byMemory(candidates), count: 3, previous: named, by: .memory)
        return Advice(id: advice.id, severity: advice.severity,
                      kind: .memoryShort(memory, largest: ProcessRow.order(largest, previous: named, by: .memory)))
    }

    private func busyPrograms(_ reading: Reading, except others: Set<ProcessGroup.ID>) -> [Advice] {
        guard let assertions = reading.assertions else { return [] }
        let isPressing = isFull || [.serious, .critical].contains(reading.thermalState)
        let busy = reading.groups.compactMap { group -> (advice: Advice, place: Int, cpu: Double)? in
            let id = "busy:\(group.id)", place = said.firstIndex { $0.id == id }
            guard group.role.isControllable, !others.contains(group.id), let recent = usage[group.id],
                  recent.isHigh(Self.busy, wasHigh: place != nil), !isPerceptible(assertions.use(of: group)),
                  !reading.carriesConnections(group) else { return nil }
            let kind = Advice.Kind.busyInBackground(group, cpu: recent.average)
            return (Advice(id: id, severity: isPressing ? .warning : .notice, kind: kind), place ?? .max, recent.average)
        }
        // The busiest first, but those already there keep their places, however the numbers change.
        return busy.sorted { ($0.place, $1.cpu, $0.advice.id) < ($1.place, $0.cpu, $1.advice.id) }
            .prefix(Self.mostBusyPrograms).map(\.advice)
    }

    private mutating func leftRunning(_ reading: Reading, except others: Set<ProcessGroup.ID>, isShort: Bool) -> Advice? {
        let id = "left-running", previous = previous(id)
        guard let memory = reading.memory, let assertions = reading.assertions else { return nil }
        let programs = reading.groups.compactMap { group -> Advice.LeftRunning? in
            guard group.role.isControllable, !others.contains(group.id) else { return nil }
            let members = group.members.filter { member in
                guard member.isLeftRunning, let started = member.started else { return false }
                return reading.time.timeIntervalSince(started) >= Self.leftRunningFor
                    // A player whose terminal is closed is not forgotten: the user hears it.
                    && !isPerceptible(assertions.uses[member.key.pid] ?? [])
            }
            return members.isEmpty ? nil : Advice.LeftRunning(group: group, members: members)
        }
        leftRunningUsage.add(programs.reduce(0) { $0 + $1.cpu })
        let held = programs.reduce(0) { $0 + Double($1.memory) }
        // Once there it stays until the last one is gone: the user may be going through them.
        guard !programs.isEmpty, previous != nil || held >= Double(memory.total) * Self.leftRunningMemory
                || leftRunningUsage.isHigh(Self.leftRunningCPU, wasHigh: false) else { return nil }
        return Advice(id: id, severity: isShort ? .warning : .notice,
                      kind: .leftRunning(Self.ordered(programs, previous: previous?.names) { $0.group }))
    }

    private func idleApps(_ reading: Reading, except others: Set<ProcessGroup.ID>, started: [ProcessGroup.ID: [ProcessMember]],
                          isShort: Bool) -> Advice? {
        let id = "idle", previous = previous(id)
        guard let memory = reading.memory, let assertions = reading.assertions,
              let presentSince = reading.presentSince else { return nil }
        let total = Double(memory.total)
        let apps = reading.groups.compactMap { group -> Advice.IdleApp? in
            guard group.canQuit, group.role == .app, !others.contains(group.id),
                  let lastUse = reading.lastUse[group.id], let idleSince = lastUse.idleSince,
                  // One that plays, or keeps the Mac awake for a download or an export, is at work.
                  // So is one whose terminal runs something that does.
                  assertions.use(of: group).isEmpty,
                  started[group.id]?.contains(where: { !(assertions.uses[$0.key.pid] ?? []).isEmpty }) != true else { return nil }
            let wasNamed = previous?.names.contains(group.id) ?? false
            // What was named under pressure stays when that is over: quitting the first of them may have ended it.
            let limits: IdleLimits = isShort || wasNamed ? .underPressure : .usual
            guard reading.time.timeIntervalSince(max(idleSince, presentSince)) >= limits.time,
                  Double(group.memory ?? 0) >= total * limits.app * (wasNamed ? Self.slack : 1),
                  work[group.id]?.isHigh(Self.workingHard, wasHigh: !wasNamed) != true,
                  !reading.carriesConnections(group) else { return nil }
            return Advice.IdleApp(group: group, lastUse: lastUse)
        }
        let limits: IdleLimits = isShort ? .underPressure : .usual
        // Once there it stays until the last one is gone: the user may be going through them.
        guard !apps.isEmpty,
              previous != nil || apps.reduce(0, { $0 + Double($1.group.memory ?? 0) }) >= total * limits.together
        else { return nil }
        return Advice(id: id, severity: isShort ? .warning : .notice,
                      kind: .idleApps(Self.ordered(apps, previous: previous?.names) { $0.group }))
    }

    private func slowedDown(_ reading: Reading) -> Advice? {
        reading.slowed.isEmpty ? nil : Advice(id: "slowed", severity: .notice, kind: .slowedDown(reading.slowed))
    }

    // MARK: Order

    private static func byMemory(_ groups: [ProcessGroup]) -> [ProcessGroup] {
        groups.sorted { ($1.memory ?? 0, $0.name) < ($0.memory ?? 0, $1.name) }
    }

    /// By memory, the most first; what was named before keeps its place until another has noticeably more.
    private static func ordered<Item: Identifiable>(_ items: [Item], previous: [ProcessGroup.ID]?,
                                                    group: (Item) -> ProcessGroup) -> [Item] where Item.ID == ProcessGroup.ID {
        let byID = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return ProcessRow.order(byMemory(items.map(group)), previous: previous ?? [], by: .memory).compactMap { byID[$0.id] }
    }
}

private extension Advice {
    /// The programs it names, in their order.
    var names: [ProcessGroup.ID] {
        switch kind {
        case .diskNearlyFull: []
        case .memoryShort(_, let largest): largest.map(\.id)
        case .busyInBackground(let group, _): [group.id]
        case .leftRunning(let programs): programs.map(\.id)
        case .idleApps(let apps): apps.map(\.id)
        case .slowedDown(let programs): programs.map(\.id)
        }
    }
}

extension Advisor.Reading {
    /// A sample as the page has it: the groups of `ProcessMonitor`, the readings of `SystemMonitor`, and what the programs are
    /// used for, read now.
    init(groups: [ProcessGroup], cpu: CPULoad?, memory: MemoryReading?, isReclaimingMemory: Bool, storage: StorageReading?,
         activity: AppActivity, slowed: [SlowedProgram], neverSlowDown: Set<ProcessGroup.ID>) {
        self.init(time: .now, groups: groups, cpu: cpu, memory: memory, isReclaimingMemory: isReclaimingMemory, storage: storage,
                  thermalState: ProcessInfo.processInfo.thermalState,
                  lastUse: Dictionary(groups.compactMap { group in activity.lastUse(of: group).map { (group.id, $0) } },
                                      uniquingKeysWith: { first, _ in first }),
                  presentSince: activity.presentSince, assertions: PowerAssertions.read(), slowed: slowed,
                  neverSlowDown: neverSlowDown,
                  carriesConnections: { ConnectionCarrier.isAmong($0.members, proxyPorts: ConnectionCarrier.proxyPorts()) })
    }
}
