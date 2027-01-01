import AppKit
import Observation
import os
import ToolsyEngine
import ToolsyShared

/// The mod engine as the panel uses it: the store plus the flows that need the user — installing
/// (which, for a mod with administrator commands, is also the user's consent to run them as root),
/// removing, and explaining missing administrator access. One instance lives for the life of the app
/// and is in the SwiftUI environment of every page.
@Observable
final class ModsModel {
    static let logger = Logger(subsystem: ToolsyPaths.bundleIdentifier, category: "mods")

    let store: ModStore
    let directories: ToolsyDirectories

    /// Switch positions the user asked for whose hooks have not finished (or that wait for the helper
    /// update), so the switch shows the requested position with a spinner rather than snapping back.
    private(set) var requestedSwitch: [String: Bool] = [:]
    var removing: Set<String> = []
    var isChangingHelper = false
    /// A file of the install queue is being unpacked, checked or installed.
    var isInstalling = false
    /// Mods being read from their folders again (developer mode).
    private(set) var reloading: Set<String> = []
    /// Which collapsible sections the user folded, for as long as the app runs.
    let sectionFolds = SectionFolds()
    /// The order of the mods, the hidden ones, the list's style and the looks the user gave mods.
    let preferences: ModPreferences
    /// The hidden mods are unfolded at the end of the list, for as long as the app runs, like a mod's sections: the
    /// root page is made anew whenever it is shown again.
    var showsHiddenMods = false

    /// Shows the panel; set by the app delegate. Installing from outside the panel (the menu bar
    /// icon, Finder) needs it on screen for its confirmation.
    @ObservationIgnored var presentPanel: () -> Void = {}
    @ObservationIgnored let panel: PanelState
    @ObservationIgnored let dashboard: DashboardStore
    @ObservationIgnored var pendingInstalls: [URL] = []
    @ObservationIgnored var installLoop: Task<Void, Never>?
    @ObservationIgnored var isStarted = false
    @ObservationIgnored private var startTask: Task<Void, Never>?

    init(store: ModStore, directories: ToolsyDirectories, panel: PanelState, dashboard: DashboardStore) {
        self.store = store
        self.directories = directories
        self.panel = panel
        self.dashboard = dashboard
        preferences = ModPreferences(file: directories.root.appending(path: "ModPreferences.json"))
        watchMenuBarMods()
        panel.addSamplingHandler { [weak self] visible in
            self?.store.isPanelVisible = visible
        }
        panel.addVisibilityHandler { [weak self] visible in
            // Closing the panel answers the open confirmation with Cancel; the rest of the queue goes too.
            if !visible { self?.pendingInstalls.removeAll() }
        }
        panel.addPresentationHandler { [weak self] presented in
            guard let self else { return }
            // Clear the active queue synchronously when an animated close begins so the next queued mod
            // never prompts onto a closing panel, without dropping newly opened files queued outside a loop.
            if !presented, self.installLoop != nil {
                self.pendingInstalls.removeAll()
            }
        }
    }

    // MARK: Lifecycle

    /// Loads the mods and starts what was on, then installs whatever was opened meanwhile.
    func start() {
        guard startTask == nil else { return }
        startTask = Task {
            await store.start()
            // Watching begins once the mods are loaded, so loading them is not taken for an edit.
            store.developerMode = FileManager.default.fileExists(atPath: developerModeFile.path(percentEncoded: false))
            isStarted = true
            startInstallLoop()
        }
    }

    /// Returns once `start()` has loaded the mods.
    func waitUntilStarted() async {
        await startTask?.value
    }

