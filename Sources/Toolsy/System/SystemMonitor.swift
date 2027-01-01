import Foundation
import Observation

/// A reading of the Mac the dashboard can show. Each is the subject of one built-in widget.
nonisolated enum SystemMetric: String, CaseIterable, Sendable {
    case cpu, memory, battery, network, storage, gpu, disk
}

/// Values collected off the main actor during a single baseline or tick pass.
nonisolated struct SystemSnapshot: Sendable {
    let sampledAt = Date()
    var cpu: CPULoad?
    var networkRates: (download: Double, upload: Double)?
    var gpu: GPUReading?
    var disk: DiskActivity?
    /// `.some(reading)` when sampled (even if nil); `nil` when not sampled on this pass.
    var memory: MemoryReading??
    var battery: BatteryReading??
    var interface: NetworkInterface??
}

/// Owns all low-level system samplers and runs every sysctl, Mach, IOKit and configd call off the main actor.
actor SystemSamplerEngine {
    private let cpuSampler = CPUSampler()
    private let networkSampler = NetworkSampler()
    private let diskSampler = DiskActivitySampler()
    private let batteryReader: BatteryReader?
    private let gpuReader: GPUReader?
    private var baselined: Set<SystemMetric> = []
    private var generation: UInt64 = 0
    private var startedGeneration: UInt64 = 0

    init(batteryReader: sending BatteryReader?, gpuReader: sending GPUReader?) {
        self.batteryReader = batteryReader
        self.gpuReader = gpuReader
    }

    /// Resets and baselines rate metrics in `metrics`, and immediately reads non-rate metrics.
    func begin(metrics: Set<SystemMetric>, generation: UInt64, resetAll: Bool) -> SystemSnapshot {
        if generation < self.generation {
            return SystemSnapshot()
        }
        self.generation = generation
        let isNewGeneration = generation > startedGeneration
        if isNewGeneration {
            startedGeneration = generation
            cpuSampler.reset()
            networkSampler.reset()
            diskSampler.reset()
            baselined.removeAll()
        }
        var snapshot = SystemSnapshot()
        for metric in metrics {
            if resetAll && !isNewGeneration && baselined.contains(metric) {
                continue
            }
            switch metric {
            case .cpu:
                cpuSampler.reset()
                _ = cpuSampler.sample()
                baselined.insert(.cpu)
            case .network:
                networkSampler.reset()
                _ = networkSampler.sample()
                baselined.insert(.network)
                snapshot.interface = .some(networkSampler.primaryInterface())
            case .disk:
                diskSampler.reset()
                _ = diskSampler.sample()
                baselined.insert(.disk)
            case .gpu:
                snapshot.gpu = gpuReader?.read()
            case .memory:
                snapshot.memory = .some(MemoryReading.read())
            case .battery:
                snapshot.battery = .some(batteryReader?.read())
            case .storage:
                break
            }
        }
        return snapshot
    }

    /// Samples all currently shown metrics off the main actor according to their cadence.
    func tick(shown: Set<SystemMetric>, wantsInterface: Bool, tick: Int, generation: UInt64) -> SystemSnapshot {
        guard generation == self.generation else { return SystemSnapshot() }
        // Prune any metric no longer shown so re-adding it takes a fresh baseline.
        baselined.formIntersection(shown)

        var snapshot = SystemSnapshot()
        if shown.contains(.cpu) {
            if baselined.contains(.cpu) {
                snapshot.cpu = cpuSampler.sample()
            } else {
                cpuSampler.reset()
                _ = cpuSampler.sample()
                baselined.insert(.cpu)
            }
        }
        if shown.contains(.network) {
            if baselined.contains(.network) {
                snapshot.networkRates = networkSampler.sample()
            } else {
                networkSampler.reset()
                _ = networkSampler.sample()
                baselined.insert(.network)
            }
            if wantsInterface, tick.isMultiple(of: 10) {
                snapshot.interface = .some(networkSampler.primaryInterface())
            }
        }
        if shown.contains(.gpu) {
            snapshot.gpu = gpuReader?.read()
        }
        if shown.contains(.disk) {
            if baselined.contains(.disk) {
                snapshot.disk = diskSampler.sample()
            } else {
                diskSampler.reset()
                _ = diskSampler.sample()
                baselined.insert(.disk)
            }
        }
        if shown.contains(.memory) {
            snapshot.memory = .some(MemoryReading.read())
        }
        if shown.contains(.battery), tick.isMultiple(of: 5) {
            snapshot.battery = .some(batteryReader?.read())
        }
        return snapshot
    }

    func stop(generation: UInt64) {
        guard generation >= self.generation else { return }
        self.generation = generation
        startedGeneration = max(startedGeneration, generation)
        cpuSampler.reset()
        networkSampler.reset()
        diskSampler.reset()
        baselined.removeAll()
    }

    func readPrimaryInterface() -> NetworkInterface? {
        networkSampler.primaryInterface()
    }
}

