import Darwin

/// How much a process wanted to run since the previous sample. Its CPU use does not tell that on an overloaded Mac:
/// where a hundred threads share ten cores, a program that would keep all ten busy gets no more of them than one that
/// needs a moment now and then.
nonisolated struct ProcessDemand: Equatable, Sendable {
    /// The CPU time it got, in cores.
    var cpu: Double
    /// Its threads that ran or waited for a core, on average: its part of the Mac's load average. Never less than `cpu`.
    var threads: Double
    /// It runs below normal priority, so it gives way to everything else by itself: niced, or in the background state
    /// that macOS, `taskpolicy` or Toolsy put it in.
    var yields: Bool
}

/// Reads the demand of the user's processes, off the main thread. The kernel counts for every process how long its
/// threads have been runnable (`ri_runnable_time`), so nothing is missed, however rarely it is read. It counts a wait when
/// that is over: a thread that has not got a core since the previous sample shows up in a later one.
actor DemandSampler {
    /// The counters of a process, all in mach absolute time units, as is `time`, when they were read.
    struct Counters: Equatable, Sendable {
        var time: UInt64
        var cpu: UInt64
        var runnable: UInt64
    }

    private var previous: [ProcessKey: Counters] = [:]
    /// When the previous sample was begun; nil before the first one.
    private var previousTime: UInt64?

    /// The demand since the previous call. `startingOver` forgets that one and only records a baseline, returning nil.
    func sample(startingOver: Bool = false) -> [ProcessKey: ProcessDemand]? {
        let began = mach_absolute_time()
        let since = startingOver ? nil : previousTime
        var current: [ProcessKey: Counters] = [:]
        var demands: [ProcessKey: ProcessDemand] = [:]
        for pid in Self.pids() {
            guard let (key, counters) = Self.counters(of: pid) else { continue }  // exited meanwhile
            current[key] = counters
            guard let since, let (cpu, threads) = Self.demand(from: previous[key], to: counters, startedAt: key.start,
                                                              previousSample: since) else { continue }
            demands[key] = ProcessDemand(cpu: cpu, threads: threads, yields: threads > 0 && Self.yields(pid))
        }
        previous = current
        previousTime = began
        return since == nil ? nil : demands
    }

    /// The average between two readings of a process. One that started since the previous sample is averaged over its own
    /// age: a build is made of compilers that live for a second or two, and what counts is how many cores they want while
    /// there is one after another of them. One that is older but was not in the previous sample (it changed user, or
    /// listing raced its start) has no demand that can be told yet.
    static func demand(from before: Counters?, to now: Counters, startedAt start: UInt64,
                       previousSample: UInt64) -> (cpu: Double, threads: Double)? {
        if before == nil, start < previousSample { return nil }
        let from = before ?? Counters(time: start, cpu: 0, runnable: 0)
        guard now.time > from.time else { return nil }
        let elapsed = Double(now.time - from.time)
        let cpu = now.cpu > from.cpu ? Double(now.cpu - from.cpu) / elapsed : 0
        let threads = now.runnable > from.runnable ? Double(now.runnable - from.runnable) / elapsed : 0
        // The two counters are not read in the same instant; a running thread is a runnable one.
        return (cpu, max(cpu, threads))
    }

    // MARK: libproc

    private static func pids() -> [pid_t] {
        let stride = MemoryLayout<pid_t>.stride
        // With room for processes started between the two calls.
        let expected = Int(proc_listpids(UInt32(PROC_UID_ONLY), getuid(), nil, 0)) / stride + 64
        var pids = [pid_t](repeating: 0, count: max(expected, 64))
        let bytes = pids.withUnsafeMutableBytes {
            proc_listpids(UInt32(PROC_UID_ONLY), getuid(), $0.baseAddress, Int32($0.count))
        }
        return pids.prefix(max(0, Int(bytes)) / stride).filter { $0 > 0 }
    }

    private static func counters(of pid: pid_t) -> (ProcessKey, Counters)? {
        var usage = rusage_info_v4()
        let result = withUnsafeMutablePointer(to: &usage) { pointer in
            // proc_pid_rusage is declared to take a pointer to a pointer; the kernel writes the flavor's struct there.
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
        }
        guard result == 0 else { return nil }
        let cpu = usage.ri_user_time + usage.ri_system_time
        return (ProcessKey(pid: pid, start: usage.ri_proc_start_abstime),
                Counters(time: mach_absolute_time(), cpu: cpu, runnable: usage.ri_runnable_time))
    }

    /// The priority of a process nobody changed (the kernel's `BASEPRI_DEFAULT`). In the background state it is 4.
    private static let normalPriority: Int32 = 31

    private static func yields(_ pid: pid_t) -> Bool {
        var info = proc_taskinfo()
        let size = Int32(MemoryLayout<proc_taskinfo>.size)
        return proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &info, size) == size && info.pti_priority < normalPriority
    }
}
