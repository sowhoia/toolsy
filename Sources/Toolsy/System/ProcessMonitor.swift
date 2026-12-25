import AppKit
import Observation

/// What a person thinks of as one app: every process inside one `.app` bundle (a browser and its
/// helpers) together with the XPC services macOS holds it responsible for, or all processes outside
/// apps that run the same program.
struct ProcessGroup: Identifiable, Equatable {
    /// Names the app or program for good, also in the settings: see `ProcessRules.id`.
    let id: String
    /// The running application's localised name, the bundle's display name, or what the program is called (`ProgramNaming`).
    var name: String
    var icon: NSImage?
    /// Physical footprint of all its processes in bytes, as Activity Monitor's Memory column; nil for another
    /// user's process, which only root can measure.
    var memory: UInt64?
    /// CPU use since the previous sample, in Activity Monitor's unit: 100 = one core fully busy.
    var cpu: Double
    var processCount: Int
    /// A regular app other than Toolsy and Finder: one with a Quit command a person would choose.
    var canQuit: Bool
    /// The process of the group's running application, if it has one. A program outside apps can be one too: a script that
    /// opens a window.
    var applicationPID: pid_t?
    var role: ProcessRole = .app
    /// What runs the program when that is not the program itself: "node" for "vite". Nil for anything else.
    var interpreter: String?
    /// What its CPU use took since the previous sample, in watts; nil where that is not told.
    var power: Double?
    /// Its processes, the one holding the most memory first.
    var members: [ProcessMember] = []
}

/// The apps and programs of the Mac by memory, CPU use and energy, for the memory and CPU details: the current
/// user's, and while a CPU list wants them also those of other users (WindowServer, mds_stores, backupd…), ranked
/// by CPU only.
///
/// Demand-driven like `SystemMonitor`: it samples only between `start(for:)` and `stop(for:)`, which are
/// counted, so several views can want it at once, and only while the panel is visible (a view in a
/// closed panel is not told it disappeared). Samples are taken off the main thread every `interval`
/// seconds; the groups of the last one are kept when sampling stops.
@Observable
final class ProcessMonitor {
    /// Every group of the latest sample, in no particular order. Empty until the first sample after
    /// the first `start()`.
    private(set) var groups: [ProcessGroup] = []

    @ObservationIgnored private let sampler: ProcessSampler
    @ObservationIgnored private let interval: TimeInterval
    /// The lists on screen, by what they rank.
    @ObservationIgnored private var demand: [ProcessMeasure: Int] = [:]
    @ObservationIgnored private var isPanelVisible = false
    @ObservationIgnored private(set) var isSampling = false
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var sampling: Task<Void, Never>?
    /// Display name and icon of each group in the latest sample, by its id. They do not change while the
    /// group runs, and each lookup reads the file system; a new image every sample would also make the
    /// lists draw every icon again.
    @ObservationIgnored private var looks: [String: Look] = [:]
    @ObservationIgnored private var sampleHandlers: [([ProcessGroup]) -> Void] = []

    init(panel: PanelState, interval: TimeInterval = 2.5, toolsy: ToolsyPresence = ToolsyPresence()) {
        self.interval = interval
        sampler = ProcessSampler(toolsy: toolsy)
        panel.addVisibilityHandler { [weak self] visible in
            self?.isPanelVisible = visible
            self?.updateSampling()
        }
    }

    isolated deinit {
        stop()
    }

    private func stop() {
        isSampling = false
        timer?.invalidate()
        timer = nil
        sampling?.cancel()
        sampling = nil
    }

    /// A list ranking by `measure` is on screen. Other users' processes are listed only while a CPU list is,
    /// as they cost a run of `ps` per sample and have no memory to rank.
    func start(for measure: ProcessMeasure) {
        demand[measure, default: 0] += 1
        // Their CPU use is measured between two listings. A CPU list that takes over from a memory list still
        // sampled starts over, so they are in its first rows, as when sampling starts.
        updateSampling(startingOver: measure == .cpu && demand[.cpu] == 1)
    }

