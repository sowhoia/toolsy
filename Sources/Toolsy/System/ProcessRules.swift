import Darwin
import Foundation
import ToolsyShared

/// Whose a process is and what it belongs to, which decides what the user can do to it. Pure, so that the rules can be
/// tested on made-up processes; what they need to know comes from `ProcessFacts`.
nonisolated enum ProcessRules {
    // MARK: Apps and programs

    /// What an executable inside an `.app` belongs to.
    enum Package: Equatable, Sendable {
        /// The app whose bundle this is.
        case app(String)
        /// A command line tool that only comes packed as an app, by its name.
        case tool(String)
    }

    /// The outermost `.app` an executable lies in, except where that is not what a person would call the app. Nil for a
    /// program outside apps. `responsible` is the executable of the process macOS holds responsible for this one.
    static func package(of executable: String, responsible: () -> String?) -> Package? {
        if isInSimulator(executable) { return .tool("Simulator") }
        guard let bundle = ProcessGrouping.outermostBundle(of: executable), !isFrameworkPython(bundle) else { return nil }
        // git, clang and make of `/usr/bin` run from inside Xcode, whether or not Xcode does. They are part of it only when
        // it runs them; its own apps, such as Instruments, always are.
        let developer = bundle + "/Contents/Developer"
        if executable.hasPrefix(developer + "/") {
            let nested = ProcessGrouping.outermostBundle(of: String(executable.dropFirst(developer.count)))
            if nested.map(isFrameworkPython) ?? true, responsible()?.hasPrefix(bundle + "/Contents/MacOS/") != true { return nil }
        } else if let tool = tool(packedAs: bundle) {
            return .tool(tool)
        }
        return .app(bundle)
    }

    /// A booted simulator is a whole system of some 150 processes, called as on a device, and nobody would look for it behind
    /// `backboardd`. All of them count as one program, the simulators' services on the Mac and the apps in them included, and
    /// the app that shows them too: while it is in front, the devices are what the user works with. Ending them ends
    /// `launchd_sim`, on which the device shuts down in order.
    static func isInSimulator(_ executable: String) -> Bool {
        executable.contains(".simruntime/") || executable.contains("/CoreSimulator/Devices/")
            || executable.contains("/CoreSimulator.framework/") || executable.hasSuffix("/launchd_sim")
            || executable.contains("/Contents/Developer/Applications/Simulator.app/")
    }

    /// The interpreter of Python's framework is packed as `Python.framework/Versions/3.13/Resources/Python.app`.
    private static func isFrameworkPython(_ bundle: String) -> Bool {
        bundle.hasSuffix("/Python.app") && bundle.contains(".framework/")
    }

    /// A tool that keeps each of its versions in a folder of its own below a hidden one, as Claude Code does
    /// (`~/.local/share/claude/versions/2.1.0/claude.app`): nobody opened that as an app, and its path changes with every update.
    private static func tool(packedAs bundle: String) -> String? {
        let folders = bundle.split(separator: "/")
        guard let file = folders.last, folders.contains(where: { $0.hasPrefix(".") }),
              folders.contains(where: ProgramNaming.hasVersion) else { return nil }
        return ProgramNaming.clean(String(file.dropLast(".app".count)))
    }

    /// The `.app` an executable is a main program of, directly in its `Contents/MacOS`.
    static func wrapper(of executable: String) -> String? {
        guard let slash = executable.lastIndex(of: "/") else { return nil }
        let folder = executable[..<slash]
        return folder.hasSuffix(".app/Contents/MacOS") ? String(folder.dropLast("/Contents/MacOS".count)) : nil
    }

    // MARK: Roles

    /// What a process is to Toolsy. `isToolsys` says that it is Toolsy or was started by it (`ToolsyPresence`).
    static func role(of executable: String, isInApp: Bool, isOfAnotherUser: Bool, isToolsys: Bool) -> ProcessRole {
        if isOfAnotherUser { return .otherUser }
        if isToolsys { return .toolsy }
        if isPartOfMacOS(executable) { return .system }
        return isInApp ? .app : .program
    }

    private static let systemFolders = ["/System/", "/usr/libexec/", "/usr/sbin/", "/sbin/", "/Library/Apple/"]

    /// Below the system's folders, yet the user's to run and quit: the apps that come with macOS. Safari is in a volume of
    /// its own, and `/System/Volumes/Data` is where everything of the user's really lies.
    private static let appFolders = [
        "/System/Applications/", "/System/Library/CoreServices/Applications/", "/System/Volumes/Data/",
        "/System/Volumes/Preboot/Cryptexes/App/System/Applications/", "/System/Cryptexes/App/System/Applications/",
    ]

    private static func isPartOfMacOS(_ executable: String) -> Bool {
        systemFolders.contains(where: executable.hasPrefix) && !appFolders.contains(where: executable.hasPrefix)
    }

    // MARK: Ids

    /// The id of a group. The settings keep it as the name of a program that is never to be slowed down, so what it looks
    /// like must not change:
    ///
    /// - An app is the path of its bundle: `/Applications/Safari.app`.
    /// - A program of the user is `program:` and its name, with what runs it in front when that is something else:
    ///   `program:ffmpeg`, `program:node/vite`, `program:node/@angular/cli`.
    /// - What is not the user's to control has the same with `system:`, `otherUser:` or `toolsy:` (`ProcessRole`).
    ///
    /// The names hold no version and no pid (`ProgramNaming`), so an id is the same after a restart or an update.
    static func id(of kind: ProcessGroupReading.Kind) -> String {
        switch kind {
        case .bundle(let path): path
        case .program(let program, let role): "\(role.rawValue):\(program.interpreter.map { $0 + "/" } ?? "")\(program.name)"
        }
    }

    // MARK: Left running

    /// Whether a process outlived what started it. Once its parent has ended launchd is its parent, as it is of all that
    /// launchd starts by itself: the difference is in who started it, and unless the kernel is clear about that the answer
    /// is no. A program that made a copy of itself to go on without a terminal (`tmux`, `ssh-agent`) was meant to stay, and a
    /// simulator always outlives the service that boots it.
    static func isLeftRunning(_ process: ProcessReading) -> Bool {
        process.parent == 1 && process.identity.role.isControllable
            && process.identity.isStartedByLaunchd == false && process.hasExecuted
            && !isInSimulator(process.identity.executable)
    }

    /// The helpers of an app that still runs are not left running, though some detach themselves from it at once (the crash
    /// handler of Chrome and of what is built on it). `members` are the processes of the app's group.
    static func isRunning(app bundle: String, _ members: [ProcessMember]) -> Bool {
        members.contains { $0.executable.hasPrefix(bundle + "/Contents/MacOS/") }
    }
}

