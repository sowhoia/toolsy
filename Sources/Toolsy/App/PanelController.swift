import AppKit
import SwiftUI

/// The borderless, transparent panel under the status item. It never activates the app (like
/// Control Center), can still become key so text fields work, floats above full-screen apps on
/// every Space, and is dismissed by outside clicks, Esc or another app taking focus. A press outside
/// that may start a drag to the panel closes it only once released elsewhere (`OutsideDismissal`).
/// It also closes when nobody can be looking at it any more (`Absence`).
final class PanelController: NSObject, NSWindowDelegate {
    private let state: PanelState
    private let keepOpen: Bool
    private let compact = GlassPanel()
    private var workspace: DashboardWindow?
    var window: NSWindow { workspace ?? compact }
    private let monitor: SystemMonitor
    private let dashboard: DashboardStore
    private weak var anchor: NSWindow?
    private var dismissalMonitors: [Any] = []
    private var activationObserver: NSObjectProtocol?
    private var outsideDismissal = OutsideDismissal()
    /// Greater than zero while the panel presents its own modal window (an `NSOpenPanel`);
    /// focus moving there must not close the panel.
    private var modalDepth = 0
    /// The app that was active before the open panel made Toolsy active; it gets activation back.
    private var appActiveBeforeModal: NSRunningApplication?

