import CryptoKit
import Foundation
import Observation
import ToolsyShared

/// Whether a mod can run its privileged commands, and if not, what is missing.
public enum AdministratorAccess: Sendable, Equatable {
    /// The mod has no privileged commands.
    case notNeeded
    /// The helper is not installed (`.notInstalled`) or must be updated (`.needsUpdate`).
    case helperUnavailable(HelperStatus)
    /// The helper holds no approval of the mod's current files; only installing the mod again from a
    /// package gives it one. `modified`: the helper approved other files under this id, so the installed
    /// ones were changed after the mod was installed.
    case notApproved(modified: Bool)
    case granted
}

/// One installed mod: its manifest, its state and everything it runs. Obtained from `ModStore.mods`.
///
/// Commands of a mod run strictly one after another in the order they were started. After the mod was
/// removed or replaced (or the store shut down) every operation is ignored.
@MainActor @Observable
public final class Mod: Identifiable {
    static let cacheLimit = 512

    public let manifest: ModManifest
    /// The installed copy, `<directories.mods>/<id>/`.
    public let folder: URL
    /// Settings and live state in one flat object; the page is a function of this and `manifest`.
    public internal(set) var state: ModState
    /// From a call to `setEnabled` until its hooks have finished. The switch should be inert meanwhile.
    public internal(set) var isSwitching = false
    public internal(set) var access: AdministratorAccess
    /// The newest runs of the mod's commands and the starts and exits of its service, oldest first; at most
    /// 20. A property of its own, so recording a run does not re-render what reads `state`.
    public internal(set) var recentRuns: [CommandRun] = []
    /// Names of the commands executing or waiting for their turn; buttons show a spinner for them.
    public internal(set) var runningCommands: Set<String> = []
    /// Widget ids of this mod whose `when` expression currently evaluates to false.
    public internal(set) var hiddenWidgets: Set<String> = []

    public nonisolated var id: String { manifest.id }

    /// Whether the mod has a main switch; mods without one are passive widgets.
    public var hasSwitch: Bool { manifest.lifecycle.hasToggle }
    public var isEnabled: Bool { state[ReservedStateKey.enabled]?.boolValue ?? false }
    public var status: String? { state[ReservedStateKey.status]?.stringValue }
    public var level: ModLevel? { state[ReservedStateKey.level]?.stringValue.flatMap(ModLevel.init(rawValue:)) }
    public var error: String? { state[ReservedStateKey.error]?.stringValue }

    enum Phase {
        case active
        /// Removal hooks are running: no schedule, no automatic refresh, no service.
        case removing
        /// Replaced, removed or shut down.
        case closed
    }

    enum Work: Equatable {
        case command(String, event: ModEvent, key: String?, value: JSONValue?)
        case switchOn, switchOff

        var isSwitch: Bool {
            self == .switchOn || self == .switchOff
        }
    }

    /// Who reported the current `error`; decides what may clear it (MOD_FORMAT.md, "Errors").
    enum ErrorSource {
        /// A command the user started: the switch, a button, a bound control.
        case user
        /// The automatic refresh.
        case refresh
        case service
        /// A command started by a system event (`lifecycle.events`).
        case event
    }

    struct Job {
        var work: Work
        /// Commands the user did not start skip silently when access is missing instead of raising an error.
        var origin = ErrorSource.user
        var waiters: [CheckedContinuation<Bool, Never>] = []

        var commandName: String? {
            if case .command(let name, _, _, _) = work { name } else { nil }
        }

        var isSwitch: Bool { work.isSwitch }
    }

    struct SliderKey: Hashable {
        let key: String
        let command: String
    }

    @ObservationIgnored var phase = Phase.active
    @ObservationIgnored var queue: [Job] = []
    @ObservationIgnored var currentJob: Job?
    /// Recorded samples per chart-bound key; see `history(of:)`.
    var histories: [String: DoubleRingBuffer] = [:]
    @ObservationIgnored var errorSource: ErrorSource?
    /// Templates, expressions and value formats of the manifest by source text, parsed on first use.
    /// Views render them on every change of state; nil marks text that does not parse.
    @ObservationIgnored var templates: [String: ModTemplate?] = [:]
    @ObservationIgnored var expressions: [String: ModExpression?] = [:]
    @ObservationIgnored var valueFormats: [String: ModValueFormat?] = [:]
    @ObservationIgnored var runCount = 0

