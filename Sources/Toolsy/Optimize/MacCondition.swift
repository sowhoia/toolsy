import Foundation

/// How the Mac is doing: the worst that is true of it now, with the facts behind it. The Optimise page says it in words.
enum MacCondition: Equatable {
    /// Nothing holds the user up. `free` is the space on the startup disk, nil while that is not known.
    case smooth(free: Int64?)
    /// The cores are full, but what waits for one gets its turn soon.
    case busy
    /// So many times as much work as the cores can do.
    case overloaded(times: Double)
    /// macOS holds the processor back to cool the Mac.
    case hot
    /// Apps want more memory than there is. `swapped` is what had to move to the disk, nil when that is hardly anything.
    case memoryShort(swapped: UInt64?)
    case diskNearlyFull(StorageReading)
}

/// Picks the condition for one reading after the other. It reads nothing itself, not even the clock, so that it can be
/// tested on made-up readings.
///
/// The headline must not flicker. So whatever is true from some limit on stays true until the number has come well back
/// from it, and the pressure on the memory, which goes up and down by the second when memory is short, counts until it has
/// been normal for a while. The limits are those of the advice and of overload protection: the page says one thing.
struct MacConditionRule {
    struct Reading {
        var time: Date
        /// How busy the cores were over the last seconds, 0...1. A single second says little: opening the panel fills them.
        var busy: Double
        /// The 1-minute load average: how many cores the programs want.
        var load: Double
        var thermalState = ProcessInfo.ThermalState.nominal
        var memory: MemoryReading
        /// Toolsy holds the memory pressure up itself (`MemoryOptimizer.isReclaiming`), so it says nothing.
        var isReclaimingMemory = false
        /// Nil until it has been read.
        var storage: StorageReading?
    }

    /// Work per core over the last minute from which the cores are full, rather than busy for a moment.
    static let full = 0.75
    /// Less than this share of the memory on the disk is not worth a word: 512 MB of 16 GB.
    static let littleSwap = 1.0 / 32
    /// What is on the disk grows and shrinks by a few megabytes all the time; the number said follows in steps of this share.
    static let swapStep = 0.05

    /// How much work waited for a core at the last reading, per core. Nothing while the cores are not full: whatever waits
    /// gets its turn at once then, whatever the load average still says.
    private(set) var waiting = 0.0

    private let cores: Double
    private var isCrowded = false
    private var isBusy = false
    private var isOverloaded = false
    private var hasMuchSwap = false
    private var isDiskLow = false
    private var isDiskFull = false
    private var lastPressure: Date?
    private var lastCriticalPressure: Date?
    private var lastReclaim: Date?
    private var swapped: UInt64 = 0

    init(cores: Int) {
        self.cores = Double(max(cores, 1))
    }

    /// The worst that is true at this reading: first what the user feels now, then what is about to go wrong.
    mutating func step(_ reading: Reading) -> MacCondition {
        let times = noteWork(reading), isShort = noteMemory(reading)
        noteStorage(reading)
        let memory = MacCondition.memoryShort(
            swapped: Double(swapped) >= Double(reading.memory.total) * Self.littleSwap ? swapped : nil
        )
        if isRecent(lastCriticalPressure, Advisor.pressureLinger, at: reading.time) { return memory }
        if isOverloaded { return .overloaded(times: times) }
        if [.serious, .critical].contains(reading.thermalState) { return .hot }
        if isDiskFull, let disk = reading.storage { return .diskNearlyFull(disk) }
        if isShort { return memory }
        if isDiskLow, let disk = reading.storage { return .diskNearlyFull(disk) }
        return isBusy ? .busy : .smooth(free: reading.storage?.available)
    }

    /// Returns how much work there is per core, in tenths, as it is shown.
    private mutating func noteWork(_ reading: Reading) -> Double {
        let perCore = reading.load / cores
        isCrowded = reading.busy >= limit(OverloadPolicy.busyShare, isPassed: isCrowded)
        isBusy = isCrowded && perCore >= limit(Self.full, isPassed: isBusy)
        isOverloaded = isCrowded && perCore >= (isOverloaded ? OverloadPolicy.comfortable : OverloadPolicy.overloaded)
        waiting = isCrowded ? Self.inTenths(max(0, perCore - 1)) : 0
        return Self.inTenths(perCore)
    }

    /// Returns whether apps want more memory than there is, or did a moment ago.
    private mutating func noteMemory(_ reading: Reading) -> Bool {
        let memory = reading.memory, total = Double(memory.total)
        if reading.isReclaimingMemory { lastReclaim = reading.time }
        if !isRecent(lastReclaim, Advisor.reclaimLinger, at: reading.time) {
            if memory.pressure != .normal { lastPressure = reading.time }
            if memory.pressure == .critical { lastCriticalPressure = reading.time }
        }
        hasMuchSwap = Double(memory.swapUsed) >= limit(total * Advisor.muchSwap, isPassed: hasMuchSwap)
        if abs(Double(memory.swapUsed) - Double(swapped)) > Double(swapped) * Self.swapStep { swapped = memory.swapUsed }
        return hasMuchSwap || isRecent(lastPressure, Advisor.pressureLinger, at: reading.time)
    }

    private mutating func noteStorage(_ reading: Reading) {
        guard let disk = reading.storage, disk.total > 0 else { return }
        isDiskFull = disk.available < (isDiskFull ? MacAlert.recoveredFreeSpace : MacAlert.lowFreeSpace)
        isDiskLow = Double(disk.available) < Double(Advisor.littleSpace(on: disk)) / (isDiskLow ? Advisor.slack : 1)
    }

    /// Where a number has to be to pass `limit`, or, once it has, to stay past it.
    private func limit(_ limit: Double, isPassed: Bool) -> Double {
        isPassed ? limit * Advisor.slack : limit
    }

    private func isRecent(_ date: Date?, _ linger: TimeInterval, at time: Date) -> Bool {
        date.map { time.timeIntervalSince($0) < linger } ?? false
    }

    private static func inTenths(_ value: Double) -> Double {
        (value * 10).rounded() / 10
    }
}
