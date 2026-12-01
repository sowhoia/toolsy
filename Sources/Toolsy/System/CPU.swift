import Darwin

/// CPU load over the interval since the previous sample, 0...1.
nonisolated struct CPULoad: Equatable, Sendable {
    var total: Double
    var user: Double
    var system: Double
    /// One entry per logical CPU, in the kernel's order.
    var cores: [Double]
}

/// Computes CPU load from the per-processor tick counters of `host_processor_info`.
nonisolated final class CPUSampler {
    private var previous: [UInt32] = []
    private var hasBaseline = false

    /// Forgets the previous counters; the next `sample()` only sets a new baseline.
    func reset() {
        hasBaseline = false
    }

    /// Load since the previous call, or nil for the first call (which records the baseline).
    func sample() -> CPULoad? {
        var cpuCount: natural_t = 0
        var info: processor_info_array_t?
        var infoCount: mach_msg_type_number_t = 0
        let result = host_processor_info(machHost, PROCESSOR_CPU_LOAD_INFO, &cpuCount, &info, &infoCount)
        guard result == KERN_SUCCESS, let info else { return nil }
        defer {
            vm_deallocate(mach_task_self_, vm_address_t(bitPattern: info),
                          vm_size_t(infoCount) * vm_size_t(MemoryLayout<integer_t>.stride))
        }

        let count = Int(infoCount)
        if !hasBaseline || previous.count != count {
            previous.removeAll(keepingCapacity: true)
            previous.reserveCapacity(count)
            for index in 0..<count {
                previous.append(UInt32(bitPattern: info[index]))
            }
            hasBaseline = true
            return nil
        }

        let states = Int(CPU_STATE_MAX)
        let coreCount = count / states
        var cores: [Double] = []
        cores.reserveCapacity(coreCount)
        var user: UInt64 = 0, system: UInt64 = 0, busy: UInt64 = 0, all: UInt64 = 0
        for cpu in 0..<coreCount {
            let base = cpu * states
            // The counters are 32-bit and wrap; wrapping subtraction still gives the delta.
            func delta(_ state: Int32) -> UInt64 {
                let index = base + Int(state)
                let current = UInt32(bitPattern: info[index])
                let diff = UInt64(current &- previous[index])
                previous[index] = current
                return diff
            }
            let coreUser = delta(CPU_STATE_USER) + delta(CPU_STATE_NICE)
            let coreSystem = delta(CPU_STATE_SYSTEM)
            let coreTotal = coreUser + coreSystem + delta(CPU_STATE_IDLE)
            cores.append(coreTotal > 0 ? Double(coreUser + coreSystem) / Double(coreTotal) : 0)
            user += coreUser
            system += coreSystem
            busy += coreUser + coreSystem
            all += coreTotal
        }
        guard all > 0 else { return nil }
        return CPULoad(
            total: Double(busy) / Double(all),
            user: Double(user) / Double(all),
            system: Double(system) / Double(all),
            cores: cores
        )
    }
}