    /// SHA-256 of the `mod.json` bytes this instance was loaded from.
    let manifestDigest: SHA256.Digest
    @ObservationIgnored let directories: ToolsyDirectories
    @ObservationIgnored let privileged: any PrivilegedExecuting
    /// The language the mod is shown in, which commands are told as `TOOLSY_LOCALE`.
    @ObservationIgnored let locale: String?
    @ObservationIgnored let timing: EngineTiming
    @ObservationIgnored let accessMayHaveChanged: @MainActor () -> Void
    @ObservationIgnored let notify: @MainActor (ModNotification) -> Void
    /// The commands of the instance this one replaced. They may still be finishing (a privileged command
    /// cannot be stopped), and commands of a mod never overlap, so this instance's first command waits.
    @ObservationIgnored var predecessorWork: Task<Void, Never>?
    /// Chart-bound key → the largest `points` among the charts showing it.
    @ObservationIgnored let historyLimits: [String: Int]
    /// `(key, command)` of live sliders, whose pending runs collapse to the latest value.
    @ObservationIgnored let liveSliders: Set<SliderKey>
    /// Bound keys of live sliders, whose settings disk writes are coalesced.
    @ObservationIgnored let liveSliderKeys: Set<String>
    /// `(id, when)` of widgets whose visibility depends on a `when` expression.
    @ObservationIgnored let conditionalWidgets: [(id: String, expression: String)]
    @ObservationIgnored var pendingSave: Task<Void, Never>?
    @ObservationIgnored var hasPendingSave = false
    @ObservationIgnored var worker: Task<Void, Never>?
    @ObservationIgnored var isPanelVisible = false
    /// The user has the mod's value where it is seen while the panel is closed (`ModStore.watchedMods`).
    @ObservationIgnored var isWatched = false
    @ObservationIgnored var refreshTimer: Task<Void, Never>?

    @ObservationIgnored var service: (process: ServiceProcess, events: Task<Void, Never>, started: ContinuousClock.Instant)?
    /// A scheduled (re)start of the service: crash backoff or the settings debounce.
    @ObservationIgnored var pendingServiceStart: Task<Void, Never>?
    /// Monotonic token identifying the current `pendingServiceStart` owner.
    @ObservationIgnored var serviceStartToken: UInt64 = 0
    /// The stop in progress, so concurrent stoppers all wait for the process to be gone.
    @ObservationIgnored var serviceTermination: Task<Void, Never>?
    @ObservationIgnored var nextBackoff: Double = 1
    /// Delays (unscaled seconds) of the recent crash restarts, newest last; lets tests observe the backoff.
    @ObservationIgnored var restartDelays: [Double] = []
    /// When the last restart for changed files happened or is scheduled to happen.
    @ObservationIgnored var lastFileRestart: ContinuousClock.Instant?

    init(
        manifest: ModManifest,
        manifestDigest: SHA256.Digest,
        folder: URL,
        saved: PersistedState,
        directories: ToolsyDirectories,
        privileged: any PrivilegedExecuting,
        locale: String? = nil,
        timing: EngineTiming,
        after predecessorWork: Task<Void, Never>? = nil,
        accessMayHaveChanged: @escaping @MainActor () -> Void,
        notify: @escaping @MainActor (ModNotification) -> Void
    ) {
        self.manifest = manifest
        self.manifestDigest = manifestDigest
        self.folder = folder
        self.directories = directories
        self.privileged = privileged
        self.locale = locale
        self.timing = timing
        self.predecessorWork = predecessorWork
        self.accessMayHaveChanged = accessMayHaveChanged
        self.notify = notify
        var state = saved.settings
        state[ReservedStateKey.enabled] = .bool(saved.enabled)
        self.state = state
        access = manifest.requiresPrivileges ? .helperUnavailable(.notInstalled) : .notNeeded

        var limits: [String: Int] = [:]
        var live: Set<SliderKey> = []
        var liveKeys: Set<String> = []
        for control in manifest.allControls {
            switch control.kind {
            case .chart(let chart):
                for series in chart.series {
                    limits[series.bind] = max(limits[series.bind] ?? 0, chart.points)
                }
            case .slider(let slider) where slider.live:
                liveKeys.insert(slider.bind)
                if let command = slider.command {
                    live.insert(SliderKey(key: slider.bind, command: command))
                }
            default:
                break
            }
        }
        var conditional: [(id: String, expression: String)] = []
        for widget in manifest.widgets {
            if let when = widget.when {
                conditional.append((widget.id, when))
            }
            guard let chart = widget.chart else { continue }
            for series in chart.series {
                limits[series.bind] = max(limits[series.bind] ?? 0, chart.points)
            }
        }
        historyLimits = limits
        liveSliders = live
        liveSliderKeys = liveKeys
        conditionalWidgets = conditional
        self.hiddenWidgets = computeHiddenWidgets(for: state)
    }

