import Darwin
import Synchronization

/// A running program of the user's, as far as it can be in the way of a clean-up.
nonisolated struct RunningProgram: Hashable, Sendable {
    /// Where the app is that it belongs to; nil for a program outside any app.
    let bundle: String?
    /// The name of its executable: "node", "cargo".
    let name: String

    init(executable: String) {
        bundle = ProcessGrouping.outermostBundle(of: executable)
        name = ProcessGrouping.executableName(of: executable)
    }
}

/// Which of the user's programs are at work in which files, as of one moment. What those files are is for this type
/// alone: it answers who works below a folder and never in which file, so that nobody can show or log it.
nonisolated struct FileUse: Sendable {
    /// All of the user's programs, whatever they work on.
    let programs: Set<RunningProgram>
    private let uses: [Use]

    struct Use: Hashable, Sendable {
        /// As the kernel spells it.
        let path: String
        let program: RunningProgram
    }

    init(programs: Set<RunningProgram>, uses: [Use]) {
        self.programs = programs.union(uses.map(\.program))
        self.uses = uses
    }

    /// Who has a file open below `folder` or runs from there, among the files `matters` says count; it is given their
    /// paths as seen from the folder, which is empty for the folder itself.
    func programs(below folder: String, where matters: (Substring) -> Bool = { _ in true }) -> Set<RunningProgram> {
        var programs: Set<RunningProgram> = []
        for use in uses where !programs.contains(use.program) && use.path.utf8.starts(with: folder.utf8) {
            let rest = use.path.utf8.dropFirst(folder.utf8.count)
            // `/a/bc` is not below `/a/b`.
            guard rest.isEmpty || rest.first == UInt8(ascii: "/") else { continue }
            if matters(Substring(rest.dropFirst())) { programs.insert(use.program) }
        }
        return programs
    }

    /// The running programs with one of these executables' names.
    func programs(named names: Set<String>) -> Set<RunningProgram> {
        names.isEmpty ? [] : programs.filter { names.contains($0.name) }
    }

    /// Whether a part of the app at `bundle` runs, the app itself or a helper in it.
    func isRunning(appAt bundle: String) -> Bool {
        programs.contains { $0.bundle == bundle }
    }

    /// Asks every process of the user what it has open below `root`, listens at, has mapped into its memory, runs from or
    /// stands in.
    /// Files elsewhere are forgotten at once. Toolsy's own process is left out: it has open what it is looking through.
    static func read(below root: String) -> FileUse {
        var reader = ProcessFileReader(root: root)
        var programs: Set<RunningProgram> = []
        var uses: Set<Use> = []
        for process in reader.processes() where process != getpid() {
            // Gone meanwhile, or on its way out.
            guard let executable = reader.executable(of: process) else { continue }
            let program = RunningProgram(executable: executable)
            programs.insert(program)
            reader.forEachFile(of: process, executable: executable) { uses.insert(Use(path: $0, program: program)) }
        }
        return FileUse(programs: programs, uses: Array(uses))
    }
}

/// Asks who uses which files, and remembers the answer for a while: asking every program takes a tenth of a second of
/// processor time.
nonisolated final class FileUseMemory: Sendable {
    private let last = Mutex<(root: String, use: FileUse, read: ContinuousClock.Instant)?>(nil)
    private let read: @Sendable (_ root: String) -> FileUse

    init(read: @escaping @Sendable (_ root: String) -> FileUse) {
        self.read = read
    }

    /// Who works below `root`, as it was at most `age` ago.
    func use(below root: String, notOlderThan age: Duration) -> FileUse {
        last.withLock { last in
            if let last, last.root == root, ContinuousClock.now - last.read < age { return last.use }
            // Counted from the beginning: a program may be missed that opens its file while the others are being asked.
            let begin = ContinuousClock.now
            let use = read(root)
            last = (root, use, begin)
            return use
        }
    }

    /// Nobody needs to know any longer who had which file open.
    func forget() {
        last.withLock { $0 = nil }
    }
}

