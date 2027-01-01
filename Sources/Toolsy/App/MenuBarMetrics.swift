import AppKit
import Observation

enum MenuMetric: String, CaseIterable, Sendable {
    case cpu, memory, network, battery

    var title: String {
        switch self {
        case .cpu: String(localized: "CPU")
        case .memory: String(localized: "Memory")
        case .network: String(localized: "Network speed")
        case .battery: String(localized: "Battery")
        }
    }

    var symbol: String {
        switch self {
        case .cpu: "cpu"
        case .memory: "memorychip"
        case .network: "arrow.up.arrow.down"
        case .battery: "battery.75percent"
        }
    }

    func reading(_ sample: MenuSample) -> MenuBarReading {
        let value: String? = switch self {
        case .cpu: sample.cpu.map(Format.percent)
        case .memory: sample.memory.map(Format.percent)
        case .network: sample.bytesPerSecond.map(Format.rate)
        case .battery: sample.battery.map { Format.percent(Double($0) / 100) }
        }
        return MenuBarReading(name: title, symbol: symbol, value: value ?? "…", isOn: value != nil,
                              widthSample: self == .network ? Format.rate(88_800_000) : Format.percent(1))
    }
}

nonisolated struct MenuSample: Equatable, Sendable {
    var cpu: Double?
    var memory: Double?
    var bytesPerSecond: Double?
    var battery: Int?
}

/// No GPU, health, disk, interface discovery or history. Rate counters start afresh after display sleep.
private actor MenuSampler {
    private let cpu = CPUSampler()
    private lazy var network = NetworkSampler()

    func read(_ metrics: [MenuMetric], reset: Bool) -> MenuSample {
        var sample = MenuSample()
        for metric in metrics {
            switch metric {
            case .cpu:
                if reset { cpu.reset() }
                sample.cpu = cpu.sample()?.total
            case .memory:
                if let memory = MemoryReading.read(), memory.total > 0 {
                    sample.memory = min(1, Double(memory.used) / Double(memory.total))
                }
            case .network:
                if reset { network.reset() }
                if let rate = network.sample() { sample.bytesPerSecond = rate.download + rate.upload }
            case .battery: sample.battery = BatteryReader.readPowerSource()?.percent
            }
        }
        return sample
    }
}

@Observable
final class MenuBarMetrics {
    typealias Read = @Sendable ([MenuMetric], Bool) async -> MenuSample
    let available: [MenuMetric]
    private(set) var readings: [MenuBarReading] = []
    @ObservationIgnored private var selected: [MenuMetric] = []
    @ObservationIgnored private var sleeping = false
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private let read: Read
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var center: NotificationCenter?

    init(hasBattery: Bool, read: @escaping Read) {
        available = MenuMetric.allCases.filter { $0 != .battery || hasBattery }
        self.read = read
    }

    convenience init(hasBattery: Bool, isSimulated: Bool) {
        if isSimulated {
            self.init(hasBattery: hasBattery) { _, _ in
                MenuSample(cpu: 0.24, memory: 0.63, bytesPerSecond: 2_430_000, battery: 82)
            }
        } else {
            let sampler = MenuSampler()
            self.init(hasBattery: hasBattery) { await sampler.read($0, reset: $1) }
        }
    }

    func observeSleep(in center: NotificationCenter) {
        self.center = center
        for (name, asleep) in [(NSWorkspace.screensDidSleepNotification, true), (NSWorkspace.screensDidWakeNotification, false)] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.sleeping = asleep
                    self?.restart()
                }
            })
        }
    }

    func show(_ metrics: [MenuMetric]) {
        let supported = metrics.filter(available.contains)
        guard selected != supported else { return }
        selected = supported
        readings = selected.map { $0.reading(MenuSample()) }
        restart()
    }

    var isSampling: Bool { task != nil }

    private func restart() {
        task?.cancel()
        task = nil
        guard !sleeping, !selected.isEmpty else { return }
        task = Task { [weak self, selected, read] in
            var reset = true
            while !Task.isCancelled {
                let sample = await read(selected, reset)
                guard !Task.isCancelled else { return }
                let next = selected.map { $0.reading(sample) }
                if self?.readings != next { self?.readings = next }
                reset = false
                do { try await Task.sleep(for: .seconds(2), tolerance: .milliseconds(150)) } catch { return }
            }
        }
    }

    isolated deinit {
        task?.cancel()
        for observer in observers { center?.removeObserver(observer) }
    }
}