    /// Stops every service, waiting at most `limit`: a mod that hangs must not keep Toolsy from quitting.
    /// Services that outlive it are stopped by the next launch (ARCHITECTURE.md, "Running a mod").
    func shutdown(within limit: Duration) async {
        let store = store
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            var resumed = false
            func finish() {
                guard !resumed else { return }
                resumed = true
                continuation.resume()
            }
            Task { [startTask] in
                // Quitting during the launch: the services being started must be stopped too.
                await startTask?.value
                await store.shutdown()
                finish()
            }
            Task {
                do { try await Task.sleep(for: limit) } catch { return }  // not cancelled: the shutdown task wins
                finish()
            }
        }
    }

    func mod(id: String) -> Mod? {
        store.mod(id: id)
    }

    /// The installed mods in the user's order, hidden ones included.
    var arrangedMods: [Mod] {
        preferences.arranged(store.mods, id: \.id, name: { self.appearance(of: $0).name })
    }

    /// The mods of a list of the root page, in the user's order, hidden ones included but not those whose tile is among the
    /// widgets.
    func mods(in list: ModList) -> [Mod] {
        arrangedMods.filter { preferences.groupID(of: $0.id) == list.id && !isOnDashboard($0) }
    }

    /// What the mod's tile is made of now.
    func surface(of mod: Mod) -> TileSurface {
        let appearance = appearance(of: mod)
        let finish = appearance.finish ?? preferences.tileFinish
        let isOn = mod.hasSwitch && isSwitchedOn(mod)
        return switch finish {
        case .quiet: mod.hasSwitch ? TileSurface(tint: appearance.tint, hasLamp: true, isLit: isOn) : TileSurface()
        case .tinted: TileSurface(finish: finish, tint: appearance.tint, hasLamp: mod.hasSwitch, isLit: isOn)
        // A mod without a switch is never off.
        case .solid, .outline: TileSurface(finish: finish, tint: appearance.tint, hasLamp: mod.hasSwitch, isLit: isOn || !mod.hasSwitch)
        }
    }

    // MARK: The menu bar

    /// What the menu bar shows of the mods the user put there, in the user's order. The value of a mod that is off is not
    /// shown: it would be that of the last time it was on.
    var menuBarReadings: [MenuBarReading] {
        arrangedMods.compactMap { mod in
            guard let style = preferences.menuBar[mod.id] else { return nil }
            let appearance = appearance(of: mod)
            let isOn = !mod.hasSwitch || isSwitchedOn(mod)
            let value = style == .value && isOn ? tileWidget(of: mod).map { mod.render($0.value) } : nil
            return MenuBarReading(name: appearance.name, symbol: appearance.symbol, value: value.flatMap(MenuBarReading.brief), isOn: isOn)
        }
    }

    func setMenuBar(_ style: MenuBarStyle?, of mod: Mod) {
        preferences.setMenuBar(style, of: mod.id)
        watchMenuBarMods()
    }

    /// A value in the menu bar is seen with the panel closed, so its mod keeps it fresh then too.
    func watchMenuBarMods() {
        store.watchedMods = Set(preferences.menuBar.filter { $0.value == .value }.keys)
    }

    // MARK: Using a mod

    /// Whether the mod's switch is on, or, while its hook runs, whether the user asked for it on.
    func isSwitchedOn(_ mod: Mod) -> Bool {
        requestedSwitch[mod.id] ?? mod.isEnabled
    }

    /// Whether the mod can be switched now: not while its switch is changing or the mod is being removed.
    func canSwitch(_ mod: Mod) -> Bool {
        requestedSwitch[mod.id] == nil && !mod.isSwitching && !removing.contains(mod.id)
    }

    /// Gives an installed mod a look of the user's (`ModPreferences.setLook`). A mod that is gone gets none: a name
    /// field closing after the removal would otherwise bring back what the removal forgot.
    func setLook(_ look: ModLook, of mod: Mod) {
        guard store.mod(id: mod.id) != nil else { return }
        preferences.setLook(look, of: mod.id, originalName: mod.manifest.name)
    }

    /// Flips the main switch. When the hook that runs is privileged and the mod lacks access, explains
    /// what is wrong instead (and, after a helper update, flips it).
    func setEnabled(_ mod: Mod, _ on: Bool) {
        guard mod.hasSwitch, !mod.isSwitching, requestedSwitch[mod.id] == nil, on != mod.isEnabled else { return }
        let hook = on ? mod.manifest.lifecycle.enable : mod.manifest.lifecycle.disable
        requestedSwitch[mod.id] = on
        withAccess(to: mod, for: hook) {
            await mod.setEnabled(on)
        } finally: { [self] in
            requestedSwitch[mod.id] = nil
        }
    }

    /// Flips a mod's switch from the menu bar icon's menu. When the hook that would run needs administrator access the
    /// mod lacks, the panel opens on the mod's page first: that is where it is explained and fixed.
    func switchFromMenu(_ mod: Mod) {
        let on = !isSwitchedOn(mod)
        if ModInterface.isPrivileged(on ? mod.manifest.lifecycle.enable : mod.manifest.lifecycle.disable, in: mod.manifest),
           mod.needsAccess {
            showForQuestion(about: mod)
        }
        setEnabled(mod, on)
    }

    /// What a button of a mod does — runs its command, opens its link or copies its text with `copy`, which shows that
    /// it did — after its `confirm` question when it has one. From the menu bar icon's menu (`fromMenu`) a question
    /// needs the panel, which opens on the mod's page for it.
    func press(_ button: ModControl.Button, of mod: Mod, fromMenu: Bool = false, copy: @escaping (String) -> Void) {
        let action: () -> Void
        if let template = button.copy {
            let text = mod.render(template)
            // Nothing to copy yet: copying would only empty the pasteboard.
            guard !text.isEmpty else { return }
            action = { copy(text) }
        } else if let open = button.open, let url = URL(string: open) {  // checked at install: an http(s) URL
            action = { NSWorkspace.shared.open(url) }
        } else if let command = button.command {
            action = { [self] in run(command, value: button.value, of: mod) }
        } else {
            return
        }
        if fromMenu, button.confirm != nil || ModInterface.isPrivileged(button.command, in: mod.manifest) && mod.needsAccess {
            showForQuestion(about: mod)
        }
        guard let question = button.confirm else { return action() }
        panel.confirm(ConfirmationRequest(title: question, confirmTitle: mod.render(button.label),
                                          isDestructive: button.style == .destructive, onConfirm: action))
    }

    /// The mod's quick controls shown now, those whose `when` holds, with their places in its `quick`.
    func shownQuickControls(of mod: Mod) -> [(index: Int, control: ModControl)] {
        mod.manifest.quick.enumerated().filter { mod.isVisible($0.element) }.map { (index: $0.offset, control: $0.element) }
    }

    /// The mods the menu bar icon's menu lists, as the panel lists them but the hidden ones: each with a switch or a quick
    /// control shown now.
    var menuEntries: [ModMenuEntry] {
        func listed(_ place: ModPlace) -> [Mod] {
            preferences.lists.filter { $0.place == place }.flatMap(mods(in:)).filter { !preferences.isHidden($0.id) }
        }
        let ordered = listed(.aboveDashboard) + dashboard.layout.allWidgets.compactMap { $0.id.modTile.flatMap(mod(id:)) }
            + listed(.belowDashboard)
        return ordered.compactMap { mod in
            let quick = shownQuickControls(of: mod).compactMap { menuItem(of: $0.control, at: $0.index, of: mod) }
            guard mod.hasSwitch || !quick.isEmpty else { return nil }
            let appearance = appearance(of: mod)
            return ModMenuEntry(id: mod.id, name: appearance.name, symbol: appearance.symbol,
                                isOn: mod.hasSwitch ? isSwitchedOn(mod) : nil, isBusy: !canSwitch(mod), quick: quick)
        }
    }

    private func menuItem(of control: ModControl, at index: Int, of mod: Mod) -> ModMenuEntry.Quick? {
        let isEnabled = !(control.disabled.map(mod.evaluate) ?? false) && !removing.contains(mod.id)
        switch control.kind {
        case .button(let button):
            // As on the page: nothing to copy yet, or its command still running, and the button waits.
            let waits = button.copy.map { mod.render($0).isEmpty } ?? button.command.map(mod.runningCommands.contains) ?? false
            return ModMenuEntry.Quick(index: index, label: mod.render(button.label), symbol: button.icon, kind: .button,
                                      isEnabled: isEnabled && !waits)
        case .toggle(let toggle):
            return ModMenuEntry.Quick(index: index, label: mod.render(toggle.label), symbol: toggle.icon,
                                      kind: .toggle(isOn: ModInterface.isOn(mod.state[toggle.bind])), isEnabled: isEnabled)
        case .picker(let picker):
            let selected = mod.state[picker.bind]
            let options = ModInterface.options(of: picker, state: mod.state).map {
                ModMenuEntry.Option(label: $0.label, symbol: $0.icon, isSelected: $0.value == selected)
            }
            return ModMenuEntry.Quick(index: index, label: picker.label.map(mod.render) ?? "", symbol: picker.icon,
                                      kind: .picker(options), isEnabled: isEnabled && !options.isEmpty)
        default:
            return nil
        }
    }

    /// Uses a quick control from the menu bar icon's menu: presses a button, flips a toggle, or picks the option at
    /// `option` of a picker. Anything that asks first (a button's `confirm`, missing administrator access) opens the
    /// panel on the mod's page for its question.
    func useQuickControl(at index: Int, option: Int? = nil, of mod: Mod) {
        guard mod.manifest.quick.indices.contains(index), !removing.contains(mod.id) else { return }
        let control = mod.manifest.quick[index]
        guard mod.isVisible(control), !(control.disabled.map(mod.evaluate) ?? false) else { return }
        switch control.kind {
        case .button(let button):
            press(button, of: mod, fromMenu: true) { CopyFeedback().copy($0) }
        case .toggle(let toggle):
            if ModInterface.isPrivileged(toggle.command, in: mod.manifest), mod.needsAccess { showForQuestion(about: mod) }
            setValue(.bool(!ModInterface.isOn(mod.state[toggle.bind])), for: toggle.bind, command: toggle.command, of: mod)
        case .picker(let picker):
            let options = ModInterface.options(of: picker, state: mod.state)
            guard let option, options.indices.contains(option) else { return }
            if ModInterface.isPrivileged(picker.command, in: mod.manifest), mod.needsAccess { showForQuestion(about: mod) }
            setValue(options[option].value, for: picker.bind, command: picker.command, of: mod)
        default:
            break
        }
    }

    /// Opens the panel on the mod's page, for a question asked from the menu bar icon's menu.
    private func showForQuestion(about mod: Mod) {
        // Not `isVisible`: a panel fading out after the click that opened the menu is still visible, and would close
        // over the question.
        // The window may be minimised or behind others.
        if panel.isExpanded || !panel.isPresented { presentPanel() }
        panel.show(.mod(mod.id))
    }

    /// Stores a bound control's value and runs its command; with a privileged command the mod lacks
    /// access for, explains what is wrong instead.
    func setValue(_ value: JSONValue, for key: String, command: String?, of mod: Mod) {
        // Synchronously in the usual case: a slider that just let go must not show its old value for a frame.
        guard ModInterface.isPrivileged(command, in: mod.manifest), mod.needsAccess else {
            return mod.setValue(value, for: key, command: command)
        }
        withAccess(to: mod, for: command) {
            mod.setValue(value, for: key, command: command)
        }
    }

    /// Runs a command for a button or list row, unless it needs access the mod lacks.
    func run(_ command: String, key: String? = nil, value: JSONValue? = nil, of mod: Mod) {
        withAccess(to: mod, for: command) {
            await mod.run(command, key: key, value: value)
        }
    }

    // MARK: Developer mode

    /// For mod authors: mods reload when their files change, and each mod's page shows its recent runs.
    /// Saved as a marker file in the data root rather than in user defaults, so a debug run on scratch
    /// data neither sees nor changes the user's choice.
    var developerMode: Bool {
        get { store.developerMode }
        set {
            store.developerMode = newValue
            let path = developerModeFile.path(percentEncoded: false)
            do {
                if newValue {
                    try FileManager.default.createDirectory(at: directories.root, withIntermediateDirectories: true)
                    try Data().write(to: developerModeFile)
                } else if FileManager.default.fileExists(atPath: path) {
                    try FileManager.default.removeItem(at: developerModeFile)
                }
            } catch {
                // On for this run all the same; only the next launch would not know.
                Self.logger.error("developer mode could not be saved to \(path, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    private var developerModeFile: URL {
        directories.root.appending(path: "DeveloperMode")
    }

    /// Reads a mod from its folder again. A folder that no longer loads is listed with the load problems.
    func reload(_ mod: Mod) {
        guard reloading.insert(mod.id).inserted else { return }
        let name = appearance(of: mod).name
        Task {
            do {
                try await store.reload(mod.id)
                reloading.remove(mod.id)
            } catch {
                reloading.remove(mod.id)
                await notify(String(localized: "Couldn’t reload “\(name)”"), ModInterface.message(for: error, modName: name))
            }
        }
    }

    // MARK: Notices

    /// Shows a failure in the panel. With the panel closed meanwhile there is no one to tell; the log keeps it.
    func notify(_ title: String, _ message: String) async {
        guard panel.isVisible && panel.isPresented else {
            Self.logger.error("\(title, privacy: .public): \(message, privacy: .public)")
            return
        }
        _ = await panel.ask(ConfirmationRequest(title: title, message: message, confirmTitle: String(localized: "OK"), cancelTitle: nil))
    }
}

/// A mod as the menu bar icon's menu lists it: its switch and its quick controls, to use them without the panel.
struct ModMenuEntry: Equatable {
    struct Quick: Equatable {
        enum Kind: Equatable {
            case button
            case toggle(isOn: Bool)
            case picker([Option])
        }

        /// Its place in the mod's `quick`.
        let index: Int
        let label: String
        let symbol: String?
        let kind: Kind
        let isEnabled: Bool
    }

    struct Option: Equatable {
        let label: String
        let symbol: String?
        let isSelected: Bool
    }

    let id: String
    let name: String
    let symbol: String
    /// Nil for a mod without a switch.
    let isOn: Bool?
    /// Its switch is changing or the mod is being removed: the switch waits.
    let isBusy: Bool
    let quick: [Quick]
}

extension Mod {
    /// Whether a privileged command of this mod would be refused right now.
    var needsAccess: Bool {
        ModInterface.remedy(for: access) != nil
    }
}