/// Samples the Mac about once a second while the panel is visible and not at all otherwise, and
/// only the metrics something on the dashboard (`shownMetrics`) or on another page (`startShowing`) shows.
///
/// Readings are kept when sampling stops, so reopening the panel shows the last values at once
/// instead of zeros; each start takes a fresh baseline for the rate-based readings (CPU,
/// network, disk) and replaces the stale values a quarter of a second later. The charts' histories
/// are not kept: samples from an earlier opening would read as if they ran on into the new ones.
@Observable
final class SystemMonitor {
    let device = DeviceInfo.current()
    /// What this Mac can measure: no battery on a desktop Mac, no GPU or disk activity where the
    /// drivers do not report them. The dashboard offers only these.
    let availableMetrics: Set<SystemMetric>
    /// The GPU's name, such as "Apple M4".
    let gpuModel: String?
    private(set) var uptime: TimeInterval?
    private(set) var cpu: CPULoad?
    // A tick is at least a second apart. Only the expanded dashboard shows the full five minutes.
    private(set) var cpuHistory = SampleHistory(capacity: 300)
    private(set) var memory: MemoryReading?
    /// Nil on a Mac without a battery.
    private(set) var battery: BatteryReading?
    private(set) var storage: StorageReading?
    private(set) var downloadRate: Double?
    private(set) var uploadRate: Double?
    private(set) var downloadHistory = SampleHistory(capacity: 300)
    private(set) var uploadHistory = SampleHistory(capacity: 300)
    private(set) var interface: NetworkInterface?
    private(set) var thermalState = ProcessInfo.processInfo.thermalState
    private(set) var gpu: GPUReading?
    private(set) var gpuHistory = SampleHistory(capacity: 300)
    private(set) var disk: DiskActivity?
    private(set) var diskReadHistory = SampleHistory(capacity: 300)
    private(set) var diskWriteHistory = SampleHistory(capacity: 300)

    @ObservationIgnored private let engine: SystemSamplerEngine
    @ObservationIgnored private let readStorage: @Sendable () throws -> StorageReading
    @ObservationIgnored private var samplingTask: Task<Void, Never>?
    @ObservationIgnored private var addedMetricsTask: Task<Void, Never>?
    @ObservationIgnored private var pendingAddedMetrics: Set<SystemMetric> = []
    @ObservationIgnored private var interfaceTask: Task<Void, Never>?
    @ObservationIgnored private var storageTask: Task<Void, Never>?
    @ObservationIgnored private var sessionGeneration: UInt64 = 0

    /// The primary interface's name and address are read when sampling starts, and kept up to
    /// date only while something shows them (they cost a configd round trip).
    @ObservationIgnored var wantsInterfaceUpdates = false {
        didSet {
            guard wantsInterfaceUpdates, !oldValue, isRunning else { return }
            let gen = sessionGeneration
            interfaceTask?.cancel()
            interfaceTask = Task { [weak self, engine] in
                let primary = await engine.readPrimaryInterface()
                guard let self, !Task.isCancelled, self.sessionGeneration == gen else { return }
                if self.interface != primary { self.interface = primary }
            }
        }
    }

    /// The metrics a widget on the dashboard shows. One that is added while sampling runs is read (or, for a
    /// rate, gets its baseline) at once.
    @ObservationIgnored var shownMetrics: Set<SystemMetric> = [] {
        didSet { sampledMetrics = shownMetrics.union(pageMetrics.keys) }
    }

    /// How many views of other pages show each metric. Counted, because the page that arrives appears before the one
    /// it replaces is gone.
    @ObservationIgnored private var pageMetrics: [SystemMetric: Int] = [:]

