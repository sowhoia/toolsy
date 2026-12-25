import Observation

/// What the Optimise page suggests, renewed with each sample of the processes while the page is on screen.
@Observable
final class AdviceModel {
    /// The most pressing first; changes only when there is something else to say.
    private(set) var advice: [Advice] = []

    @ObservationIgnored private var advisor = Advisor()
    @ObservationIgnored private let processes: ProcessMonitor
    @ObservationIgnored private let memoryOptimizer: MemoryOptimizer
    @ObservationIgnored private let processControl: ProcessControl
    @ObservationIgnored private let overload: OverloadGuard
    @ObservationIgnored private let activity: AppActivity

    init(processes: ProcessMonitor, memoryOptimizer: MemoryOptimizer, processControl: ProcessControl, overload: OverloadGuard,
         activity: AppActivity) {
        self.processes = processes
        self.memoryOptimizer = memoryOptimizer
        self.processControl = processControl
        self.overload = overload
        self.activity = activity
    }

    /// For each new sample. `system` has to show the processor, memory and storage meanwhile.
    func update(from system: SystemMonitor) {
        let reading = Advisor.Reading(
            groups: processes.groups, cpu: system.cpu, memory: system.memory, isReclaimingMemory: memoryOptimizer.isReclaiming,
            storage: system.storage, activity: activity, slowed: processControl.slowed,
            neverSlowDown: Set(overload.protected.map(\.id))
        )
        let new = advisor.advice(on: reading)
        if new != advice { advice = new }
    }
}
