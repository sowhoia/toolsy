import Darwin
import Foundation
import Observation

/// How the Mac is doing, renewed with each reading while a page says it: the dashboard and the Optimise page share one. It
/// begins anew each time the panel opens, for what was true at an earlier opening has nothing to say about now; its words
/// stay until the first reading, as the last readings themselves do.
@Observable
final class MacConditionModel {
    /// Nil until the first reading.
    private(set) var condition: MacCondition?
    /// How much work waits for a core, per core; nil until the first reading.
    private(set) var waiting: Double?

    /// How many readings of the processor, one a second, count as now.
    static let recentReadings = 10

    @ObservationIgnored private var rule: MacConditionRule
    @ObservationIgnored private let cores: Int
    @ObservationIgnored private let readLoad: () -> Double?

    init(cores: Int = ProcessInfo.processInfo.activeProcessorCount,
         readLoad: @escaping () -> Double? = MacConditionModel.loadAverage) {
        rule = MacConditionRule(cores: cores)
        self.cores = cores
        self.readLoad = readLoad
    }

    func restart() {
        rule = MacConditionRule(cores: cores)
    }

    /// For each new reading. `system` has to show the processor, memory and storage meanwhile.
    func update(from system: SystemMonitor, isReclaimingMemory: Bool, at time: Date = .now) {
        #if DEBUG
        if let staged = OptimizeStage.condition {
            (condition, waiting) = (staged, OptimizeStage.waiting)
            return
        }
        #endif
        // The last readings are kept while the panel is closed, but not this history: it begins with the first one of now.
        let shares = system.cpuHistory.values.suffix(Self.recentReadings)
        guard !shares.isEmpty, let memory = system.memory, let load = readLoad() else { return }
        let new = rule.step(MacConditionRule.Reading(
            time: time, busy: shares.reduce(0, +) / Double(shares.count) / 100, load: load, thermalState: system.thermalState,
            memory: memory, isReclaimingMemory: isReclaimingMemory, storage: system.storage
        ))
        if new != condition { condition = new }
        if rule.waiting != waiting { waiting = rule.waiting }
    }

    /// The 1-minute load average; nil when macOS does not tell it.
    nonisolated static func loadAverage() -> Double? {
        var load = 0.0
        return getloadavg(&load, 1) == 1 ? load : nil
    }
}