    // MARK: - Operations

    /// Flips the main switch: `on` runs `enable` and then starts the service; off stops the service and
    /// runs `disable`. Returns when done. Ignored without a switch, while a switch change is in flight,
    /// or when the switch already is in that position.
    public func setEnabled(_ on: Bool) async {
        guard phase == .active, hasSwitch, !isSwitching, on != isEnabled else { return }
        flushPendingSave()
        await submit(on ? .switchOn : .switchOff)
    }

    /// Stores a control's new value. A declared setting is saved and restarts the service; with `command`
    /// that command runs next with `TOOLSY_KEY`/`TOOLSY_VALUE` set. A `null` value removes the key.
    /// The keys the host manages (`enabled`, `status`, `level`, `error`) are not bindable and are ignored.
    public func setValue(_ value: JSONValue, for key: String, command: String? = nil) {
        guard phase == .active, !ReservedStateKey.all.contains(key) else { return }
        merge([key: value], debounceSave: liveSliderKeys.contains(key))
        if let command {
            enqueue(Job(work: .command(command, event: .command, key: key, value: value)))
        }
    }

    /// Runs a command as a button or list row does; returns when it has finished.
    public func run(_ command: String, key: String? = nil, value: JSONValue? = nil) async {
        guard phase == .active else { return }
        await submit(.command(command, event: .command, key: key, value: value))
    }

    public func dismissError() {
        setState(ReservedStateKey.error, to: nil)
        errorSource = nil
    }

    /// Renders a template of this mod's manifest against the current state.
    public func render(_ template: String) -> String {
        // Static literals never need caching or `@Observable` state tracking.
        guard Self.containsPlaceholderOpen(template) else { return template }
        let compiled: ModTemplate?
        if let cached = templates[template] {
            compiled = cached
        } else {
            if templates.count >= Self.cacheLimit {
                templates.removeAll(keepingCapacity: true)
            }
            // Manifests are checked at install and load, so their templates always parse; other text stays as is.
            compiled = try? ModTemplate(template)
            templates[template] = compiled
        }
        return compiled?.render(state) ?? template
    }

    /// Evaluates a `when` / `disabled` expression of this mod's manifest against the current state.
    public func evaluate(_ expression: String) -> Bool {
        compiledExpression(expression)?.evaluate(state) ?? false
    }

    func compiledExpression(_ expression: String) -> ModExpression? {
        if let cached = expressions[expression] {
            return cached
        }
        if expressions.count >= Self.cacheLimit {
            expressions.removeAll(keepingCapacity: true)
        }
        // Checked at install and load like templates; anything that does not parse counts as false.
        let compiled = try? ModExpression(expression)
        expressions[expression] = compiled
        return compiled
    }

    /// Compiles and caches a `ModValueFormat` filter chain (e.g. a gauge or chart `format`).
    public func valueFormat(_ chain: String) -> ModValueFormat? {
        if let cached = valueFormats[chain] {
            return cached
        }
        if valueFormats.count >= Self.cacheLimit {
            valueFormats.removeAll(keepingCapacity: true)
        }
        let compiled = try? ModValueFormat(chain)
        valueFormats[chain] = compiled
        return compiled
    }

    /// What a chart series bound to `key` plots: an array of numbers held by the key as is, otherwise the
    /// numbers patches delivered for it, oldest first, at most the largest `points` of the charts showing it.
    public func history(of key: String) -> [Double] {
        if let array = state[key]?.arrayValue {
            return array.compactMap(\.numberValue)
        }
        return histories[key]?.elements() ?? []
    }

    // MARK: - Driven by the store

    /// Starts what an enabled mod keeps running: the service and a background refresh schedule.
    func activate(panelVisible: Bool, watched: Bool) {
        isPanelVisible = panelVisible
        isWatched = watched
        reconcile()
    }

    /// Queues the command the mod runs for `event`, if it has one and is on (a mod without a switch always
    /// is; one whose switch is changing is neither). A run of that command already waiting is enough; a
    /// privileged one is skipped silently while administrator access is missing.
    func handle(_ event: ModSystemEvent) {
        guard phase == .active, !hasSwitch || (isEnabled && !isSwitching), let name = manifest.lifecycle.events[event] else { return }
        if manifest.commands[name]?.privileged == true, missingAccess != nil { return }
        guard !queue.contains(where: { $0.commandName == name }) else { return }
        enqueue(Job(work: .command(name, event: event.commandEvent, key: nil, value: nil), origin: .event))
    }

