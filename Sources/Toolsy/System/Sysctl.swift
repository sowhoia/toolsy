import Darwin

/// Typed reads of `sysctl` / `sysctlbyname`. Values that do not exist or have an unexpected size are nil.
nonisolated enum Sysctl {
    /// Reads a fixed-size value (an integer or a plain C struct such as `timeval`).
    static func value<T>(_ name: String, as type: T.Type = T.self) -> T? {
        withUnsafeTemporaryAllocation(of: T.self, capacity: 1) { buffer in
            var size = MemoryLayout<T>.size
            guard sysctlbyname(name, buffer.baseAddress, &size, nil, 0) == 0,
                  size == MemoryLayout<T>.size,
                  let base = buffer.baseAddress else { return nil }
            return base.pointee
        }
    }

    /// Reads a fixed-size value using a pre-resolved numeric MIB, avoiding string lookup in the kernel.
    static func value<T>(mib: [Int32], as type: T.Type = T.self) -> T? {
        var mib = mib
        return withUnsafeTemporaryAllocation(of: T.self, capacity: 1) { buffer in
            var size = MemoryLayout<T>.size
            guard sysctl(&mib, u_int(mib.count), buffer.baseAddress, &size, nil, 0) == 0,
                  size == MemoryLayout<T>.size,
                  let base = buffer.baseAddress else { return nil }
            return base.pointee
        }
    }

    /// Resolves a sysctl name to its numeric MIB once, for repeated reads via `value(mib:as:)`.
    static func mib(for name: String) -> [Int32]? {
        var mib = [Int32](repeating: 0, count: Int(CTL_MAXNAME))
        var count = mib.count
        guard sysctlnametomib(name, &mib, &count) == 0, count > 0 else { return nil }
        return Array(mib.prefix(count))
    }

    static func string(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        return withUnsafeTemporaryAllocation(of: CChar.self, capacity: size) { buffer in
            guard let base = buffer.baseAddress,
                  sysctlbyname(name, base, &size, nil, 0) == 0 else { return nil }
            base[max(0, min(size, buffer.count) - 1)] = 0
            return String(cString: base)
        }
    }
}

/// The host port, obtained once: every `mach_host_self()` call adds a send right.
nonisolated let machHost = mach_host_self()