/// Reads from the kernel which files a process uses. The structures it fills are over a kilobyte each and reused.
private nonisolated struct ProcessFileReader {
    /// With a slash at the end: what a path has to begin with.
    private let prefix: [CChar]
    private var descriptors: [proc_fdinfo] = []

    init(root: String) {
        prefix = Array((root + "/").utf8CString.dropLast())
    }

    func processes() -> [pid_t] {
        let size = Int32(MemoryLayout<pid_t>.stride)
        // Room for those that start meanwhile.
        var processes = [pid_t](repeating: 0, count: Int(max(0, proc_listpids(UInt32(PROC_UID_ONLY), getuid(), nil, 0)) / size) + 64)
        let filled = proc_listpids(UInt32(PROC_UID_ONLY), getuid(), &processes, Int32(processes.count) * size)
        return processes.prefix(Int(max(0, filled) / size)).filter { $0 > 0 }
    }

    func executable(of process: pid_t) -> String? {
        withUnsafeTemporaryAllocation(of: CChar.self, capacity: 4 * Int(MAXPATHLEN)) { buffer in
            proc_pidpath(process, buffer.baseAddress, UInt32(buffer.count)) > 0 ? String(cString: buffer.baseAddress!) : nil
        }
    }

    mutating func forEachFile(of process: pid_t, executable: String, _ body: (String) -> Void) {
        if let path = wanted(executable) { body(path) }
        workingFolders(of: process, body)
        openFiles(of: process, body)
        // What macOS's own programs have mapped are its own libraries; asking them all would double the cost.
        if !Self.isPartOfMacOS(executable) { mappedFiles(of: process, body) }
    }

    private mutating func openFiles(of process: pid_t, _ body: (String) -> Void) {
        let size = Int32(MemoryLayout<proc_fdinfo>.stride)
        let needed = proc_pidinfo(process, PROC_PIDLISTFDS, 0, nil, 0) / size + 32
        if descriptors.count < Int(needed) { descriptors = Array(repeating: proc_fdinfo(), count: Int(needed)) }
        let filled = proc_pidinfo(process, PROC_PIDLISTFDS, 0, &descriptors, Int32(descriptors.count) * size)
        guard filled > 0 else { return }
        var file = vnode_fdinfowithpath(), socket = socket_fdinfo()
        let fileSize = Int32(MemoryLayout<vnode_fdinfowithpath>.size), socketSize = Int32(MemoryLayout<socket_fdinfo>.size)
        for descriptor in descriptors.prefix(Int(filled / size)) {
            if descriptor.proc_fdtype == PROX_FDTYPE_VNODE {
                guard proc_pidfdinfo(process, descriptor.proc_fd, PROC_PIDFDVNODEPATHINFO, &file, fileSize) == fileSize,
                      // Opened to hear about changes only (a file watcher): nothing it could read or write.
                      file.pfi.fi_openflags & UInt32(O_EVTONLY) == 0 else { continue }
                if let path = wanted(in: file.pvip.vip_path) { body(path) }
            } else if descriptor.proc_fdtype == PROX_FDTYPE_SOCKET {
                // Without the file it listens at, nobody finds a program any more. This is the name it was given: it does not
                // change when the file is moved.
                guard proc_pidfdinfo(process, descriptor.proc_fd, PROC_PIDFDSOCKETINFO, &socket, socketSize) == socketSize,
                      socket.psi.soi_kind == SOCKINFO_UN else { continue }
                if let path = wanted(in: socket.psi.soi_proto.pri_un.unsi_addr.ua_sun.sun_path) { body(path) }
            }
        }
    }

    /// Libraries and other files a process has in its memory without keeping them open.
    private func mappedFiles(of process: pid_t, _ body: (String) -> Void) {
        var region = proc_regionwithpathinfo()
        let size = Int32(MemoryLayout<proc_regionwithpathinfo>.size)
        var address: UInt64 = 0
        while proc_pidinfo(process, Self.fileRegions, address, &region, size) == size {
            if let path = wanted(in: region.prp_vip.vip_path) { body(path) }
            let next = region.prp_prinfo.pri_address + region.prp_prinfo.pri_size
            guard next > address else { return }
            address = next
        }
    }

    private func workingFolders(of process: pid_t, _ body: (String) -> Void) {
        var folders = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(process, PROC_PIDVNODEPATHINFO, 0, &folders, size) == size else { return }
        if let path = wanted(in: folders.pvi_cdir.vip_path) { body(path) }
    }

    /// `PROC_PIDREGIONPATHINFO2` of XNU's `proc_info_private.h`, there since long before macOS 15: the next region that a
    /// file backs. The public `PROC_PIDREGIONPATHINFO` stops at every region of memory and takes twenty times as long.
    private static let fileRegions: Int32 = 22

    private static func isPartOfMacOS(_ executable: String) -> Bool {
        ["/System/", "/usr/libexec/", "/usr/sbin/", "/sbin/"].contains(where: executable.hasPrefix)
    }

    /// The path in an array of characters, when it is below the root. Compared as bytes first: of thousands only a few are.
    private func wanted<Characters>(in characters: Characters) -> String? {
        withUnsafeBytes(of: characters) { bytes in
            guard bytes.count >= prefix.count, memcmp(bytes.baseAddress!, prefix, prefix.count) == 0 else { return nil }
            return String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
        }
    }

    private func wanted(_ path: String) -> String? {
        strncmp(path, prefix, prefix.count) == 0 ? path : nil
    }
}