    func stop(for measure: ProcessMeasure) {
        guard let count = demand[measure], count > 0 else {
            assertionFailure("ProcessMonitor.stop(for:) without a matching start(for:)")
            return
        }
        demand[measure] = count - 1
        updateSampling()
    }

    /// The running application of a group, unless it has quit since the group was sampled and its pid was given to another.
    static func application(of group: ProcessGroup) -> NSRunningApplication? {
        guard let pid = group.applicationPID, pid > 1, let application = NSRunningApplication(processIdentifier: pid),
              !application.isTerminated else { return nil }
        let isTheSame = group.id.hasPrefix("/")
            // An app nested in the group's is another app.
            ? application.bundleURL?.path == group.id
            : group.members.contains { $0.key.pid == pid && $0.key == ProcessSampler.key(of: pid) }
        return isTheSame ? application : nil
    }

    /// Which of the applications among a group's processes the group is named for and Quit would quit. For
    /// a bundle that is the app whose bundle it is, the one with a Dock icon if several are (an app and its
    /// login item). An app nested inside another (Simulator in Xcode) is part of the outer app's group and
    /// adds to its numbers, but neither names it nor is what the group's Quit means.
    static func owner<Application>(
        ofBundle path: String, among candidates: [Application],
        bundlePath: (Application) -> String?, isRegular: (Application) -> Bool
    ) -> Application? {
        let own = candidates.filter { bundlePath($0) == path }
        return own.first(where: isRegular) ?? own.first
    }

    // MARK: Sampling

    /// `handler` gets the groups of every sample. For what must keep up with the processes while somebody looks at them, such
    /// as `ProcessControl.follow`.
    func addSampleHandler(_ handler: @escaping (_ groups: [ProcessGroup]) -> Void) {
        sampleHandlers.append(handler)
    }

    private func updateSampling(startingOver: Bool = false) {
        let wanted = demand.values.contains { $0 > 0 } && isPanelVisible
        guard wanted != isSampling || wanted && startingOver else { return }
        isSampling = wanted
        timer?.invalidate()
        timer = nil
        sampling?.cancel()
        sampling = nil
        if wanted {
            // The first sample only records CPU times; the first groups follow shortly after it.
            sample(startingOver: true, thenWait: 0.5)
        }
    }

    private func sample(startingOver: Bool = false, thenWait delay: TimeInterval) {
        let includingOtherUsers = demand[.cpu, default: 0] > 0
        sampling = Task { [weak self, sampler] in
            let readings = await sampler.sample(startingOver: startingOver, includingOtherUsers: includingOtherUsers)
            guard let self, !Task.isCancelled, self.isSampling else { return }
            if let readings { self.publish(readings) }
            self.sampling = nil
            self.schedule(after: delay)
        }
    }