    init(state: PanelState, options: LaunchOptions, settings: AppSettings, metrics: MenuBarMetrics,
         hasBattery: Bool? = nil, mods: ModsModel, loginItem: LoginItem,
         dashboard: DashboardStore, processes: ProcessMonitor, memoryOptimizer: MemoryOptimizer, processControl: ProcessControl,
         overload: OverloadGuard, advice: AdviceModel, cleanUp: CleanUpModel, alerts: SystemAlerts,
         updates: UpdateChecker, installer: UpdateInstaller, protection: ProtectionModel, subscriptions: SubscriptionStore, toolbox: Toolbox) {
        self.state = state
        self.dashboard = dashboard
        keepOpen = options.keepOpen
        monitor = SystemMonitor(simulateNoBattery: options.simulateNoBattery, hasBattery: hasBattery)
        super.init()
        compact.delegate = self
        state.expand = { [weak self] in self?.expand() }
        state.returnToPanel = { [weak self] in self?.collapse() }
        state.stepAside = { [weak self] in
            guard let self, self.workspace == nil else { return }
            self.hide(animated: false)
        }
        state.chooseFilesHandler = { [weak self] openPanel in
            await self?.runModal(openPanel) ?? []
        }
        state.addSamplingHandler { [monitor] visible in
            visible ? monitor.start() : monitor.stop()
        }
        Absence.observe { [weak self] in
            guard let self, self.workspace == nil else { return }
            self.hide(animated: false)
        }
        // A display that was unplugged or rearranged invalidates where an open panel was placed.
        // The controller lives as long as the app, so the observer is never removed.
        _ = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.compact.isVisible else { return }
                self.place()
            }
        }
        let root = PanelRootView()
            .environment(state)
            .environment(settings)
            .environment(metrics)
            .environment(CommandApplications())
            .environment(monitor)
            .environment(dashboard)
            .environment(mods)
            .environment(loginItem)
            .environment(processes)
            .environment(memoryOptimizer)
            .environment(processControl)
            .environment(overload)
            .environment(advice)
            .environment(cleanUp)
            .environment(alerts)
            .environment(updates)
            .environment(installer)
            .environment(protection)
            .environment(subscriptions)
            .toolbox(toolbox)
        let hosting = PanelHostingView(rootView: root)
        // The window keeps the frame of its placement; the content never resizes it.
        hosting.sizingOptions = []
        compact.contentView = hosting
    }

    // MARK: Showing and hiding

    func show(page: PanelPage?, anchor: NSWindow?, expanded: Bool = false) {
        // A system sheet owns its page until it is answered.
        if let workspace, workspace.attachedSheet != nil || state.dialog != nil {
            workspace.bringForward()
            return
        }
        if let page {
            if state.isExpanded, page != .widgets { dashboard.isEditing = false }
            state.show(page)
        }
        if let workspace {
            workspace.bringForward()
            return
        }
        self.anchor = anchor
        if expanded || page?.tab.map({ !$0.isTool && !PanelTab.compact.contains($0) }) == true {
            expand()
            return
        }
        if state.isPresented {
            window.makeKey()
            return
        }
        place()
        window.orderFrontRegardless()
        window.makeKey()
        installDismissalMonitors()
        state.setVisible(true)
        // The page appears before the animation begins. A page that scrolls to its chosen row as it appears would
        // otherwise end the animation at its first frame, with the panel still clear.
        window.contentView?.layoutSubtreeIfNeeded()
        withAnimation(Motion.resolve(.spring(response: 0.3, dampingFraction: 0.82), reduceMotion: reduceMotion)) {
            state.isPresented = true
        }
        #if DEBUG
        // For captures of a scripted run by window number.
        FileHandle.standardOutput.write(Data("Toolsy panel window \(window.windowNumber)\n".utf8))
        #endif
    }

    func hide(animated: Bool = true) {
        if let workspace {
            workspace.close()
            return
        }
        if !animated {
            guard state.isPresented || window.isVisible || state.isVisible else { return }
            removeDismissalMonitors()
            state.isPresented = false
            if state.dialog != nil { state.dismissDialog(confirmed: false) }
            finishHiding()
            return
        }
        guard state.isPresented else { return }
        removeDismissalMonitors()
        withAnimation(.easeIn(duration: reduceMotion ? 0.12 : 0.16)) {
            state.isPresented = false
        } completion: { [weak self] in
            // A click may have reopened the panel while it was fading out.
            guard let self, !self.state.isPresented else { return }
            self.finishHiding()
        }
        if state.dialog != nil { state.dismissDialog(confirmed: false) }
    }

    private func finishHiding() {
        if state.dialog != nil { state.dismissDialog(confirmed: false) }
        anchor = nil
        window.orderOut(nil)
        state.show(.root)
        state.setVisible(false)
        handActivationBack()
    }

    private var reduceMotion: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    // MARK: Full-size dashboard

    /// Move the host, including the monitor and the rest of its environment, between the two windows.
    /// Ordering out the panel here is not a dismissal: no sample history or selection has to be lost.
    private func expand() {
        guard workspace == nil, let screen = anchor?.screen ?? compact.screen ?? NSScreen.main else { return }
        let full = DashboardWindow(on: screen) { [weak self] in self?.handleEscape() ?? false }
        workspace = full
        removeDismissalMonitors()
        compact.orderOut(nil)
        full.delegate = self
        state.setExpanded(true)
        state.isPresented = true
        state.setVisible(true)
        let host = compact.contentView
        compact.contentView = nil
        full.contentView = host
        full.bringForward(enterFullScreen: true)
    }

    private func restorePanel(from workspace: DashboardWindow) {
        workspace.delegate = nil
        let host = workspace.contentView
        workspace.contentView = nil
        compact.contentView = host
        self.workspace = nil
        workspace.returnToMenuBar()
        dashboard.isEditing = false
        state.setExpanded(false)
    }

    private func collapse() {
        guard let workspace, workspace.attachedSheet == nil, state.dialog == nil else { return }
        if workspace.styleMask.contains(.fullScreen) {
            guard !workspace.returnsToPanelAfterExit else { return }
            workspace.returnsToPanelAfterExit = true
            workspace.toggleFullScreen(nil)
            return
        }
        showCompactPanel(from: workspace)
    }

    private func showCompactPanel(from workspace: DashboardWindow) {
        restorePanel(from: workspace)
        workspace.close()
        place()
        compact.orderFrontRegardless()
        compact.makeKey()
        installDismissalMonitors()
        state.setOccluded(false)
        state.setVisible(true)
        handActivationBack()
    }

    func windowWillClose(_ notification: Notification) {
        guard let workspace, notification.object as? NSWindow === workspace else { return }
        restorePanel(from: workspace)
        state.isPresented = false
        finishHiding()
        state.setOccluded(false)
    }

    func windowDidChangeOcclusionState(_ notification: Notification) {
        guard let workspace, notification.object as? NSWindow === workspace else { return }
        #if DEBUG
        if GlassPanel.refusesKey { return }  // Scripted windows are deliberately ordered behind other apps.
        #endif
        state.setOccluded(!workspace.occlusionState.contains(.visible))
    }

    func windowDidBecomeKey(_ notification: Notification) {
        guard let workspace, notification.object as? NSWindow === workspace else { return }
        workspace.enterFullScreenWhenReady()
    }

    func windowDidEndSheet(_ notification: Notification) {
        guard let workspace, notification.object as? NSWindow === workspace else { return }
        workspace.enterFullScreenWhenReady()
    }

    func windowDidExitFullScreen(_ notification: Notification) {
        guard let workspace, notification.object as? NSWindow === workspace, workspace.returnsToPanelAfterExit else { return }
        showCompactPanel(from: workspace)
    }

    func windowDidFailToExitFullScreen(_ window: NSWindow) {
        guard let workspace, window === workspace else { return }
        workspace.returnsToPanelAfterExit = false
    }

    // MARK: Geometry

    /// Puts the window where this presentation of the panel belongs. Called when the panel opens (and
    /// when the displays change under it), never because its content changed; see `PanelPlacement`.
    private func place() {
        // The status item's own screen when the item sits in a menu bar, else the screen in use.
        let item = anchor.flatMap { item in
            item.screen.flatMap { PanelPlacement.isInMenuBar(item.frame, of: $0.frame) ? (frame: item.frame, screen: $0) : nil }
        }
        guard let screen = item?.screen ?? NSScreen.main ?? NSScreen.screens.first else { return }
        let placement = PanelPlacement(anchor: item?.frame, visibleFrame: screen.visibleFrame)
        state.maxHeight = placement.maxContentHeight
        window.setFrame(placement.frame, display: true)
    }

    // MARK: Dismissal

    private func installDismissalMonitors() {
        removeDismissalMonitors()
        if let monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { [weak self] event in
            // Local monitors run on the main thread; only the Sendable facts cross over.
            let isEscape = event.keyCode == 53
            let windowNumber = event.windowNumber
            let handled = MainActor.assumeIsolated {
                guard isEscape, let self, windowNumber == self.window.windowNumber else { return false }
                return self.handleEscape()
            }
            return handled ? nil : event
        }) {
            dismissalMonitors.append(monitor)
        }
        guard !keepOpen else { return }
        if let monitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .leftMouseUp],
            handler: { [weak self] event in
                switch event.type {
                case .leftMouseUp:
                    MainActor.assumeIsolated { self?.leftButtonReleased() }
                case .leftMouseDown:
                    MainActor.assumeIsolated { self?.somethingHappenedOutside(.leftClickOrFocusChange) }
                default:
                    MainActor.assumeIsolated { self?.somethingHappenedOutside(.otherButtonDown) }
                }
            }
        ) {
            dismissalMonitors.append(monitor)
        }
        // The release goes to the app that had the press: another one (handled above), or this one.
        if let monitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseUp, handler: { [weak self] event in
            MainActor.assumeIsolated { self?.leftButtonReleased() }
            return event
        }) {
            dismissalMonitors.append(monitor)
        }
        activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] notification in
            let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            let isOtherApp = app?.processIdentifier != ProcessInfo.processInfo.processIdentifier
            MainActor.assumeIsolated {
                if isOtherApp { self?.somethingHappenedOutside(.leftClickOrFocusChange) }
            }
        }
    }

    private func removeDismissalMonitors() {
        dismissalMonitors.forEach(NSEvent.removeMonitor)
        dismissalMonitors.removeAll()
        if let activationObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(activationObserver)
        }
        activationObserver = nil
        outsideDismissal = OutsideDismissal()
    }

    /// Both windows dismiss the topmost overlay before leaving the current presentation.
    private func handleEscape() -> Bool {
        // A field being edited has the window's field editor, a text view, as its first responder.
        let composing = (window.firstResponder as? NSTextView)?.hasMarkedText() == true
        if !composing, ToolPageKeys.escape(in: window) { return true }
        switch EscapeAction(composingText: composing, dialog: state.dialog, isEditing: dashboard.isEditing, keepOpen: keepOpen,
                            isExpanded: state.isExpanded, searching: state.isSearching) {
        case .passOn:
            return false
        case .ignore:
            break
        case .cancelDialog:
            state.dismissDialog(confirmed: false)
        case .closeSearch:
            state.escapeSearch()
        case .stopEditing:
            withAnimation(Motion.resolve(Motion.gentle, reduceMotion: reduceMotion)) { dashboard.isEditing = false }
        case .closePanel:
            hide()
        }
        return true
    }

    /// Whether something outside may close the panel: not while the panel's own open panel or a system prompt
    /// it waits for has the focus, and never with `--keep-open`.
    private var isIdle: Bool {
        modalDepth == 0 && state.holdCount == 0 && !keepOpen
    }

    private func somethingHappenedOutside(_ event: OutsideDismissal.Event) {
        guard isIdle else { return }
        if outsideDismissal.handle(event, leftButtonHeld: NSEvent.pressedMouseButtons & 1 != 0) { hide() }
    }

    private func leftButtonReleased() {
        guard outsideDismissal.isWaitingForRelease else { return }
        let closes = outsideDismissal.leftButtonReleased(at: NSEvent.mouseLocation, frame: glassFrameOnScreen)
        guard isIdle, state.isPresented else { return }
        if closes {
            hide()
        } else {
            // Released over the panel, such as a mod's file dropped on it: the panel takes back the keyboard
            // focus the press may have taken, for what follows (Return confirms the installation).
            window.makeKey()
        }
    }

    /// Where the panel's glass is on screen. The rest of the window is clear and lets clicks through.
    private var glassFrameOnScreen: CGRect {
        guard let content = window.contentView else { return .zero }
        return window.convertToScreen(content.convert(state.glassFrame, to: nil))
    }

    func windowDidResignKey(_ notification: Notification) {
        // Focus went to another app's window (Spotlight, a notification) rather than to one of
        // ours, e.g. the open panel.
        guard workspace == nil, state.isPresented, NSApp.keyWindow == nil else { return }
        somethingHappenedOutside(.leftClickOrFocusChange)
    }

    // MARK: Modal windows

    /// Runs an open panel above the panel without dismissing it and returns the chosen URLs.
    private func runModal(_ openPanel: NSOpenPanel) async -> [URL] {
        if let workspace {
            guard workspace.attachedSheet == nil else { return [] }
            let response = await openPanel.beginSheetModal(for: workspace)
            return response == .OK ? openPanel.urls : []
        }
        modalDepth += 1
        defer {
            modalDepth -= 1
            // The panel may have closed meanwhile, when the Mac went to sleep.
            if state.isPresented { window.makeKey() } else { handActivationBack() }
        }
        openPanel.level = NSWindow.Level(rawValue: window.level.rawValue + 1)
        // The open panel needs Toolsy active. The app that was active gets that back once the panel closes,
        // not as soon as the open panel does: its window would take the keyboard from the panel, which
        // needs it for what follows (Return confirms the installation), and the panel would close.
        if !NSApp.isActive, let app = NSWorkspace.shared.frontmostApplication,
           app.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            appActiveBeforeModal = app
        }
        NSApp.activate()
        let response = await withCheckedContinuation { continuation in
            openPanel.begin { continuation.resume(returning: $0) }
        }
        return response == .OK ? openPanel.urls : []
    }

    /// With the panel closed, Toolsy has no window to take keystrokes, so after an open panel made it the
    /// active app, the app that was active before gets activation back: Toolsy yields to it, then asks it to
    /// activate (cooperative activation). Not if another app has taken activation meanwhile, such as the one
    /// whose window was clicked to close the panel, nor while the open panel is still up.
    private func handActivationBack() {
        guard modalDepth == 0, let app = appActiveBeforeModal else { return }
        appActiveBeforeModal = nil
        guard NSApp.isActive, !app.isTerminated else { return }
        NSApp.yieldActivation(to: app)
        app.activate(from: .current, options: [])
    }
}