    /// Developer mode saw files of the mod other than `mod.json` change: a running service restarts so it
    /// runs the new code, at most once per `fileRestartInterval`.
    func filesChanged() {
        guard phase == .active, service != nil || pendingServiceStart != nil else { return }
        let now = timing.now()
        // A restart still to come starts the service after these changes too.
        if let last = lastFileRestart, last > now { return }
        let wait = lastFileRestart.map { max(.zero, timing.fileRestartInterval - $0.duration(to: now)) } ?? .zero
        lastFileRestart = now + wait
        restartService(after: wait)
    }

    /// Whether the mod is in normal operation: not being removed, not closed.
    var isActive: Bool { phase == .active }

    /// The commands still running or waiting, so a successor can wait for them; nil when there are none.
    /// An instance that has run nothing yet still owes its successor the wait for its own predecessor.
    var unfinishedWork: Task<Void, Never>? { worker ?? predecessorWork }

    var missingAccess: PrivilegedError? {
        switch access {
        case .granted, .notNeeded: nil
        case .helperUnavailable(let status): .helperUnavailable(status)
        case .notApproved: .notApproved(modID: id)
        }
    }

    func panelVisibilityChanged(_ visible: Bool) {
        isPanelVisible = visible
        if visible {
            requestRefresh()
        }
        updateRefreshSchedule()
    }

    func watchChanged(_ watched: Bool) {
        guard watched != isWatched else { return }
        isWatched = watched
        if watched, !hasSwitch || isEnabled {
            requestRefresh()
        }
        updateRefreshSchedule()
    }

    func setAccess(_ newAccess: AdministratorAccess) {
        let previous = access
        guard previous != newAccess else { return }
        access = newAccess
        if newAccess == .granted {
            switch previous {
            case .helperUnavailable, .notApproved:
                if isStaleAccessError(error) {
                    dismissError()
                }
            case .notNeeded, .granted:
                break
            }
        }
    }

    private func isStaleAccessError(_ message: String?) -> Bool {
        guard let message else { return false }
        return message == PrivilegedError.helperUnavailable(.notInstalled).localizedDescription
            || message == PrivilegedError.helperUnavailable(.needsUpdate).localizedDescription
            || message == PrivilegedError.notApproved(modID: id).localizedDescription
    }

    /// Switches the mod off (running `disable`) and runs `uninstall`. Throws the mod's error when a hook
    /// fails, unless `force`; the mod then stays as it was.
    func runRemovalHooks(force: Bool) async throws {
        guard phase == .active else {
            throw EngineError("\(manifest.name) is already being removed.")
        }
        phase = .removing
        updateRefreshSchedule()
        // Queued behind any switch change still in flight, so a mod being switched on is switched off again.
        if hasSwitch {
            if await !submit(.switchOff), !force {
                throw abortRemoval()
            }
        }
        if let uninstall = manifest.lifecycle.uninstall,
           await !submit(.command(uninstall, event: .uninstall, key: nil, value: nil)), !force {
            throw abortRemoval()
        }
    }

    /// Returns a mod whose removal failed to normal operation and gives the reason. A mod closed meanwhile
    /// (Toolsy quitting, a reload) stays closed: its hooks failed because of that, and it must not start
    /// its service again beside whatever replaced it.
    func abortRemoval() -> EngineError {
        if phase == .removing {
            phase = .active
            reconcile()
        }
        return EngineError(error ?? "\(manifest.name) could not be removed.")
    }

    /// Stops everything without running any hook: on quit, before the files are replaced, after removal.
    func close() async {
        flushPendingSave()
        phase = .closed
        pendingSave?.cancel()
        pendingSave = nil
        refreshTimer?.cancel()
        refreshTimer = nil
        let pending = queue
        queue = []
        syncRunningCommands()
        for job in pending {
            job.waiters.forEach { $0.resume(returning: false) }
        }
        // Cancelling the worker kills the command it is running.
        worker?.cancel()
        await stopService()
    }

    private static func containsPlaceholderOpen(_ text: String) -> Bool {
        var sawBrace = false
        for byte in text.utf8 {
            if byte == 0x7B {
                if sawBrace { return true }
                sawBrace = true
            } else {
                sawBrace = false
            }
        }
        return false
    }
}