    private func schedule(after delay: TimeInterval) {
        let timer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isSampling else { return }
                self.sample(thenWait: self.interval)
            }
        }
        timer.tolerance = delay * 0.2
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private static let rowIconSize = NSSize(width: 20, height: 20)

    private func publish(_ readings: [ProcessGroupReading]) {
        groups = describe(readings)
        for handler in sampleHandlers { handler(groups) }
    }

    /// The groups of a sample with what only the main thread knows: running applications, names, icons. Also for a
    /// sample taken elsewhere, such as the overload guard's while the panel is closed.
    func describe(_ readings: [ProcessGroupReading]) -> [ProcessGroup] {
        var applications: [pid_t: NSRunningApplication] = [:]
        for application in NSWorkspace.shared.runningApplications {
            applications[application.processIdentifier] = application
        }
        var seen: [String: Look] = [:]
        seen.reserveCapacity(looks.count)
        let described = readings.map { reading in
            let id = ProcessRules.id(of: reading.kind)
            let application = Self.application(of: reading, among: applications)
            let look = looks[id] ?? Look(of: reading, application: application)
            // A program's is kept only once it has an icon: a process can become an application after it started.
            if look.icon != nil { seen[id] = look }
            var members = reading.members.sorted { ($0.memory ?? 0, $1.key.pid) > ($1.memory ?? 0, $0.key.pid) }
            // What has a window or a place in the Dock is not forgotten by anyone.
            for index in members.indices where members[index].isLeftRunning {
                members[index].isLeftRunning = applications[members[index].key.pid]?.activationPolicy != .regular
            }
            var name = look.name, interpreter: String?
            switch reading.kind {
            case .bundle: name = application?.localizedName ?? look.name
            // A program registers with its title as its name, which can be all it was called with, secrets included.
            case .program(let program, _): interpreter = program.interpreter
            }
            return ProcessGroup(
                id: id,
                name: name,
                icon: look.icon,
                memory: reading.memory,
                cpu: reading.cpu,
                processCount: members.count,
                canQuit: reading.role != .toolsy && application.map(Self.canQuit) == true,
                applicationPID: application?.processIdentifier,
                role: reading.role,
                interpreter: interpreter,
                power: reading.power,
                members: members
            )
        }
        looks = seen
        return described
    }

    /// The running application a group is named for and that its Quit quits.
    private static func application(of reading: ProcessGroupReading,
                                    among applications: [pid_t: NSRunningApplication]) -> NSRunningApplication? {
        switch reading.kind {
        case .bundle(let path):
            owner(ofBundle: path, among: reading.members.compactMap { applications[$0.key.pid] },
                  bundlePath: { $0.bundleURL?.path }, isRegular: { $0.activationPolicy == .regular })
        case .program(_, role: .otherUser):
            // Some are registered as background applications of this session too; they are never quit.
            nil
        case .program:
            // The one with a window. Among several with one, Quit could not say which it means.
            onlyApplication(among: reading.members.compactMap { applications[$0.key.pid] }, of: reading.members.count)
        }
    }

    private static func onlyApplication(among candidates: [NSRunningApplication], of count: Int) -> NSRunningApplication? {
        let regular = candidates.filter { $0.activationPolicy == .regular }
        return regular.count == 1 ? regular[0] : count == 1 ? candidates.first : nil
    }

    private struct Look {
        var name: String
        var icon: NSImage?

        init(of reading: ProcessGroupReading, application: NSRunningApplication?) {
            switch reading.kind {
            case .bundle(let path):
                name = ProcessMonitor.bundleName(atPath: path)
                icon = NSWorkspace.shared.icon(forFile: path)
            case .program(let program, let role):
                name = program.name
                // Of the app it is packed as (`ProcessRules.package`), its helpers lying deeper inside, or the one macOS gives a
                // program with a window.
                let wrapper = role == .otherUser ? nil
                    : reading.members.compactMap { ProcessRules.wrapper(of: $0.executable) }.min { $0.count < $1.count }
                icon = wrapper.map(NSWorkspace.shared.icon(forFile:)) ?? application?.icon?.copy() as? NSImage
            }
            icon?.size = ProcessMonitor.rowIconSize
        }
    }

    /// The name Finder shows for an app, without the extension it adds when it is set to show them all.
    static func bundleName(atPath path: String) -> String {
        let name = FileManager.default.displayName(atPath: path)
        return name.lowercased().hasSuffix(".app") ? String(name.dropLast(4)) : name
    }

    /// Regular apps only: background apps and agents have no Quit command a person would choose. Toolsy
    /// quits from its own menu, and Finder is relaunched by the system at once.
    static func canQuit(_ application: NSRunningApplication) -> Bool {
        application.activationPolicy == .regular
            && application.processIdentifier != getpid()
            && application.bundleIdentifier != "com.apple.finder"
            && !application.isTerminated
    }
}
