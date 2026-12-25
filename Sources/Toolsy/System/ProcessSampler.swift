import Darwin
import Foundation
import os
import ToolsyShared

/// A process by pid and start time: pids are reused, the pair is not.
nonisolated struct ProcessKey: Hashable, Codable, Sendable {
    var pid: pid_t
    /// `ri_proc_start_abstime` for the user's processes. Only root may read that of another user's process, so
    /// theirs is `p_starttime` in microseconds since 1970.
    var start: UInt64
}

/// Whose a program is and what it is to Toolsy, which decides what may be done to it. The names are part of the ids of
/// groups, which are saved (`ProcessRules.id`).
nonisolated enum ProcessRole: String, Sendable {
    /// An app of the user's.
    case app
    /// A program of the user's outside any app: a command line tool, a script, a server.
    case program
    /// A part of macOS running as the user (the Dock, a system agent). Left alone.
    case system
    /// A process of another user: root, a system daemon, another account. Toolsy has no say over it.
    case otherUser
    /// Toolsy itself and what its mods run.
    case toolsy

    /// Whether the user can slow it down, quit or stop it from Toolsy.
    var isControllable: Bool { self == .app || self == .program }
}

/// One process of a group.
nonisolated struct ProcessMember: Identifiable, Hashable, Sendable {
    var key: ProcessKey
    /// The executable's path, or the process name when the path cannot be read.
    var executable: String
    var parent: pid_t
    /// When it started.
    var started: Date?
    /// Physical footprint in bytes; nil for another user's process.
    var memory: UInt64?
    /// CPU use since the previous sample: 100 = one core fully busy.
    var cpu: Double
    /// What its CPU use took since the previous sample, in watts; nil where this Mac or its owner does not tell.
    var power: Double?
    /// It outlived whatever started it: a server a closed terminal or a finished script left behind. Never true for
    /// what launchd starts by itself, nor for the main process of an app.
    var isLeftRunning = false
    /// The kernel's short name of the process. One that has another by now runs another program than this one.
    var shortName = ""

    var id: ProcessKey { key }
}

/// One process in one sample.
nonisolated struct ProcessReading: Sendable {
    var key: ProcessKey
    var identity: ProcessIdentity
    /// `ri_phys_footprint`, what Activity Monitor's Memory column shows; nil for another user's process, which
    /// only root can measure.
    var footprint: UInt64?
    /// User plus system time, in mach absolute time units.
    var cpuTime: UInt64
    /// What it has taken so far, in nanojoules: 0 on a Mac that does not measure it, nil for another user's process.
    var energy: UInt64?
    var parent: pid_t = 0
    /// It was started as a program (`ProcessFacts.hasExecuted`).
    var hasExecuted = true
}

/// One group of the latest sample, before the app adds what only the main thread knows (running
/// applications, names, icons).
nonisolated struct ProcessGroupReading: Sendable, Equatable {
    enum Kind: Hashable, Sendable {
        /// Everything inside one outermost `.app` bundle, plus the XPC services it is responsible for.
        case bundle(String)
        /// Every process outside apps that runs one program in one role. Another user's processes are here whatever bundle
        /// they run from.
        case program(ProgramName, role: ProcessRole)
    }

    var kind: Kind
    var role: ProcessRole
    /// The footprints of its processes; nil when none of them could be measured.
    var memory: UInt64?
    /// 100 = one core busy all the time since the previous sample.
    var cpu = 0.0
    /// The watts of its processes; nil when none of them could be measured.
    var power: Double?
    var members: [ProcessMember] = []

    var pids: [pid_t] { members.map(\.key.pid) }

    mutating func add(_ member: ProcessMember) {
        if let footprint = member.memory {
            memory = (memory ?? 0) + footprint
        }
        cpu += member.cpu
        if let watts = member.power {
            power = (power ?? 0) + watts
        }
        members.append(member)
    }
}

