import AppKit
import ToolsyEngine
import ToolsyHelperClient
import ToolsyShared

final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Navigation and visibility of the panel. Cheap, so it exists from launch and later parts
    /// of the app (the mod engine) can register visibility handlers before the panel exists.
    let panelState = PanelState()
    let mods: ModsModel
    let loginItem: LoginItem
    let dashboard: DashboardStore
    let processes: ProcessMonitor
    let memoryOptimizer: MemoryOptimizer
    /// Slows programs down and ends them, at the user's word or overload protection's.
    let processControl: ProcessControl
    let activity: AppActivity
    let overload: OverloadGuard
    let advice: AdviceModel
    let cleanUp: CleanUpModel
    let protection: ProtectionModel
    let subscriptions: SubscriptionStore
    /// The clipboard, the shelf, the switches and the other tools among the tiles.
    let toolbox: Toolbox
    /// Mods' system events and notifications.
    let systemEvents: SystemEventMonitor
    let notifier: ModNotifier
    /// Toolsy's own preferences, its alerts about the Mac, its check for updates and their installation.
    let settings: AppSettings
    let metrics: MenuBarMetrics
    let alerts: SystemAlerts
    let updates: UpdateChecker
    let installer: UpdateInstaller

    private let options: LaunchOptions
    private let hasBattery: Bool
    private var statusItem: NSStatusItem?
    private var menuBarReadings: [MenuBarReading] = []
    private var hidesMenuIcon = false
    private var isDropTarget = false
    private var springLoad: Task<Void, Never>?
    /// Created on first open: the window, the SwiftUI tree and the system monitor cost nothing
    /// until the user asks for them.
    private(set) var panelController: PanelController?
    private var handOffObserver: NSObjectProtocol?
    /// `--page` applies to the first time the panel opens.
    private var pendingStartPage: PanelPage?
    private var signalSources: [any DispatchSourceSignal] = []
    private var isTerminating = false
    #if DEBUG
    /// The stand-in helper of a debug run, which the debug script drives.
    private(set) var simulatedHelper: SimulatedHelper?
    /// Where the menu bar icon is, for the debug script's captures of it.
    var statusItemFrame: NSRect? { statusItem?.button?.window?.frame }
    var statusItemWindow: NSWindow? { statusItem?.button?.window }
    #endif

    init(options: LaunchOptions) {
        self.options = options
        pendingStartPage = options.startPage
        let directories = options.directories
        let isolated = options.usesSimulatedServices
        let privileged: any PrivilegedExecuting & SystemMaintaining
        #if DEBUG
        // A run on scratch data never talks to the real helper, so it can never install it.
        if isolated {
            let simulated = SimulatedHelper(store: directories.root.appending(path: "SimulatedHelper", directoryHint: .isDirectory))
            simulatedHelper = simulated
            privileged = simulated
        } else {
            privileged = HelperClient()
        }
        #else
        privileged = HelperClient()
        #endif
        let store = ModStore(directories: directories, privileged: privileged)
        let hasBattery = !options.simulateNoBattery && (isolated || BatteryReader.isPresent)
        self.hasBattery = hasBattery
        metrics = MenuBarMetrics(hasBattery: hasBattery, isSimulated: isolated)
        dashboard = DashboardStore(file: directories.root.appending(path: "Dashboard.json"), hasBattery: hasBattery)
        mods = ModsModel(store: store, directories: directories, panel: panelState, dashboard: dashboard)
        let presence = ToolsyPresence(dataRoot: directories.root)
        processes = ProcessMonitor(panel: panelState, toolsy: presence)
        memoryOptimizer = MemoryOptimizer(helper: privileged, store: store, panel: panelState)
        var processCalls: any ProcessCalls = MacProcessCalls()
        #if DEBUG
        // Nor does it slow down or end the user's programs.
        if let dataRoot = options.dataRoot { processCalls = SimulatedProcessCalls(dataRoot: dataRoot) }
        #endif
        processControl = ProcessControl(dataRoot: directories.root, calls: processCalls)
        activity = AppActivity()
        cleanUp = CleanUpModel(home: options.cleanUpHome, panel: panelState)
        let home = isolated ? directories.root.appending(path: "Home", directoryHint: .isDirectory) : FileManager.default.homeDirectoryForCurrentUser
        protection = ProtectionModel(home: home, isSimulated: isolated)
        subscriptions = SubscriptionStore(file: directories.root.appending(path: "Subscriptions.json"), notificationsEnabled: !isolated)
        toolbox = Toolbox(root: directories.root, home: home, isSimulated: isolated, panel: panelState)
        loginItem = LoginItem(canChange: options.managesLoginItem)
        systemEvents = SystemEventMonitor(observing: { store.observedEvents }, post: { store.post($0) })
        notifier = ModNotifier(center: ModNotifier.center(for: options), mods: mods)
        settings = AppSettings(file: directories.root.appending(path: "Settings.json"))
        alerts = SystemAlerts(
            settings: settings, hasBattery: hasBattery,
            isReclaimingMemory: { [memoryOptimizer] in memoryOptimizer.isReclaiming },
            post: { [notifier] alert, title, body in
                Task { await notifier.show(title: title, body: body, topic: .alerts, id: alert.rawValue) }
            },
            isRefused: { [notifier] askingFirst in await notifier.isRefused(askingFirst: askingFirst) }
        )
        overload = OverloadGuard(
            settings: settings, slowing: processControl,
            sensor: SystemLoadSensor(toolsy: presence, describe: { [processes] in processes.describe($0) },
                                     lastUse: { [activity] in activity.lastUse(of: $0) }),
            activity: activity,
            askToNotify: { [notifier] in Task { _ = await notifier.isRefused(askingFirst: true) } },
            notify: { [notifier] title, body in
                Task { await notifier.show(title: title, body: body, topic: .overload, id: "overload") }
            }
        )
        advice = AdviceModel(processes: processes, memoryOptimizer: memoryOptimizer, processControl: processControl,
                             overload: overload, activity: activity)
        var fetchRelease: () async throws -> (Data, URLResponse) = { try await UpdateCheck.session.data(for: UpdateCheck.request()) }
        var installation = UpdateInstaller.Environment.running(
            isBusy: { [panelState, mods, memoryOptimizer, cleanUp, processControl, protection, toolbox] in
                panelState.dialog != nil || mods.isInstalling || mods.isChangingHelper || memoryOptimizer.isBusy
                    || toolbox.apps.trash.busy || toolbox.files.trash.busy || toolbox.shelf.isBusy
                    || cleanUp.isRemoving || protection.isBusy || AppQuitting.shared.isBusy || !processControl.reopening.isEmpty
                    // What is being typed into a sheet would be lost.
                    || NSApp.windows.contains { $0.attachedSheet != nil }
            },
            restart: { [options, panelState] bundle in
                try AppReplacement.relaunch(bundle, after: getpid(), arguments: options.relaunchArguments(openingPanel: panelState.isVisible))
                Self.quit()
            }
        )
        #if DEBUG
        if let feed = options.updateFeed {
            fetchRelease = DebugUpdateFeed.fetch(feed)
            installation.trustedKey = DebugUpdateFeed.key(feed)
            installation.download = DebugUpdateFeed.download(feed)
        }
        #endif
        updates = UpdateChecker(settings: settings, mayCheckAutomatically: options.checksForUpdates, fetch: fetchRelease) { [notifier] release in
            let notification = UpdateCheck.notification(for: release)
            Task { await notifier.show(title: notification.title, body: notification.body, topic: .update, id: release.version.description) }
        }
        installer = UpdateInstaller(environment: installation)
        super.init()
        notifier.openPanel = { [weak self] page in self?.openPanel(on: page) }
        mods.presentPanel = { [weak self] in self?.openPanel(on: nil) }
        toolbox.actions.presentPanel = { [weak self] in self?.openPanel(on: nil) }
        toolbox.keys.perform = { [weak self] in self?.perform($0) }
        processes.addSampleHandler { [processControl] in processControl.follow($0) }
        activity.addActivationHandler { [processControl] application in processControl.activated(application) }
        panelState.addVisibilityHandler { [dashboard, updates] visible in
            guard !visible else { return }
            dashboard.isEditing = false  // closing the panel ends editing
            dashboard.expanded = nil
            dashboard.show(page: DashboardPage.home)
            updates.dismissUpdated()  // the panel has said that Toolsy was updated
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let appearance = options.appearance {
            NSApp.appearance = NSAppearance(named: appearance)
        }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            button.image = Self.statusImage(dropTarget: false)
            button.toolTip = "Toolsy"
            button.target = self
            button.action = #selector(statusItemClicked(_:))
            button.sendAction(on: [.leftMouseDown, .rightMouseDown])
            let dropView = StatusItemDropView(frame: button.bounds)
            dropView.toolTip = button.toolTip
            dropView.onTargetChange = { [weak self] targeted in self?.showDropTarget(targeted) }
            dropView.onDrop = { [weak self] urls in self?.accept(DroppedFiles(urls)) }
            dropView.shelfDrop = .menuBar(toolbox.shelf, view: dropView) { [weak self] in self?.openPanel(on: .shelf) }
            button.addSubview(dropView)
        }
        statusItem = item
        metrics.observeSleep(in: NSWorkspace.shared.notificationCenter)
        followMenuBarReadings()
        highlightPanel()
        handOffObserver = SingleInstance.observeHandOffs { [weak self] in
            self?.openPanel(on: nil)
        }
        handleTerminationSignals()
        // First of all: what an earlier Toolsy that crashed left slowed down must not stay so.
        processControl.recover()
        // Loading mods reads their folders and restarts services; the menu bar icon does not wait for it.
        mods.start()
        systemEvents.start()
        alerts.start()
        activity.start()
        overload.start()
        updates.start()
        subscriptions.start()
        #if !DEBUG
        toolbox.keys.enableGlobalKeys()
        #endif
        toolbox.start()
        loginItem.registerOnFirstLaunch()
        if options.openAtLaunch {
            // The menu bar places the new status item asynchronously; open once it has a frame.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                self?.openPanel(on: nil)
            }
        }
        #if DEBUG
        if let script = options.script {
            DebugScript.start(script, app: self)
        }
        #endif
    }

    /// Files opened with Toolsy: a double-clicked `.toolsymod` (also when that launches the app),
    /// or `open -a Toolsy <file>`.
    func application(_ application: NSApplication, open urls: [URL]) {
        mods.install(urls.filter(\.isFileURL))
    }

    /// Files dropped on the menu bar icon. The shelf opens with what was put on it.
    private func accept(_ files: DroppedFiles) {
        if !files.others.isEmpty {
            toolbox.shelf.add(files.others)
            openPanel(on: .shelf)
        }
        if !files.mods.isEmpty { mods.install(files.mods) }
    }

    /// Does what a combination of keys stands for. Pressed again, the one that opened a page closes the panel.
    private func perform(_ action: HotKeyAction, fromMenu: Bool = false) {
        guard panelState.dialog == nil, panelController?.window.attachedSheet == nil else {
            openPanel(on: nil)
            return
        }
        if let tool = action.tool { return toolbox.actions.use(tool, fromKeys: true) }
        if action == .clipboard { return toolbox.clipboard.togglePopup() }
        if action == .pasteNext { return toolbox.clipboard.pasteNext() }
        let page: PanelPage? = switch action {
        case .shelf: .shelf
        case .note: .notes
        default: nil
        }
        if !fromMenu, panelState.isPresented, !panelState.isExpanded,
           action == .openPanel || (action == .search ? panelState.isSearching : !panelState.isSearching && panelState.currentPage == page) {
            panelController?.hide()
        } else {
            openPanel(on: fromMenu && action == .openPanel ? .root : page)
            if action == .search { panelState.isSearching = true }
            if action == .note { toolbox.notes.add("") }
        }
    }

    // MARK: Quitting

    /// Mods' services are children of the app and must stop with it. The answer waits for them, but
    /// never more than a few seconds: a hung mod must not keep Toolsy from quitting.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !isTerminating else { return .terminateLater }
        isTerminating = true
        panelController?.hide(animated: false)
        systemEvents.stop()
        alerts.stop()
        overload.stop()
        updates.stop()
        protection.cancel()
        springLoad?.cancel()
        metrics.show([])
        toolbox.stop()
        Task {
            // Being slowed down would outlast Toolsy.
            async let restored: Void = processControl.shutdown()
            async let shelved: Void = toolbox.shelf.finish(within: .seconds(4))
            await mods.shutdown(within: .seconds(4))
            _ = await (restored, shelved)
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    /// Quits from code that runs as a block of the main dispatch queue (a signal handler, a task).
    /// `terminate` must not be called from such a block: the shutdown it waits for runs on the main
    /// queue, which cannot drain while one of its own blocks is still running, so quitting would hang.
    /// A run loop block is outside the queue.
    static func quit() {
        RunLoop.main.perform(inModes: [.default]) {
            MainActor.assumeIsolated { NSApp.terminate(nil) }
        }
    }

    /// `pkill -TERM` (the install script replacing a running copy) and Ctrl-C quit like the menu does.
    private func handleTerminationSignals() {
        for signalNumber in [SIGTERM, SIGINT] {
            signal(signalNumber, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: signalNumber, queue: .main)
            source.setEventHandler {
                MainActor.assumeIsolated { Self.quit() }
            }
            source.resume()
            signalSources.append(source)
        }
    }

    // MARK: Status item

    private func highlightPanel() {
        let selected = withObservationTracking { panelState.isVisible && !panelState.isExpanded } onChange: { [weak self] in
            Task { @MainActor in self?.highlightPanel() }
        }
        statusItem?.button?.highlight(isDropTarget || selected)
    }

    @objc private func statusItemClicked(_ sender: NSStatusBarButton) {
        let event = NSApp.currentEvent
        let wantsMenu = event?.type == .rightMouseDown || event?.modifierFlags.contains(.control) == true
        if wantsMenu {
            if !panelState.isExpanded { panelController?.hide() }
            showMenu()
        } else if panelState.isPresented && !panelState.isExpanded {
            panelController?.hide()
        } else {
            openPanel(on: nil, anchor: event?.window)
        }
    }

    private static func statusImage(dropTarget: Bool) -> NSImage? {
        let image = NSImage(systemSymbolName: dropTarget ? "tray.and.arrow.down.fill" : MenuBarImage.icon,
                            accessibilityDescription: "Toolsy")
        image?.isTemplate = true
        return image
    }

    /// Moving the pointer away or dropping directly on the icon cancels the delayed opening.
    func showDropTarget(_ targeted: Bool) {
        guard targeted != isDropTarget else { return }
        isDropTarget = targeted
        drawStatus()
        springLoad?.cancel()
        guard targeted else { return }
        springLoad = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
            guard let self, panelState.dialog == nil, !isTerminating else { return }
            openPanel(on: .shelf)
        }
    }

    private func drawStatus() {
        guard let item = statusItem, let button = item.button else { return }
        // Keep the drop target the same width under the pointer, even when a new reading arrives.
        if isDropTarget {
            item.length = button.bounds.width
            button.image = Self.statusImage(dropTarget: true)
        } else {
            item.length = menuBarReadings.isEmpty ? NSStatusItem.squareLength : NSStatusItem.variableLength
            button.image = menuBarReadings.isEmpty ? Self.statusImage(dropTarget: false)
                : MenuBarImage.make(menuBarReadings, hideIcon: hidesMenuIcon)
        }
        button.highlight(isDropTarget || (panelState.isPresented && !panelState.isExpanded))
    }

    private func followMenuBarReadings() {
        guard !isTerminating else { return }
        let (readings, hide) = withObservationTracking {
            metrics.show(settings.menuMetrics)
            return (metrics.readings + mods.menuBarReadings, settings.hidesMenuIcon)
        } onChange: { [weak self] in
            Task { @MainActor in self?.followMenuBarReadings() }
        }
        guard readings != menuBarReadings || hide != hidesMenuIcon, let button = statusItem?.button else { return }
        menuBarReadings = readings
        hidesMenuIcon = hide
        drawStatus()
        let texts = readings.map { [$0.name, $0.value].compactMap(\.self).joined(separator: ": ") }
        button.toolTip = (["Toolsy"] + texts).joined(separator: "\n")
        // The view that takes dropped files lies over the button, and the pointer is over it.
        for case let dropView as StatusItemDropView in button.subviews { dropView.toolTip = button.toolTip }
        button.setAccessibilityLabel((["Toolsy"] + texts).joined(separator: ", "))
    }

    /// Opens the panel, optionally on a given page. `anchor` is the status bar window that was
    /// clicked; with several displays it tells which menu bar the panel belongs under.
    func openPanel(on page: PanelPage?, anchor: NSWindow? = nil, expanded: Bool = false) {
        let controller = panelController ?? makePanelController()
        controller.show(page: page ?? pendingStartPage, anchor: anchor ?? statusItem?.button?.window, expanded: expanded)
        pendingStartPage = nil
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if panelState.isExpanded { openPanel(on: nil) }
        return true
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        (panelController?.window as? DashboardWindow)?.enterFullScreenWhenReady()
    }

    private func makePanelController() -> PanelController {
        let controller = PanelController(state: panelState, options: options, settings: settings, metrics: metrics,
                                         hasBattery: hasBattery, mods: mods,
                                         loginItem: loginItem, dashboard: dashboard, processes: processes,
                                         memoryOptimizer: memoryOptimizer, processControl: processControl,
                                         overload: overload, advice: advice, cleanUp: cleanUp, alerts: alerts,
                                         updates: updates, installer: installer, protection: protection, subscriptions: subscriptions, toolbox: toolbox)
        panelController = controller
        return controller
    }

    // MARK: Menu

    private func showMenu() {
        guard let item = statusItem else { return }
        // Assigning the menu for the duration of one click gives the native placement and
        // highlight; left clicks keep going to `statusItemClicked`.
        item.menu = makeMenu()
        item.button?.performClick(nil)
        item.menu = nil
    }

    /// The menu of the menu bar icon: the panel, what would help the Mac, freeing memory, the listed mods with their switches
    /// and quick controls, settings, quitting.
    func makeMenu() -> NSMenu {
        let menu = NSMenu()
        // A mod whose switch is changing has its item disabled, which autoenabling would undo.
        menu.autoenablesItems = false
        func add(_ action: HotKeyAction) {
            let key = toolbox.keys.refused.contains(action) ? nil : toolbox.keys.bindings[action]
            let item = menu.addItem(withTitle: action.title, action: #selector(openFromMenu(_:)), keyEquivalent: key?.equivalent ?? "")
            item.keyEquivalentModifierMask = key?.flags ?? []
            item.image = NSImage(systemSymbolName: action.symbol, accessibilityDescription: nil)
            item.representedObject = action
        }
        add(.openPanel)
        menu.addItem(withTitle: String(localized: "Open Dashboard"), action: #selector(openDashboard), keyEquivalent: "")
            .image = NSImage(systemSymbolName: PanelTab.home.symbol, accessibilityDescription: nil)
        menu.addItem(withTitle: String(localized: "Optimise…"), action: #selector(openOptimize), keyEquivalent: "")
            .image = NSImage(systemSymbolName: PanelTab.mac.symbol, accessibilityDescription: nil)
        let freeUp = menu.addItem(withTitle: String(localized: "Free Up Memory"), action: #selector(freeUpMemory), keyEquivalent: "")
        freeUp.image = NSImage(systemSymbolName: "sparkles", accessibilityDescription: nil)
        freeUp.isEnabled = !memoryOptimizer.isBusy
        menu.addItem(.separator())
        add(.search)
        add(.note)
        add(.clipboard)
        add(.shelf)
        add(.screenshot)
        add(.screenText)
        add(.colour)
        let entries = mods.menuEntries
        if !entries.isEmpty {
            menu.addItem(.separator())
            menu.addItem(.sectionHeader(title: String(localized: "Mods")))
            for entry in entries {
                let modItem = menu.addItem(withTitle: entry.name, action: nil, keyEquivalent: "")
                modItem.image = NSImage(systemSymbolName: entry.symbol, accessibilityDescription: nil)
                modItem.state = entry.isOn == true ? .on : .off
                if entry.quick.isEmpty {
                    // A mod with nothing but its switch is switched with one click.
                    modItem.action = #selector(switchMod(_:))
                    modItem.representedObject = entry.id
                    modItem.isEnabled = !entry.isBusy
                } else {
                    modItem.submenu = submenu(of: entry)
                }
            }
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: String(localized: "Settings…"), action: #selector(openSettings), keyEquivalent: ",")
        menu.addItem(.separator())
        menu.addItem(withTitle: String(localized: "Quit Toolsy"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        for entry in menu.items where entry.action != #selector(NSApplication.terminate(_:)) {
            entry.target = self
        }
        return menu
    }

    @objc private func openFromMenu(_ sender: NSMenuItem) {
        guard let action = sender.representedObject as? HotKeyAction else { return }
        perform(action, fromMenu: true)
    }

    @objc private func openDashboard() {
        openPanel(on: .root, expanded: true)
    }

    @objc private func openOptimize() {
        openPanel(on: .optimize)
    }

    /// On the page that shows what it does and what it came to. The panel is open first, as the optimiser may have to ask
    /// there about its helper.
    @objc private func freeUpMemory() {
        openPanel(on: .optimize)
        memoryOptimizer.optimize()
    }

    @objc private func openSettings() {
        openPanel(on: .settings)
    }

    /// A mod's own menu: its switch, its quick controls (a picker's options under its label, ticked when chosen) and the
    /// way to its page.
    private func submenu(of entry: ModMenuEntry) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        if let isOn = entry.isOn {
            let item = menu.addItem(withTitle: String(localized: "On"), action: #selector(switchMod(_:)), keyEquivalent: "")
            item.state = isOn ? .on : .off
            item.representedObject = entry.id
            item.isEnabled = !entry.isBusy
            menu.addItem(.separator())
        }
        for quick in entry.quick {
            func add(_ title: String, symbol: String?, option: Int? = nil, isOn: Bool = false) {
                let item = menu.addItem(withTitle: title, action: #selector(useQuickControl(_:)), keyEquivalent: "")
                item.image = symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }
                item.state = isOn ? .on : .off
                item.representedObject = QuickControlReference(modID: entry.id, index: quick.index, option: option)
                item.isEnabled = quick.isEnabled
            }
            switch quick.kind {
            case .button:
                add(quick.label, symbol: quick.symbol)
            case .toggle(let isOn):
                add(quick.label, symbol: quick.symbol, isOn: isOn)
            case .picker(let options):
                if !quick.label.isEmpty { menu.addItem(.sectionHeader(title: quick.label)) }
                for (index, option) in options.enumerated() {
                    add(option.label, symbol: option.symbol, option: index, isOn: option.isSelected)
                }
            }
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: String(localized: "Open “\(entry.name)”"), action: #selector(openMod(_:)), keyEquivalent: "")
            .representedObject = entry.id
        for item in menu.items {
            item.target = self
        }
        return menu
    }

    @objc private func switchMod(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String, let mod = mods.mod(id: id) else { return }
        mods.switchFromMenu(mod)
    }

    @objc private func useQuickControl(_ sender: NSMenuItem) {
        guard let reference = sender.representedObject as? QuickControlReference, let mod = mods.mod(id: reference.modID) else { return }
        mods.useQuickControl(at: reference.index, option: reference.option, of: mod)
    }

    @objc private func openMod(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        openPanel(on: .mod(id))
    }
}

/// Which quick control of which mod a menu item uses, and for a picker which option.
private struct QuickControlReference {
    let modID: String
    let index: Int
    let option: Int?
}

/// Lies over the status item's button and accepts files dropped on the menu bar icon. The button
/// itself cannot be a drop target (it belongs to the system), so this view is, and hands every
/// mouse event on to the button so clicks, the highlight and the menu behave as before.
final class StatusItemDropView: NSView {
    var shelfDrop: ShelfDrop?
    var onTargetChange: (Bool) -> Void = { _ in }
    var onDrop: ([URL]) -> Void = { _ in }

    override init(frame: NSRect) {
        super.init(frame: frame)
        autoresizingMask = [.width, .height]
        registerForDraggedTypes(ShelfDrop.types)
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("not used from a nib")
    }

    override func mouseDown(with event: NSEvent) { superview?.mouseDown(with: event) }
    override func mouseUp(with event: NSEvent) { superview?.mouseUp(with: event) }
    override func mouseDragged(with event: NSEvent) { superview?.mouseDragged(with: event) }
    override func rightMouseDown(with event: NSEvent) { superview?.rightMouseDown(with: event) }
    override func rightMouseUp(with event: NSEvent) { superview?.rightMouseUp(with: event) }
    override func otherMouseDown(with event: NSEvent) { superview?.otherMouseDown(with: event) }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        let accepts = shelfDrop?.accepts(sender) ?? false
        onTargetChange(accepts)
        return accepts ? .copy : []
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        onTargetChange(false)
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        onTargetChange(false)
        return shelfDrop?.receive(sender) ?? false
    }
}
