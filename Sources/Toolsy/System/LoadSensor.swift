import Darwin
import Foundation
import os
import ToolsyShared

private let logger = Logger(subsystem: ToolsyPaths.bundleIdentifier, category: "overload")

/// The user's programs at one check: as the policy weighs them, and as they are slowed down.
struct LoadSample {
    var programs: [OverloadPolicy.Program]
    var groups: [ProcessGroup]
}

/// What overload protection reads of the Mac, so that tests can make it up. Everything is measured since the previous
/// call; with `startingOver` a call forgets that one, only records where to measure from, and gives nil.
protocol LoadSensing: AnyObject {
    func vitals(startingOver: Bool) -> OverloadPolicy.Vitals?
    /// Nil also when it cannot be told what may be slowed down.
    func sample(startingOver: Bool) async -> LoadSample?
}

/// The Mac's own readings. The vitals take a few system calls; a sample goes through all the user's processes, off the main
/// thread, and is asked for only during an overload.
final class SystemLoadSensor: LoadSensing {
    private let processors = CPUSampler()
    private let processes: ProcessSampler
    private let demand = DemandSampler()
    private let describe: ([ProcessGroupReading]) -> [ProcessGroup]
    private let lastUse: (ProcessGroup) -> AppActivity.LastUse?

    /// `describe` is `ProcessMonitor`'s, `lastUse` that of `AppActivity`.
    init(toolsy: ToolsyPresence = ToolsyPresence(), describe: @escaping ([ProcessGroupReading]) -> [ProcessGroup],
         lastUse: @escaping (ProcessGroup) -> AppActivity.LastUse?) {
        processes = ProcessSampler(toolsy: toolsy)
        self.describe = describe
        self.lastUse = lastUse
    }

    func vitals(startingOver: Bool) -> OverloadPolicy.Vitals? {
        if startingOver { processors.reset() }
        var load = 0.0
        guard let busy = processors.sample()?.total, getloadavg(&load, 1) == 1 else { return nil }
        return OverloadPolicy.Vitals(busy: busy, load: load)
    }

    func sample(startingOver: Bool) async -> LoadSample? {
        async let sampled = processes.sample(startingOver: startingOver, includingOtherUsers: false)
        async let measured = demand.sample(startingOver: startingOver)
        guard let readings = await sampled, let demands = await measured else { return nil }
        // Who plays and who keeps the display on must be known before anything is slowed down.
        guard let assertions = PowerAssertions.read() else {
            logger.error("cannot read what the programs assert; nothing is slowed down")
            return nil
        }
        let groups = describe(readings)
        let proxyPorts = ConnectionCarrier.proxyPorts()
        let programs = groups.map { group in
            OverloadPolicy.Program(group, demands: demands, use: assertions.use(of: group), lastUse: lastUse(group),
                                   proxyPorts: proxyPorts)
        }
        return LoadSample(programs: programs, groups: groups)
    }
}

extension OverloadPolicy.Program {
    /// What the processes of `group` got and wanted, those that give way by themselves apart from the others, and what the
    /// program is used for. `proxyPorts` are those of `ConnectionCarrier`.
    init(_ group: ProcessGroup, demands: [ProcessKey: ProcessDemand], use: PowerAssertions.Use, lastUse: AppActivity.LastUse?,
         proxyPorts: Set<Int>) {
        self.init(id: group.id, role: group.role, processes: Set(group.members.map(\.key)), use: use, lastUse: lastUse)
        for demand in group.members.compactMap({ demands[$0.key] }) {
            if demand.yields {
                yielding += demand.threads
            } else {
                cpu += demand.cpu
                wanted += demand.threads
            }
        }
        // Asked only where it can matter: the policy slows down nothing that wants less than a core.
        carriesConnections = role.isControllable && wanted >= 1
            && ConnectionCarrier.isAmong(group.members, proxyPorts: proxyPorts)
    }
}
