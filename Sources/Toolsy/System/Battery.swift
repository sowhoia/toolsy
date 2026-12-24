import Foundation
import IOKit
import IOKit.ps

nonisolated struct BatteryReading: Equatable, Sendable {
    var percent: Int
    var isCharging: Bool
    var isOnAC: Bool
    var isCharged: Bool
    /// Minutes, as macOS estimates them; nil while it is still calculating.
    var minutesToEmpty: Int?
    var minutesToFull: Int?
    var cycleCount: Int?
    /// The charge the battery holds when full, as a fraction of what it held new (its design capacity).
    var maximumCapacity: Double?
    /// Power flowing out of (negative) or into (positive) the battery, in watts.
    var watts: Double?
}

/// Reads the internal battery from IOKit power sources (charge, state, estimates) and the
/// `AppleSmartBattery` registry entry (cycle count, capacity, voltage and current).
nonisolated final class BatteryReader {
    private let service: io_service_t
    /// Immutable battery design capacity (mAh), cached once at init.
    private let designCapacity: Int64?
    /// On macOS 26 Apple Silicon, capacity keys live inside the `BatteryData` dictionary rather than top-level.
    private let capacitiesInBatteryData: Bool
    /// Slow-changing health metrics cached until charge/AC state changes or 60s elapse.
    private var cachedHealth: (
        cycleCount: Int?,
        maximumCapacity: Double?,
        percent: Int,
        isOnAC: Bool,
        time: ContinuousClock.Instant
    )?

    nonisolated(unsafe) private static let voltageKey: CFString = "Voltage" as CFString
    nonisolated(unsafe) private static let instantAmperageKey: CFString = "InstantAmperage" as CFString
    nonisolated(unsafe) private static let amperageKey: CFString = "Amperage" as CFString
    nonisolated(unsafe) private static let cycleCountKey: CFString = "CycleCount" as CFString
    nonisolated(unsafe) private static let batteryDataKey: CFString = "BatteryData" as CFString
    nonisolated(unsafe) private static let designCapacityKey: CFString = "DesignCapacity" as CFString
    nonisolated(unsafe) private static let nominalChargeCapacityKey: CFString = "NominalChargeCapacity" as CFString
    nonisolated(unsafe) private static let appleRawMaxCapacityKey: CFString = "AppleRawMaxCapacity" as CFString

    init() {
        service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        if service != 0 {
            if let topDesign = IOKitHelpers.int64Property(service, Self.designCapacityKey), topDesign > 0 {
                designCapacity = topDesign
                capacitiesInBatteryData = false
            } else if let data = IOKitHelpers.dictionaryProperty(service, Self.batteryDataKey),
                      let nestedDesign = IOKitHelpers.int64(in: data, key: Self.designCapacityKey), nestedDesign > 0 {
                designCapacity = nestedDesign
                capacitiesInBatteryData = true
            } else {
                designCapacity = nil
                capacitiesInBatteryData = false
            }
        } else {
            designCapacity = nil
            capacitiesInBatteryData = false
        }
    }

    deinit {
        if service != 0 { IOObjectRelease(service) }
    }

    /// Whether the Mac has an internal battery.
    static var isPresent: Bool {
        internalBattery() != nil
    }

    /// Charge percentage and AC state from IOKit power sources only (zero IORegistry IPCs).
    static func readPowerSource() -> (percent: Int, isOnAC: Bool)? {
        guard let battery = internalBattery(),
              let current = battery[kIOPSCurrentCapacityKey] as? Int,
              let maximum = battery[kIOPSMaxCapacityKey] as? Int, maximum > 0 else { return nil }
        return (
            percent: Int((Double(current) / Double(maximum) * 100).rounded()),
            isOnAC: battery[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue
        )
    }

    /// The internal battery, or nil on a Mac without one.
    func read() -> BatteryReading? {
        guard let battery = Self.internalBattery(),
              let current = battery[kIOPSCurrentCapacityKey] as? Int,
              let maximum = battery[kIOPSMaxCapacityKey] as? Int, maximum > 0 else { return nil }

        func minutes(_ key: String) -> Int? {
            (battery[key] as? Int).flatMap { $0 >= 0 ? $0 : nil }  // -1 means "calculating"
        }
        let percent = Int((Double(current) / Double(maximum) * 100).rounded())
        let isOnAC = battery[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue
        let voltage = property(Self.voltageKey)  // mV
        let amperage = property(Self.instantAmperageKey) ?? property(Self.amperageKey)  // mA, signed
        let (cycleCount, maximumCapacity) = readHealth(percent: percent, isOnAC: isOnAC)
        return BatteryReading(
            percent: percent,
            isCharging: battery[kIOPSIsChargingKey] as? Bool ?? false,
            isOnAC: isOnAC,
            isCharged: battery[kIOPSIsChargedKey] as? Bool ?? false,
            minutesToEmpty: minutes(kIOPSTimeToEmptyKey),
            minutesToFull: minutes(kIOPSTimeToFullChargeKey),
            cycleCount: cycleCount,
            maximumCapacity: maximumCapacity,
            watts: voltage.flatMap { volts in amperage.map { Double(volts) * Double($0) / 1_000_000 } }
        )
    }

    private func readHealth(percent: Int, isOnAC: Bool) -> (cycleCount: Int?, maximumCapacity: Double?) {
        let now = ContinuousClock.now
        if let cached = cachedHealth,
           cached.percent == percent,
           cached.isOnAC == isOnAC,
           now - cached.time < .seconds(60) {
            return (cached.cycleCount, cached.maximumCapacity)
        }
        let cycleCount = property(Self.cycleCountKey).map(Int.init)
        let maxCap = readMaximumCapacity()
        cachedHealth = (cycleCount, maxCap, percent, isOnAC, now)
        return (cycleCount, maxCap)
    }

    private func readMaximumCapacity() -> Double? {
        guard service != 0 else { return nil }
        if capacitiesInBatteryData {
            guard let data = IOKitHelpers.dictionaryProperty(service, Self.batteryDataKey) else { return nil }
            return Self.maximumCapacity { key in
                switch key {
                case "DesignCapacity": designCapacity ?? IOKitHelpers.int64(in: data, key: Self.designCapacityKey)
                case "NominalChargeCapacity": IOKitHelpers.int64(in: data, key: Self.nominalChargeCapacityKey)
                case "AppleRawMaxCapacity": IOKitHelpers.int64(in: data, key: Self.appleRawMaxCapacityKey)
                default: nil
                }
            }
        }
        var loadedData: CFDictionary?
        var didLoadData = false
        return Self.maximumCapacity(
            { key in
                switch key {
                case "DesignCapacity": designCapacity ?? property(Self.designCapacityKey)
                case "NominalChargeCapacity": property(Self.nominalChargeCapacityKey)
                case "AppleRawMaxCapacity": property(Self.appleRawMaxCapacityKey)
                default: property(key as CFString)
                }
            },
            fallback: {
                if !didLoadData {
                    loadedData = IOKitHelpers.dictionaryProperty(service, Self.batteryDataKey)
                    didLoadData = true
                }
                guard let data = loadedData else { return nil }
                return { key in
                    switch key {
                    case "DesignCapacity": IOKitHelpers.int64(in: data, key: Self.designCapacityKey)
                    case "NominalChargeCapacity": IOKitHelpers.int64(in: data, key: Self.nominalChargeCapacityKey)
                    case "AppleRawMaxCapacity": IOKitHelpers.int64(in: data, key: Self.appleRawMaxCapacityKey)
                    default: IOKitHelpers.int64(in: data, key: key as CFString)
                    }
                }
            }
        )
    }

    /// The full charge capacity as a fraction of the design capacity, from the properties of the
    /// `AppleSmartBattery` entry: its normalized full charge capacity, else the raw one, both in mAh like
    /// the design capacity. Its `MaxCapacity` is no use: on Apple silicon it is the top of the charge's
    /// percentage scale, always 100. Nil when the battery does not report them. Not clamped: a new battery
    /// may hold a little more than it was designed for.
    static func maximumCapacity(_ property: (String) -> Int64?) -> Double? {
        guard let design = property("DesignCapacity"), design > 0,
              let full = property("NominalChargeCapacity") ?? property("AppleRawMaxCapacity"), full > 0 else { return nil }
        return Double(full) / Double(design)
    }

    /// Resolves maximum capacity from top-level properties first, falling back to `BatteryData` once when needed.
    static func maximumCapacity(_ topLevel: (String) -> Int64?, fallback: () -> ((String) -> Int64?)?) -> Double? {
        if let ratio = maximumCapacity(topLevel) { return ratio }
        guard let nested = fallback() else { return nil }
        return maximumCapacity { topLevel($0) ?? nested($0) }
    }

    /// The power source description of the internal battery.
    private static func internalBattery() -> [String: Any]? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        return sources.lazy
            .compactMap { IOPSGetPowerSourceDescription(info, $0)?.takeUnretainedValue() as? [String: Any] }
            .first { $0[kIOPSTypeKey] as? String == kIOPSInternalBatteryType }
    }

    private func property(_ key: CFString) -> Int64? {
        guard service != 0 else { return nil }
        return IOKitHelpers.int64Property(service, key)
    }
}