    /// A view outside the dashboard shows `metrics` until the matching `stopShowing(_:)`, whether or not the
    /// dashboard has a widget for them.
    func startShowing(_ metrics: Set<SystemMetric>) {
        for metric in metrics { pageMetrics[metric, default: 0] += 1 }
        sampledMetrics = shownMetrics.union(pageMetrics.keys)
    }

    func stopShowing(_ metrics: Set<SystemMetric>) {
        for metric in metrics {
            guard let count = pageMetrics[metric] else {
                assertionFailure("SystemMonitor.stopShowing(_:) without a matching startShowing(_:)")
                continue
            }
            pageMetrics[metric] = count > 1 ? count - 1 : nil
        }
        sampledMetrics = shownMetrics.union(pageMetrics.keys)
    }

    /// Everything something on screen shows; nothing else is sampled.
    @ObservationIgnored private var sampledMetrics: Set<SystemMetric> = [] {
        didSet {
            guard isRunning else { return }
            let added = sampledMetrics.subtracting(oldValue)
            if !sampledMetrics.contains(.storage) {
                storageTask?.cancel()
                storageTask = nil
            }
            pendingAddedMetrics.formIntersection(sampledMetrics)
            guard !added.isEmpty else { return }
            clearHistories(for: added)
            if added.contains(.storage) {
                refreshStorage()
            }
            let addedForEngine = added.subtracting([.storage])
            guard !addedForEngine.isEmpty else { return }
            pendingAddedMetrics.formUnion(addedForEngine)
            let toBegin = pendingAddedMetrics
            let gen = sessionGeneration
            addedMetricsTask?.cancel()
            addedMetricsTask = Task { [weak self, engine] in
                let snapshot = await engine.begin(metrics: toBegin, generation: gen, resetAll: false)
                guard let self, !Task.isCancelled, self.sessionGeneration == gen else { return }
                self.pendingAddedMetrics.subtract(toBegin)
                self.apply(snapshot, recordHistory: false)
            }
        }
    }

    init(simulateNoBattery: Bool = false, hasBattery: Bool? = nil,
         readStorage: @escaping @Sendable () throws -> StorageReading = StorageReading.readStartupVolume) {
        self.readStorage = readStorage
        let batteryPresent = simulateNoBattery ? false : (hasBattery ?? BatteryReader.isPresent)
        let batteryReader = batteryPresent ? BatteryReader() : nil
        let gpuReader = GPUReader()
        gpuModel = gpuReader?.model
        var available = Set(SystemMetric.allCases)
        if batteryReader == nil { available.remove(.battery) }
        if gpuReader == nil { available.remove(.gpu) }
        if DiskActivitySampler.readCounters().isEmpty { available.remove(.disk) }
        availableMetrics = available
        engine = SystemSamplerEngine(batteryReader: batteryReader, gpuReader: gpuReader)
    }

    isolated deinit {
        stop()
    }

    var isRunning: Bool { samplingTask != nil }

    func start() {
        guard samplingTask == nil else { return }
        // Clear all chart histories synchronously while keeping the last readings until replaced.
        clearAllHistories()
        updateThermalState()
        updateUptime()
        sessionGeneration &+= 1
        let gen = sessionGeneration
        let initialMetrics = sampledMetrics.subtracting([.storage])
        samplingTask = Task { [weak self, engine] in
            let initial = await engine.begin(metrics: initialMetrics, generation: gen, resetAll: true)
            if let self {
                guard !Task.isCancelled, self.sessionGeneration == gen else { return }
                self.apply(initial, recordHistory: false)
            } else {
                await engine.stop(generation: gen)
                return
            }

            // The first real sample comes quickly so the stale values do not linger; after that
            // once a second. The tolerance lets the system coalesce the wake-ups.
            let clock = ContinuousClock()
            do {
                try await clock.sleep(for: .milliseconds(250), tolerance: .milliseconds(50))
            } catch {
                return
            }

            var tick = 0
            while !Task.isCancelled {
                tick += 1
                guard let params: (shown: Set<SystemMetric>, wantsInterface: Bool) = {
                    guard let self, self.sessionGeneration == gen else { return nil }
                    return (self.sampledMetrics, self.wantsInterfaceUpdates)
                }() else {
                    await engine.stop(generation: gen)
                    return
                }
                let snapshot = await engine.tick(shown: params.shown, wantsInterface: params.wantsInterface, tick: tick, generation: gen)
                if let self {
                    guard !Task.isCancelled, self.sessionGeneration == gen else { return }
                    self.apply(snapshot, recordHistory: true)
                    self.updateThermalState()
                    self.updateUptime()
                    if params.shown.contains(.storage), tick.isMultiple(of: 30) {
                        self.refreshStorage()
                    }
                } else {
                    await engine.stop(generation: gen)
                    return
                }
                do {
                    try await clock.sleep(for: .seconds(1), tolerance: .milliseconds(200))
                } catch {
                    return
                }
            }
        }
        if sampledMetrics.contains(.storage) {
            refreshStorage()
        }
    }