/// How to recognise Toolsy and what it runs among the processes of the Mac. A mod can hold up a VPN or keep a disk mounted:
/// what belongs to Toolsy is never slowed down or stopped from its own list.
nonisolated struct ToolsyPresence: Sendable {
    /// The running Toolsy. Everything started by it is Toolsy's.
    let pid: pid_t
    /// Where its mods are, with a slash at the end. What runs from there is Toolsy's even if the Toolsy that started it is
    /// gone.
    private let folders: Set<String>

    init(pid: pid_t = getpid(), dataRoot: URL = ToolsyDirectories.user.root) {
        self.pid = pid
        let path = dataRoot.path(percentEncoded: false)
        var folders: Set<String> = [path]
        // The kernel tells the real path of a file, whatever links lead there.
        if let real = realpath(path, nil) {
            folders.insert(String(cString: real))
            free(real)
        }
        self.folders = Set(folders.map { $0.hasSuffix("/") ? $0 : $0 + "/" })
    }

    /// Whether a file or folder is in Toolsy's data folder, or is that folder.
    func holds(_ path: String) -> Bool {
        folders.contains { path.hasPrefix($0) || path + "/" == $0 }
    }

    /// Whether a bundle is a copy of Toolsy, wherever it lies and whatever it is called there.
    static func isToolsy(bundle path: String) -> Bool {
        access(path + "/Contents/MacOS/Toolsy", F_OK) == 0
            && Bundle(path: path)?.bundleIdentifier == ToolsyPaths.bundleIdentifier
    }
}
