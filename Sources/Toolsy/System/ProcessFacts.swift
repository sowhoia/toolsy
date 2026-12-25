import Darwin
import Foundation

/// What the kernel tells about one process besides what it uses of the Mac: whose it is, what started it, what state it is
/// in. `ProcessSampler` reads it with every sample, `ProcessControl` again right before it acts.
nonisolated struct ProcessFacts: Equatable, Sendable {
    var parent: pid_t
    /// The process that leads its process group: a shell's job, or a program with all it started.
    var processGroup: pid_t
    var user: uid_t
    /// The first 16 bytes of the name it was started by. A process that starts another program in its place (`exec`) keeps
    /// its pid and start time, and this is what changes.
    var shortName: String
    /// In the background state (`PRIO_DARWIN_BG`) another process can put it in, whoever did. Not the one a program chooses
    /// for itself, as Spotlight's do, which has a flag of its own.
    var isInBackground: Bool
    /// It was started as a program, and is not a copy its starter made of itself to go on without a terminal (`tmux`).
    var hasExecuted: Bool

    init(parent: pid_t, processGroup: pid_t, user: uid_t, shortName: String, isInBackground: Bool = false,
         hasExecuted: Bool = true) {
        self.parent = parent
        self.processGroup = processGroup
        self.user = user
        self.shortName = shortName
        self.isInBackground = isInBackground
        self.hasExecuted = hasExecuted
    }

    /// Nil when there is no such process, or it has ended and only waits for its parent to take note.
    init?(of pid: pid_t) {
        var info = proc_bsdshortinfo()
        let size = Int32(MemoryLayout<proc_bsdshortinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDT_SHORTBSDINFO, 0, &info, size) == size else { return nil }
        parent = pid_t(bitPattern: info.pbsi_ppid)
        processGroup = pid_t(bitPattern: info.pbsi_pgid)
        user = info.pbsi_uid
        // All 16 bytes can be taken, with no zero behind them.
        shortName = withUnsafeBytes(of: info.pbsi_comm) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        isInBackground = info.pbsi_flags & UInt32(PROC_FLAG_EXT_DARWINBG) != 0
        hasExecuted = info.pbsi_flags & UInt32(PROC_FLAG_EXEC) != 0
    }

    /// Puts the pids of the user's processes at the start of `buffer` and returns how many there are. The buffer grows as
    /// needed, and one that is used again costs no allocation.
    static func listUserProcesses(into buffer: inout [pid_t]) -> Int {
        let user = getuid(), type = UInt32(PROC_UID_ONLY)
        if buffer.isEmpty {
            let needed = proc_listpids(type, user, nil, 0)
            guard needed > 0 else { return 0 }
            // With room for processes started since.
            buffer = [pid_t](repeating: 0, count: Int(needed) / MemoryLayout<pid_t>.size + 64)
        }
        for _ in 0..<3 {
            let bytes = buffer.withUnsafeMutableBytes { proc_listpids(type, user, $0.baseAddress, Int32($0.count)) }
            guard bytes > 0 else { return 0 }
            let count = Int(bytes) / MemoryLayout<pid_t>.size
            if count < buffer.count { return count }
            buffer = [pid_t](repeating: 0, count: buffer.count * 2)
        }
        return 0
    }

    // MARK: Looked up once

    /// The executable's path; nil when it cannot be read, as when the file is gone.
    static func executable(of pid: pid_t) -> String? {
        withUnsafeTemporaryAllocation(of: UInt8.self, capacity: Int(4 * MAXPATHLEN)) { buffer in
            let length = proc_pidpath(pid, buffer.baseAddress, UInt32(buffer.count))
            return length > 0 ? String(decoding: buffer.prefix(Int(length)), as: UTF8.self) : nil
        }
    }

    /// When a process of the user started, by the clock.
    static func started(_ pid: pid_t) -> Date? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size, info.pbi_start_tvsec > 0 else { return nil }
        return Date(timeIntervalSince1970: Double(info.pbi_start_tvsec) + Double(info.pbi_start_tvusec) / 1_000_000)
    }

    static func workingDirectory(of pid: pid_t) -> String? {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        let path = withUnsafeBytes(of: info.pvi_cdir.vip_path) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        return path.isEmpty ? nil : path
    }

    /// Whether launchd itself started the process: an app opened from the Dock, a launch agent. Its being the parent does
    /// not tell, as it takes in every process whose parent has ended. Nil when the kernel does not say.
    static func isStartedByLaunchd(_ pid: pid_t) -> Bool? {
        guard let launchd = launchdVersion, let starter = versions(of: pid)?.starter, starter != 0 else { return nil }
        return starter == launchd
    }

    private static let launchdVersion: Int32? = versions(of: 1).flatMap { $0.own != 0 ? $0.own : nil }

    /// The version of a pid, which no two processes share, and that of the process that started it, which stays what it was
    /// when the starter has ended. From `PROC_PIDUNIQIDENTIFIERINFO`, which is in no public header; a kernel without it or
    /// without the second value leaves zeros, which `isStartedByLaunchd` takes for "unknown".
    private static func versions(of pid: pid_t) -> (own: Int32, starter: Int32)? {
        let flavour: Int32 = 17, size = 56
        return withUnsafeTemporaryAllocation(byteCount: size, alignment: 8) { buffer in
            guard proc_pidinfo(pid, flavour, 0, buffer.baseAddress, Int32(size)) == Int32(size) else { return nil }
            return (buffer.load(fromByteOffset: 32, as: Int32.self), buffer.load(fromByteOffset: 36, as: Int32.self))
        }
    }

    // MARK: Responsibility

    private typealias ResponsibilityFunction = @convention(c) (pid_t) -> pid_t

    /// `responsibility_get_pid_responsible_for_pid` is exported by libsystem but declared in no public
    /// header, so it is looked up at run time; without it XPC services form groups of their own.
    private static let responsibility: ResponsibilityFunction? = {
        // RTLD_DEFAULT, which Swift does not import: search every loaded image.
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid") else {
            return nil
        }
        return unsafeBitCast(symbol, to: ResponsibilityFunction.self)
    }()

    /// The process macOS holds responsible for another: the app an XPC service serves, the terminal a command was typed in.
    /// Nil when that is the process itself, which it also becomes once the one responsible for it has ended.
    static func responsiblePID(for pid: pid_t) -> pid_t? {
        guard let responsible = responsibility?(pid), responsible > 0, responsible != pid else { return nil }
        return responsible
    }
}