    func stop() {
        samplingTask?.cancel()
        samplingTask = nil
        addedMetricsTask?.cancel()
        addedMetricsTask = nil
        pendingAddedMetrics.removeAll()
        interfaceTask?.cancel()
        interfaceTask = nil
        storageTask?.cancel()
        storageTask = nil
        sessionGeneration &+= 1
        let gen = sessionGeneration
        Task { [engine] in
            await engine.stop(generation: gen)
        }
    }

    private func refreshStorage() {
        guard isRunning, sampledMetrics.contains(.storage) else { return }
        let gen = sessionGeneration
        let readStorage = self.readStorage
        storageTask?.cancel()
        storageTask = Task.detached(priority: .utility) { [weak self] in
            let reading: StorageReading?
            do {
                reading = try readStorage()
            } catch {
                FileHandle.standardError.write(Data("Toolsy: reading the startup volume failed: \(error)\n".utf8))
                reading = nil
            }
            await MainActor.run { [weak self] in
                guard let self, !Task.isCancelled, self.isRunning, self.sessionGeneration == gen,
                      self.sampledMetrics.contains(.storage) else { return }
                if let reading, self.storage != reading {
                    self.storage = reading
                }
            }
        }
    }

    private func clearAllHistories() {
        cpuHistory.removeAll()
        downloadHistory.removeAll()
        uploadHistory.removeAll()
        gpuHistory.removeAll()
        diskReadHistory.removeAll()
        diskWriteHistory.removeAll()
    }

    private func clearHistories(for metrics: Set<SystemMetric>) {
        for metric in metrics {
            switch metric {
            case .cpu:
                cpuHistory.removeAll()
            case .network:
                downloadHistory.removeAll()
                uploadHistory.removeAll()
            case .gpu:
                gpuHistory.removeAll()
            case .disk:
                diskReadHistory.removeAll()
                diskWriteHistory.removeAll()
            case .memory, .battery, .storage:
                break
            }
        }
    }

    private func apply(_ snapshot: SystemSnapshot, recordHistory: Bool) {
        if let load = snapshot.cpu {
            if cpu != load { cpu = load }
            if recordHistory { cpuHistory.append(load.total * 100, at: snapshot.sampledAt) }
        }
        if let rates = snapshot.networkRates {
            if downloadRate != rates.download { downloadRate = rates.download }
            if uploadRate != rates.upload { uploadRate = rates.upload }
            if recordHistory, rates.download.isFinite, rates.upload.isFinite {
                downloadHistory.append(rates.download, at: snapshot.sampledAt)
                uploadHistory.append(rates.upload, at: snapshot.sampledAt)
            }
        }
        if let reading = snapshot.gpu {
            if gpu != reading { gpu = reading }
            if recordHistory { gpuHistory.append(reading.utilization * 100, at: snapshot.sampledAt) }
        }
        if let activity = snapshot.disk {
            if disk != activity { disk = activity }
            if recordHistory, activity.readRate.isFinite, activity.writeRate.isFinite {
                diskReadHistory.append(activity.readRate, at: snapshot.sampledAt)
                diskWriteHistory.append(activity.writeRate, at: snapshot.sampledAt)
            }
        }
        if let reading = snapshot.memory {
            if memory != reading { memory = reading }
        }
        if let reading = snapshot.battery {
            if battery != reading { battery = reading }
        }
        if let primary = snapshot.interface {
            if interface != primary { interface = primary }
        }
    }

    private func updateThermalState() {
        let state = ProcessInfo.processInfo.thermalState
        if thermalState != state { thermalState = state }
    }

    private func updateUptime() {
        let rounded = device.bootTime.map { floor(Date.now.timeIntervalSince($0) / 60) * 60 }
        if uptime != rounded { uptime = rounded }
    }
}
