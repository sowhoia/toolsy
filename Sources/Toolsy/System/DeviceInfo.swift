import Foundation
import IOKit

nonisolated enum CoreKind: Equatable, Sendable {
    case performance, efficiency
}

/// Facts about the Mac that do not change while the app runs.
nonisolated struct DeviceInfo: Equatable, Sendable {
    /// Marketing name such as "MacBook Air (13-inch, M4, 2025)", or the model identifier.
    var model: String
    var chip: String
    var system: String
    var bootTime: Date?
    /// Kind of each logical CPU in the kernel's order, if the device tree tells.
    var coreKinds: [CoreKind]?

    /// The model without its size, chip and year: "MacBook Air".
    var shortModel: String {
        model.prefix { $0 != "(" }.trimmingCharacters(in: .whitespaces)
    }

    /// SF Symbol of the kind of Mac. Model identifiers ("Mac16,12") no longer tell the kind
    /// apart, the marketing name does.
    var symbol: String {
        let kinds: [(String, String)] = [("MacBook", "laptopcomputer"), ("iMac", "desktopcomputer"),
                                         ("Mac mini", "macmini"), ("Mac Studio", "macstudio"), ("Mac Pro", "macpro.gen3")]
        return kinds.first { model.contains($0.0) }?.1 ?? "desktopcomputer"
    }

    private static let cached: DeviceInfo = load()
    nonisolated(unsafe) private static let productNameKey: CFString = "product-name" as CFString
    nonisolated(unsafe) private static let clusterTypeKey: CFString = "cluster-type" as CFString
    nonisolated(unsafe) private static let logicalCPUIdKey: CFString = "logical-cpu-id" as CFString

    static func current() -> DeviceInfo {
        cached
    }

    private static func load() -> DeviceInfo {
        let identifier = Sysctl.string("hw.model") ?? "Mac"
        let version = ProcessInfo.processInfo.operatingSystemVersion
        var system = "macOS \(version.majorVersion).\(version.minorVersion)"
        if version.patchVersion > 0 { system += ".\(version.patchVersion)" }
        if let build = Sysctl.string("kern.osversion") { system += " (\(build))" }
        let bootTime = Sysctl.value("kern.boottime", as: timeval.self).map {
            Date(timeIntervalSince1970: TimeInterval($0.tv_sec) + TimeInterval($0.tv_usec) / 1_000_000)
        }
        return DeviceInfo(
            model: deviceTreeString("IODeviceTree:/product", key: productNameKey) ?? identifier,
            chip: Sysctl.string("machdep.cpu.brand_string") ?? identifier,
            system: system,
            bootTime: bootTime,
            coreKinds: readCoreKinds()
        )
    }

    private static func deviceTreeString(_ path: String, key: CFString) -> String? {
        let entry = IORegistryEntryFromPath(kIOMainPortDefault, path)
        guard entry != 0 else { return nil }
        defer { IOObjectRelease(entry) }
        return IOKitHelpers.dataStringProperty(entry, key)
    }

    /// Apple silicon device trees list every CPU under `/cpus` with its cluster type.
    private static func readCoreKinds() -> [CoreKind]? {
        let cpus = IORegistryEntryFromPath(kIOMainPortDefault, "IODeviceTree:/cpus")
        guard cpus != 0 else { return nil }
        defer { IOObjectRelease(cpus) }
        var iterator: io_iterator_t = 0
        guard IORegistryEntryGetChildIterator(cpus, kIODeviceTreePlane, &iterator) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(iterator) }
        var kinds: [Int: CoreKind] = [:]
        while case let cpu = IOIteratorNext(iterator), cpu != 0 {
            defer { IOObjectRelease(cpu) }
            guard let cluster = IOKitHelpers.dataStringProperty(cpu, clusterTypeKey),
                  let id = IOKitHelpers.int64Property(cpu, logicalCPUIdKey) else { continue }
            kinds[Int(id)] = cluster == "E" ? .efficiency : .performance
        }
        let count = ProcessInfo.processInfo.processorCount
        let ordered = (0..<count).compactMap { kinds[$0] }
        return ordered.count == count ? ordered : nil
    }
}