/// Groups processes into what a person thinks of as one app. Pure, so the rules can be tested on
/// made-up processes.
nonisolated enum ProcessGrouping {
    /// Pure-Swift last path component without `NSString` bridging.
    static func executableName(of path: String) -> String {
        var trimmed = Substring(path)
        while trimmed.count > 1, trimmed.last == "/" {
            trimmed = trimmed.dropLast()
        }
        if let slash = trimmed.lastIndex(of: "/") {
            let name = trimmed[trimmed.index(after: slash)...]
            return name.isEmpty ? String(trimmed) : String(name)
        }
        return String(trimmed)
    }

    /// `/Applications/Foo.app/Contents/Frameworks/Foo Helper.app/Contents/MacOS/Foo Helper` → `/Applications/Foo.app`.
    static func outermostBundle(of path: String) -> String? {
        guard path.hasPrefix("/") else { return nil }
        var prefix = ""
        for component in path.split(separator: "/").dropLast() {
            prefix += "/" + component
            if component.hasSuffix(".app") { return prefix }
        }
        return nil
    }

    static func isXPCService(_ path: String) -> Bool {
        path.contains(".xpc/")
    }

    /// The process whose group and role a process shares. Plain child processes are never attributed to their
    /// parent: a compiler started from a terminal is not the terminal.
    private static func owner(of process: ProcessReading, among processes: [ProcessKey: ProcessReading]) -> ProcessIdentity {
        if let responsible = process.identity.responsible, responsible != process.key,
           let owner = processes[responsible] {
            // One step only: the responsible process's own group, never its responsible process's.
            return owner.identity
        }
        return process.identity
    }

    /// Watts are nanojoules per nanosecond. Nil for a process that was not there before or whose use is not told.
    static func power(from before: UInt64?, to now: UInt64?, nanoseconds: Double) -> Double? {
        guard let before, let now, nanoseconds > 0 else { return nil }
        return now > before ? Double(now - before) / nanoseconds : 0
    }

    /// `previous` holds each process's CPU time at `elapsed` mach time units ago; processes missing
    /// from it started since then, so all their CPU time falls into the interval. `previousEnergy` holds what each had taken
    /// then, `nanoseconds` ago.
    static func groups(_ processes: [ProcessReading], previous: [ProcessKey: UInt64], elapsed: UInt64,
                       previousEnergy: [ProcessKey: UInt64] = [:], nanoseconds: Double = 0) -> [ProcessGroupReading] {
        let hasResponsible = processes.contains { $0.identity.responsible != nil }
        let byKey: [ProcessKey: ProcessReading] = hasResponsible
            ? Dictionary(processes.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
            : [:]
        var groups: [ProcessGroupReading.Kind: ProcessGroupReading] = [:]
        groups.reserveCapacity(processes.count)
        for process in processes {
            let owner = hasResponsible ? owner(of: process, among: byKey) : process.identity
            let before = previous[process.key] ?? 0
            let used = process.cpuTime > before ? process.cpuTime - before : 0
            groups[owner.kind, default: ProcessGroupReading(kind: owner.kind, role: owner.role)].add(ProcessMember(
                key: process.key, executable: process.identity.executable, parent: process.parent,
                started: process.identity.started, memory: process.footprint,
                // CPU time and the interval are both in mach time units, so the timebase cancels out.
                cpu: elapsed > 0 ? Double(used) / Double(elapsed) * 100 : 0,
                power: power(from: previousEnergy[process.key], to: process.energy, nanoseconds: nanoseconds),
                isLeftRunning: ProcessRules.isLeftRunning(process), shortName: process.identity.shortName
            ))
        }
        return groups.values.map { group in
            guard case .bundle(let app) = group.kind, group.members.contains(where: \.isLeftRunning),
                  ProcessRules.isRunning(app: app, group.members) else { return group }
            var group = group
            for index in group.members.indices { group.members[index].isLeftRunning = false }
            return group
        }
    }

    /// The CPU time of each of `processes` when the previous sample was taken at `previousTime`, given what that
    /// sample listed (`previous`). A process it did not list started since, so all its CPU time is recent; but
    /// one that started before it and was not listed then (it changed user, or listing raced its start) must not
    /// count its whole life, and counts from now on. `previousTime` is in the unit of the processes' start.
    static func baseline(of processes: [ProcessReading], previous: [ProcessKey: UInt64], previousTime: UInt64) -> [ProcessKey: UInt64] {
        guard processes.contains(where: { $0.key.start < previousTime && previous[$0.key] == nil }) else {
            return previous
        }
        var merged = previous
        for process in processes where process.key.start < previousTime && merged[process.key] == nil {
            merged[process.key] = process.cpuTime
        }
        return merged
    }
}

/// What `ps -A -o pid=,time=` prints. `ps` is setuid root: unlike libproc it reads the CPU time of every
/// user's processes.
nonisolated enum PSOutput {
    struct Line: Equatable, Sendable {
        var pid: pid_t
        /// User plus system time, in hundredths of a second.
        var centiseconds: UInt64
    }

    /// Lines that do not read as one are skipped.
    static func lines(_ text: String) -> [Line] {
        var text = text
        return text.withUTF8 { buffer in
            var result: [Line] = []
            forEachRow(in: buffer) { pid, timeSlice in
                guard let time = centiseconds(timeSlice) else { return }
                result.append(Line(pid: pid, centiseconds: time))
            }
            return result
        }
    }

    /// Streams each valid two-column `pid time` row directly over raw UTF-8 bytes without allocating substrings.
    /// The caller can filter on `pid` before parsing `timeSlice` with `centiseconds(_:)`.
    static func forEachRow(
        in buffer: UnsafeBufferPointer<UInt8>,
        _ body: (pid_t, Slice<UnsafeBufferPointer<UInt8>>) -> Void
    ) {
        let count = buffer.count
        var index = 0
        while index < count {
            var lineEnd = index
            while lineEnd < count && buffer[lineEnd] != 0x0A { // '\n'
                lineEnd += 1
            }
            defer { index = lineEnd + 1 }

            var pos = index
            while pos < lineEnd && buffer[pos] == 0x20 { pos += 1 } // ' '
            if pos == lineEnd { continue }

            let pidStart = pos
            while pos < lineEnd && buffer[pos] != 0x20 { pos += 1 }
            guard let pid = parsePID(buffer[pidStart..<pos]) else { continue }

            while pos < lineEnd && buffer[pos] == 0x20 { pos += 1 }
            if pos == lineEnd { continue }

            let timeStart = pos
            while pos < lineEnd && buffer[pos] != 0x20 { pos += 1 }
            let timeEnd = pos

            while pos < lineEnd && buffer[pos] == 0x20 { pos += 1 }
            // Reject rows with extra columns.
            guard pos == lineEnd else { continue }

            body(pid, buffer[timeStart..<timeEnd])
        }
    }

    /// `[[days-]hours:]minutes:seconds.hundredths`, minutes going past 59 without hours: "0:15.34", "125:03.07".
    static func centiseconds(_ field: Substring) -> UInt64? {
        var copy = field
        return copy.withUTF8 { buffer in
            centiseconds(buffer[buffer.startIndex..<buffer.endIndex])
        }
    }

    static func centiseconds(_ bytes: Slice<UnsafeBufferPointer<UInt8>>) -> UInt64? {
        let start = bytes.startIndex
        let end = bytes.endIndex
        guard start < end else { return nil }

        var clockStart = start
        var days: UInt64 = 0
        if let dash = findByte(0x2D, in: bytes, from: start, to: end) { // '-'
            guard let count = parseUInt64(bytes[start..<dash]) else { return nil }
            days = count
            clockStart = dash + 1
        }

        guard let firstColon = findByte(0x3A, in: bytes, from: clockStart, to: end) else { return nil } // ':'
        let hours: UInt64
        let minutes: UInt64
        let secStart: Int
        if let secondColon = findByte(0x3A, in: bytes, from: firstColon + 1, to: end) {
            // Reject more than two colons.
            guard findByte(0x3A, in: bytes, from: secondColon + 1, to: end) == nil,
                  let h = parseUInt64(bytes[clockStart..<firstColon]),
                  let m = parseUInt64(bytes[(firstColon + 1)..<secondColon]) else { return nil }
            hours = h
            minutes = m
            secStart = secondColon + 1
        } else {
            guard let m = parseUInt64(bytes[clockStart..<firstColon]) else { return nil }
            hours = 0
            minutes = m
            secStart = firstColon + 1
        }

        guard let dot = findByte(0x2E, in: bytes, from: secStart, to: end), // '.'
              end - (dot + 1) == 2,
              let wholeSeconds = parseUInt64(bytes[secStart..<dot]),
              let hundredths = parseUInt64(bytes[(dot + 1)..<end]) else { return nil }

        let totalCentiseconds =
            (((UInt128(days) * 24 + UInt128(hours)) * 60 + UInt128(minutes)) * 60 + UInt128(wholeSeconds)) * 100
            + UInt128(hundredths)
        guard totalCentiseconds <= UInt128(UInt64.max) else { return nil }
        return UInt64(totalCentiseconds)
    }

    private static func findByte(_ target: UInt8, in bytes: Slice<UnsafeBufferPointer<UInt8>>, from start: Int, to end: Int) -> Int? {
        var i = start
        while i < end {
            if bytes[i] == target { return i }
            i += 1
        }
        return nil
    }

    private static func parseUInt64(_ slice: Slice<UnsafeBufferPointer<UInt8>>) -> UInt64? {
        guard !slice.isEmpty else { return nil }
        var value: UInt64 = 0
        for byte in slice {
            guard byte >= 0x30 && byte <= 0x39 else { return nil }
            let (shifted, overflow1) = value.multipliedReportingOverflow(by: 10)
            let (next, overflow2) = shifted.addingReportingOverflow(UInt64(byte - 0x30))
            if overflow1 || overflow2 { return nil }
            value = next
        }
        return value
    }

    private static func parsePID(_ slice: Slice<UnsafeBufferPointer<UInt8>>) -> pid_t? {
        guard let value = parseUInt64(slice), value <= UInt64(pid_t.max) else { return nil }
        return pid_t(value)
    }
}

/// Reads the processes of the Mac off the main thread, one sample at a time. libproc describes only the user's
/// own processes to a process that is not root: for another user's (root, a system daemon, another account) it
/// refuses CPU time and footprint alike. On request the CPU time of those is read from `ps`, at the cost of a
/// short-lived process per sample; their footprint stays unknown.
actor ProcessSampler {
    private let identification: ProcessIdentification
    private var identities: [ProcessKey: ProcessIdentity] = [:]
    private var previousCPU: [ProcessKey: UInt64] = [:]
    private var previousEnergy: [ProcessKey: UInt64] = [:]
    private var previousTime: UInt64?
    /// When the previous sample listed other users' processes, and their CPU times then.
    private var previousOtherUsers: (time: UInt64, wallTime: UInt64, cpu: [ProcessKey: UInt64])?
    private var isFailureReported = false
    /// Actor-owned reusable syscall buffers (grow only on overflow / ENOMEM).
    private var pidBuffer: [pid_t] = []
    private var kinfoBuffer: [kinfo_proc] = []
    private var pathBuffer = [CChar](repeating: 0, count: Int(4 * MAXPATHLEN))

    private static let logger = Logger(subsystem: ToolsyPaths.bundleIdentifier, category: "processes")

    init(toolsy: ToolsyPresence = ToolsyPresence()) {
        identification = ProcessIdentification(toolsy: toolsy)
    }

    /// The groups since the previous call. `startingOver` forgets the previous call and only records the
    /// baseline for CPU use, returning nil. With `includingOtherUsers` the processes of other users are in groups
    /// of their own, once two samples in a row have listed them: CPU use is the change between two listings.
    func sample(startingOver: Bool = false, includingOtherUsers: Bool = false) async -> [ProcessGroupReading]? {
        // The only suspension, before anything of the sampler is read: a sample that ends after its task was
        // cancelled changes nothing.
        let listing = includingOtherUsers ? await listOtherUsers() : nil
        if Task.isCancelled { return nil }
        if startingOver { previousTime = nil }
        let now = mach_absolute_time()
        let (processes, others) = readProcesses(otherUsers: listing?.processes ?? [], at: now)
        let previousOthers = previousOtherUsers
        defer {
            previousCPU = Self.cpuTimes(of: processes)
            previousEnergy = Self.energies(of: processes)
            previousOtherUsers = listing.map { ($0.time, $0.wallTime, Self.cpuTimes(of: others)) }
            previousTime = now
        }
        guard let previousTime else { return nil }
        let ownElapsed = now > previousTime ? now - previousTime : 0
        var groups = ProcessGrouping.groups(
            processes, previous: ProcessGrouping.baseline(of: processes, previous: previousCPU, previousTime: previousTime),
            elapsed: ownElapsed, previousEnergy: previousEnergy,
            nanoseconds: Double(ownElapsed) * Double(Self.timebase.numer) / Double(Self.timebase.denom)
        )
        if let listing, let previousOthers {
            let otherElapsed = listing.time > previousOthers.time ? listing.time - previousOthers.time : 0
            groups += ProcessGrouping.groups(
                others, previous: ProcessGrouping.baseline(of: others, previous: previousOthers.cpu, previousTime: previousOthers.wallTime),
                elapsed: otherElapsed
            )
        }
        return groups
    }

    private static func cpuTimes(of processes: [ProcessReading]) -> [ProcessKey: UInt64] {
        Dictionary(processes.map { ($0.key, $0.cpuTime) }, uniquingKeysWith: { first, _ in first })
    }

    /// What each process has taken so far. Nothing on a Mac that does not measure it, where every process says 0.
    private static func energies(of processes: [ProcessReading]) -> [ProcessKey: UInt64] {
        guard processes.contains(where: { ($0.energy ?? 0) > 0 }) else { return [:] }
        let known = processes.compactMap { process in process.energy.map { (process.key, $0) } }
        return Dictionary(known, uniquingKeysWith: { first, _ in first })
    }

    /// How long a program is given to become what it stays, before it is looked at a second and last time.
    private static let settling = machTime(centiseconds: 1_000)

    /// The user's processes, and the processes of other users from `listing` with what is known of them.
    private func readProcesses(otherUsers listing: [ListedProcess],
                               at now: UInt64) -> (own: [ProcessReading], others: [ProcessReading]) {
        let pidCount = ProcessFacts.listUserProcesses(into: &pidBuffer)
        var readings: [ProcessReading] = []
        readings.reserveCapacity(pidCount)
        var newcomers: [ProcessIdentification.Newcomer] = []
        for index in 0..<pidCount {
            let pid = pidBuffer[index]
            // Without either it has ended meanwhile.
            guard pid > 0, let usage = Self.usage(of: pid), let facts = ProcessFacts(of: pid) else { continue }
            let key = ProcessKey(pid: pid, start: usage.ri_proc_start_abstime)
            let known = identities[key]
            let isSettled = now > key.start && now - key.start > Self.settling
            let identity: ProcessIdentity
            if let known, ProcessIdentification.isCurrent(known, shortName: facts.shortName, isSettled: isSettled) {
                identity = known
            } else {
                guard let executable = executable(of: pid) else { continue }
                identity = ProcessIdentity(executable: executable)
                newcomers.append(.init(index: readings.count, facts: facts, known: known, isSettled: isSettled))
            }
            readings.append(ProcessReading(
                key: key, identity: identity, footprint: usage.ri_phys_footprint,
                cpuTime: usage.ri_user_time + usage.ri_system_time, energy: usage.ri_energy_nj,
                parent: facts.parent, hasExecuted: facts.hasExecuted
            ))
        }
        identification.identify(newcomers, in: &readings, executable: executable)
        var fresh: [ProcessKey: ProcessIdentity] = [:]
        fresh.reserveCapacity(readings.count + listing.count)
        for reading in readings {
            fresh[reading.key] = reading.identity
        }
        var others: [ProcessReading] = []
        others.reserveCapacity(listing.count)
        for process in listing {
            let identity: ProcessIdentity
            if let known = identities[process.key], known.shortName == process.name {
                identity = known
            } else {
                identity = .ofAnotherUser(executable: executable(of: process.key.pid) ?? process.name, shortName: process.name,
                                          started: Date(timeIntervalSince1970: Double(process.key.start) / 1_000_000))
            }
            fresh[process.key] = identity
            others.append(ProcessReading(key: process.key, identity: identity, footprint: nil, cpuTime: process.cpuTime,
                                         parent: process.parent))
        }
        // Only processes that still exist stay cached.
        identities = fresh
        return (readings, others)
    }

    // MARK: Other users

    private struct ListedProcess {
        var key: ProcessKey
        /// The kernel's name of the process, for when its path cannot be read.
        var name: String
        var parent: pid_t
        /// In mach absolute time units.
        var cpuTime: UInt64
    }

    /// `time` and `wallTime` (microseconds since 1970) were taken as `ps` started.
    private struct OtherUsersListing {
        var time: UInt64
        var wallTime: UInt64
        var processes: [ListedProcess]
    }

    private static let psRequest = ProcessRunner.Request(
        executable: URL(filePath: "/bin/ps"), arguments: ["-A", "-o", "pid=,time="],
        // The decimal point of the time column follows the locale.
        environment: ["LC_ALL": "C"], timeout: 2
    )

    /// Every process of another user with its CPU time, as `ps` reports it. Nil when that failed; a failure is
    /// logged once until listing works again.
    private func listOtherUsers() async -> OtherUsersListing? {
        let time = mach_absolute_time()
        var now = timeval()
        gettimeofday(&now, nil)
        let failure: String
        do {
            let result = try await ProcessRunner.run(Self.psRequest)
            if !result.succeeded {
                failure = result.timedOut ? "ps timed out"
                    : "ps exited with status \(result.exitCode): \(String(decoding: result.stderr, as: UTF8.self))"
            } else if let count = kernelProcessCount() {
                isFailureReported = false
                return OtherUsersListing(time: time, wallTime: Self.microseconds(now),
                                         processes: otherUsersProcesses(in: result.stdout, kernelCount: count))
            } else {
                failure = "the kernel's table of processes cannot be read"
            }
        } catch is CancellationError {
            return nil
        } catch {
            failure = error.localizedDescription
        }
        if !isFailureReported {
            isFailureReported = true
            Self.logger.error("other users' processes cannot be listed: \(failure, privacy: .public)")
        }
        return nil
    }

    /// The processes of other users among those `ps` printed. `kinfoBuffer` is read after `ps` ran, so it knows every
    /// process `ps` listed that still runs.
    private func otherUsersProcesses(in stdout: Data, kernelCount: Int) -> [ListedProcess] {
        let user = getuid(), app = getpid()
        var kernelIndex: [pid_t: Int] = [:]
        kernelIndex.reserveCapacity(kernelCount / 2)
        for index in 0..<kernelCount {
            let info = kinfoBuffer[index]
            if info.kp_eproc.e_ucred.cr_uid != user {
                let pid = info.kp_proc.p_pid
                if kernelIndex[pid] == nil {
                    kernelIndex[pid] = index
                }
            }
        }
        var listed: [ListedProcess] = []
        listed.reserveCapacity(kernelIndex.count)
        stdout.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            PSOutput.forEachRow(in: bytes) { pid, timeSlice in
                guard let index = kernelIndex[pid] else { return }
                guard let centiseconds = PSOutput.centiseconds(timeSlice) else { return }
                let info = kinfoBuffer[index]
                let name = withUnsafeBytes(of: info.kp_proc.p_comm) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
                // `ps` lists itself, as a process of root.
                guard info.kp_eproc.e_ppid != app || name != "ps" else { return }
                listed.append(ListedProcess(
                    key: ProcessKey(pid: pid, start: Self.microseconds(info.kp_proc.p_un.__p_starttime)),
                    name: name,
                    parent: info.kp_eproc.e_ppid,
                    cpuTime: Self.machTime(centiseconds: centiseconds)
                ))
            }
        }
        return listed
    }

    /// The kernel's table of every process, which unlike libproc tells anyone who started each one, when, and as
    /// which user. Reuses `kinfoBuffer` so steady-state reads take one syscall and no heap allocation.
    private func kernelProcessCount() -> Int? {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_ALL]
        if kinfoBuffer.isEmpty {
            var size = 0
            guard sysctl(&mib, u_int(mib.count), nil, &size, nil, 0) == 0 else { return nil }
            kinfoBuffer = [kinfo_proc](repeating: kinfo_proc(), count: size / MemoryLayout<kinfo_proc>.size + 32)
        }
        for _ in 0..<3 {
            var size = kinfoBuffer.count * MemoryLayout<kinfo_proc>.size
            let result = kinfoBuffer.withUnsafeMutableBytes {
                sysctl(&mib, u_int(mib.count), $0.baseAddress, &size, nil, 0)
            }
            if result == 0 {
                return size / MemoryLayout<kinfo_proc>.size
            }
            guard errno == ENOMEM else { return nil }
            var needed = 0
            guard sysctl(&mib, u_int(mib.count), nil, &needed, nil, 0) == 0 else { return nil }
            let target = max(needed / MemoryLayout<kinfo_proc>.size + 32, kinfoBuffer.count * 2)
            kinfoBuffer = [kinfo_proc](repeating: kinfo_proc(), count: target)
        }
        return nil
    }

    private static func microseconds(_ time: timeval) -> UInt64 {
        UInt64(max(time.tv_sec, 0)) * 1_000_000 + UInt64(max(time.tv_usec, 0))
    }

    private static let timebase: mach_timebase_info_data_t = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return info
    }()

    /// Hundredths of a second in mach absolute time units, the unit of the user's processes' CPU time.
    private static func machTime(centiseconds: UInt64) -> UInt64 {
        let scaled = UInt128(centiseconds) * 10_000_000 * UInt128(timebase.denom)
        let ticks = scaled / UInt128(timebase.numer)
        return ticks > UInt128(UInt64.max) ? UInt64.max : UInt64(ticks)
    }

    // MARK: libproc

    /// Whether this Mac measures what each process takes. An Intel Mac says 0 for all, the running Toolsy included.
    static let tellsEnergy = usage(of: getpid()).map { $0.ri_energy_nj > 0 } ?? false

    /// The key of a running process of this user; nil when there is none with this pid.
    static func key(of pid: pid_t) -> ProcessKey? {
        usage(of: pid).map { ProcessKey(pid: pid, start: $0.ri_proc_start_abstime) }
    }

    private static func usage(of pid: pid_t) -> rusage_info_v6? {
        var info = rusage_info_v6()
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            // proc_pid_rusage takes the buffer as `rusage_info_t *` (a pointer to void *) for historical
            // reasons; the kernel writes the flavor's struct there.
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V6, $0) }
        }
        return result == 0 ? info : nil
    }

    private func executable(of pid: pid_t) -> String? {
        let length = pathBuffer.withUnsafeMutableBytes { raw -> Int32 in
            guard let base = raw.baseAddress else { return 0 }
            let maxBytes = UInt32(raw.count)
            let pathLength = proc_pidpath(pid, base, maxBytes)
            if pathLength > 0 { return pathLength }
            return proc_name(pid, base, maxBytes)
        }
        guard length > 0 else { return nil }
        pathBuffer[min(Int(length), pathBuffer.count - 1)] = 0
        return pathBuffer.withUnsafeBytes { raw in
            let text = String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
            return text.isEmpty ? nil : text
        }
    }
}
