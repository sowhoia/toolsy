import Foundation
import IOKit

nonisolated struct GPUReading: Equatable, Sendable {
    /// Share of time the GPU was busy, 0...1.
    var utilization: Double
    /// The renderer and tiler stages of an Apple GPU, 0...1, where the driver reports them.
    var renderer: Double?
    var tiler: Double?
    /// Memory the GPU has in use, in bytes.
    var memoryInUse: Int64?
}

/// Reads GPU utilisation from the statistics the graphics driver publishes in the I/O Registry
/// (`IOAccelerator` → `PerformanceStatistics`), the numbers Activity Monitor's GPU history shows.
/// The driver keeps them current itself, so a read is one registry lookup and no baseline is needed.
nonisolated final class GPUReader {
    private let service: io_service_t
    /// The GPU's name, such as "Apple M4".
    let model: String?

    nonisolated(unsafe) private static let performanceStatisticsKey: CFString = "PerformanceStatistics" as CFString
    nonisolated(unsafe) private static let modelKey: CFString = "model" as CFString
    nonisolated(unsafe) private static let utilizationKey: CFString = "Device Utilization %" as CFString
    nonisolated(unsafe) private static let rendererKey: CFString = "Renderer Utilization %" as CFString
    nonisolated(unsafe) private static let tilerKey: CFString = "Tiler Utilization %" as CFString
    nonisolated(unsafe) private static let memoryInUseKey: CFString = "In use system memory" as CFString

    /// Nil on a Mac whose graphics driver does not report its utilisation.
    init?() {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &iterator) == KERN_SUCCESS else {
            return nil
        }
        defer { IOObjectRelease(iterator) }
        var found: io_service_t = 0
        while case let entry = IOIteratorNext(iterator), entry != 0 {
            if found == 0,
               let stats = IOKitHelpers.dictionaryProperty(entry, Self.performanceStatisticsKey),
               IOKitHelpers.cfValue(in: stats, key: Self.utilizationKey) != nil {
                found = entry
            } else {
                IOObjectRelease(entry)
            }
        }
        guard found != 0 else { return nil }
        service = found
        model = IOKitHelpers.stringProperty(found, Self.modelKey)
    }

    deinit {
        IOObjectRelease(service)
    }

    func read() -> GPUReading? {
        guard let statistics = IOKitHelpers.dictionaryProperty(service, Self.performanceStatisticsKey),
              let utilization = IOKitHelpers.double(in: statistics, key: Self.utilizationKey) else { return nil }
        func fraction(_ key: CFString) -> Double? {
            IOKitHelpers.double(in: statistics, key: key).map { min(max($0 / 100, 0), 1) }
        }
        return GPUReading(
            utilization: min(max(utilization / 100, 0), 1),
            renderer: fraction(Self.rendererKey),
            tiler: fraction(Self.tilerKey),
            memoryInUse: IOKitHelpers.int64(in: statistics, key: Self.memoryInUseKey)
        )
    }
}