/// Like a menu, the panel acts on the first click even while another window has focus (after the
/// password prompt, or a click into another app with the panel pinned). Without this, controls
/// outside a scroll view, such as the switch in a page header, only take focus on the first click.
final class PanelHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // Written out for the compiler of Xcode 26 (Swift 6.3.3), which crashes optimising the one it would make itself.
    deinit {}
}

/// The window behind the panel. All drawing is SwiftUI's; the window itself is clear.
final class GlassPanel: NSPanel {
    init() {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: Metrics.panelWidth, height: 200),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        isOpaque = false
        backgroundColor = .clear
        // The glass draws its own edge and shadow; a window shadow would outline the
        // transparent gaps between tiles.
        hasShadow = false
        isFloatingPanel = true
        // After `isFloatingPanel`, which resets the level to `.floating`.
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .transient]
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isMovable = false
        animationBehavior = .none
    }

    #if DEBUG
    /// Set for scripted runs on the owner's desktop: the panel must not take their keystrokes.
    static var refusesKey = false
    override var canBecomeKey: Bool { !Self.refusesKey }
    #else
    override var canBecomeKey: Bool { true }
    #endif
    override var canBecomeMain: Bool { false }

    /// Without a menu bar there is no Edit menu to bring these to the field being typed in.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if super.performKeyEquivalent(with: event) { return true }
        guard let field = firstResponder as? NSTextView else { return false }
        #if DEBUG
        if Self.refusesKey { return false }  // The clipboard is the owner's as well.
        #endif
        // The letter the key has with Command held, which is a Latin one under a Russian layout too.
        let letter = event.characters(byApplyingModifiers: .command)?.lowercased()
        switch (event.modifierFlags.intersection([.command, .shift, .option, .control]), letter) {
        case (.command, "a"): field.selectAll(nil)
        case (.command, "x"): field.cut(nil)
        case (.command, "c"): field.copy(nil)
        case (.command, "v"): field.paste(nil)
        case (.command, "z"): field.undoManager?.undo()
        case ([.command, .shift], "z"): field.undoManager?.redo()
        default: return false
        }
        return true
    }
}
