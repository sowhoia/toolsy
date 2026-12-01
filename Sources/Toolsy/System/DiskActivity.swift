import Foundation
import IOKit

nonisolated struct DiskActivity: Equatable, Sendable {
    /// Bytes per second since the previous sample.
    var readRate: Double
    var writeRate: Double
    /// Bytes moved since each disk appeared: for the internal disk, since startup.
    var totalRead: UInt64
    var totalWritten: UInt64
}

/// Read and write rates of the Mac's disks from the byte counters of their block storage drivers
/// (`IOBlockStorageDriver` → `Statistics`). Disk images are left out: what they read and write also
/// reaches the disk that holds their file, so counting them would count it twice.
nonisolated final class DiskActivitySampler {
    struct Counters: Equatable, Sendable {
        var read: UInt64
        var written: UInt64
    }

    nonisolated(unsafe) private static let statisticsKey: CFString = "Statistics" as CFString
    nonisolated(unsafe) private static let bytesReadKey: CFString = "Bytes (Read)" as CFString
    nonisolated(unsafe) private static let bytesWrittenKey: CFString = "Bytes (Write)" as CFString
    nonisolated(unsafe) private static let protocolCharacteristicsKey: CFString = "Protocol Characteristics" as CFString
    nonisolated(unsafe) private static let physicalInterconnectLocationKey: CFString = "Physical Interconnect Location" as CFString

    private var previous: (counters: [UInt64: Counters], time: ContinuousClock.Instant)?
    /// Whether each `IOBlockStorageDriver` registry entry id belongs to a disk image; pruned each sample.
    private var diskImageByID: [UInt64: Bool] = [:]

    func reset() {
        previous = nil
    }

    /// Activity since the previous call; nil for the first call (the baseline).
    func sample() -> DiskActivity? {
        let counters = readCachedCounters()
        let now = ContinuousClock.now
        defer { previous = (counters, now) }
        guard let previous else { return nil }
        let elapsed = (now - previous.time) / .seconds(1)
        guard elapsed > 0 else { return nil }
        var read: UInt64 = 0, written: UInt64 = 0
        // Disks that appeared, vanished or were reset since the last sample add nothing.
        for (disk, current) in counters {
            guard let old = previous.counters[disk] else { continue }
            read += current.read >= old.read ? current.read - old.read : 0
            written += current.written >= old.written ? current.written - old.written : 0
        }
        return DiskActivity(readRate: Double(read) / elapsed, writeRate: Double(written) / elapsed,
                            totalRead: counters.values.reduce(0) { $0 + $1.read },
                            totalWritten: counters.values.reduce(0) { $0 + $1.written })
    }

    private func readCachedCounters() -> [UInt64: Counters] {
        var freshCache: [UInt64: Bool] = [:]
        freshCache.reserveCapacity(diskImageByID.count)
        let counters = Self.readCounters { id, driver in
            let isImage = diskImageByID[id] ?? Self.isDiskImage(driver)
            freshCache[id] = isImage
            return isImage
        }
        diskImageByID = freshCache
        return counters
    }

    /// The counters of every disk that is not a disk image, by registry entry id.
    static func readCounters() -> [UInt64: Counters] {
        readCounters { _, driver in isDiskImage(driver) }
    }

    private static func readCounters(isDiskImage check: (UInt64, io_registry_entry_t) -> Bool) -> [UInt64: Counters] {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOBlockStorageDriver"), &iterator) == KERN_SUCCESS else {
            return [:]
        }
        defer { IOObjectRelease(iterator) }
        var counters: [UInt64: Counters] = [:]
        while case let driver = IOIteratorNext(iterator), driver != 0 {
            defer { IOObjectRelease(driver) }
            var id: UInt64 = 0
            guard IORegistryEntryGetRegistryEntryID(driver, &id) == KERN_SUCCESS,
                  !check(id, driver),
                  let statistics = IOKitHelpers.dictionaryProperty(driver, statisticsKey),
                  let read = IOKitHelpers.uint64(in: statistics, key: bytesReadKey),
                  let written = IOKitHelpers.uint64(in: statistics, key: bytesWrittenKey) else { continue }
            counters[id] = Counters(read: read, written: written)
        }
        return counters
    }

    /// A disk image's device says it is connected through a file.
    private static func isDiskImage(_ driver: io_registry_entry_t) -> Bool {
        guard let characteristics = IOKitHelpers.searchDictionaryProperty(
            driver, plane: kIOServicePlane, key: protocolCharacteristicsKey,
            options: IOOptionBits(kIORegistryIterateRecursively | kIORegistryIterateParents)
        ) else { return false }
        return IOKitHelpers.string(in: characteristics, key: physicalInterconnectLocationKey) == "File"
    }
}
