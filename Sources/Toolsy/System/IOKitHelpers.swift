import Foundation
import IOKit

/// Low-level I/O Registry and CoreFoundation dictionary property helpers.
///
/// Using `CFDictionaryGetValue` with static `CFString` keys avoids bridging multi-dozen-key
/// `CFDictionary` instances into Swift `[String: Any]` on every sample.
nonisolated enum IOKitHelpers {
    /// Reads a retained property from an I/O Registry entry.
    static func cfProperty(_ entry: io_registry_entry_t, _ key: CFString) -> AnyObject? {
        IORegistryEntryCreateCFProperty(entry, key, kCFAllocatorDefault, 0)?.takeRetainedValue()
    }

    /// Reads a signed 64-bit integer property from an I/O Registry entry.
    ///
    /// Uses `NSNumber.int64Value` so unsigned 64-bit registry numbers (such as signed battery amperage)
    /// reinterpret their bit pattern cleanly.
    static func int64Property(_ entry: io_registry_entry_t, _ key: CFString) -> Int64? {
        guard let value = cfProperty(entry, key), CFGetTypeID(value) == CFNumberGetTypeID() else { return nil }
        return (value as? NSNumber)?.int64Value
    }

    /// Reads a `CFString` property from an I/O Registry entry.
    static func stringProperty(_ entry: io_registry_entry_t, _ key: CFString) -> String? {
        guard let value = cfProperty(entry, key), CFGetTypeID(value) == CFStringGetTypeID() else { return nil }
        return value as? String
    }

    /// Reads a NUL-terminated UTF-8 `CFData` property (as found in `IODeviceTree`) as a non-empty string.
    static func dataStringProperty(_ entry: io_registry_entry_t, _ key: CFString) -> String? {
        guard let data = cfProperty(entry, key) as? Data else { return nil }
        let text = String(decoding: data.prefix { $0 != 0 }, as: UTF8.self)
        return text.isEmpty ? nil : text
    }

    /// Reads a `CFDictionary` property from an I/O Registry entry without bridging it into Swift.
    static func dictionaryProperty(_ entry: io_registry_entry_t, _ key: CFString) -> CFDictionary? {
        guard let value = cfProperty(entry, key), CFGetTypeID(value) == CFDictionaryGetTypeID() else { return nil }
        return (value as! CFDictionary)
    }

    /// Searches an I/O Registry plane for a `CFDictionary` property without bridging it into Swift.
    static func searchDictionaryProperty(
        _ entry: io_registry_entry_t,
        plane: String,
        key: CFString,
        options: IOOptionBits
    ) -> CFDictionary? {
        guard let value = IORegistryEntrySearchCFProperty(entry, plane, key, kCFAllocatorDefault, options),
              CFGetTypeID(value) == CFDictionaryGetTypeID() else { return nil }
        return (value as! CFDictionary)
    }

    // MARK: Zero-bridging CFDictionary lookups

    static func cfValue(in dictionary: CFDictionary, key: CFString) -> AnyObject? {
        guard let raw = CFDictionaryGetValue(dictionary, Unmanaged.passUnretained(key).toOpaque()) else { return nil }
        return Unmanaged<AnyObject>.fromOpaque(raw).takeUnretainedValue()
    }

    static func int64(in dictionary: CFDictionary, key: CFString) -> Int64? {
        guard let value = cfValue(in: dictionary, key: key), CFGetTypeID(value) == CFNumberGetTypeID() else { return nil }
        return (value as? NSNumber)?.int64Value
    }

    static func uint64(in dictionary: CFDictionary, key: CFString) -> UInt64? {
        guard let value = cfValue(in: dictionary, key: key), CFGetTypeID(value) == CFNumberGetTypeID() else { return nil }
        return (value as? NSNumber)?.uint64Value
    }

    static func double(in dictionary: CFDictionary, key: CFString) -> Double? {
        guard let value = cfValue(in: dictionary, key: key), CFGetTypeID(value) == CFNumberGetTypeID() else { return nil }
        return (value as? NSNumber)?.doubleValue
    }

    static func string(in dictionary: CFDictionary, key: CFString) -> String? {
        guard let value = cfValue(in: dictionary, key: key), CFGetTypeID(value) == CFStringGetTypeID() else { return nil }
        return value as? String
    }
}
