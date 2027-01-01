import AppKit

/// A regular Mac window can move into its own full-screen Space. The floating menu bar panel, which
/// follows the user across all Spaces and dismisses on focus loss, cannot do that job.
final class DashboardWindow: NSWindow {
    private var wantsFullScreen = false
    var returnsToPanelAfterExit = false
    private let handleEscape: () -> Bool

    init(on screen: NSScreen, handleEscape: @escaping () -> Bool) {
        // Even if macOS cannot create a Space, the dashboard fills the desktop on the selected display.
        self.handleEscape = handleEscape
        super.init(contentRect: screen.visibleFrame, styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                   backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        title = "Toolsy"
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        titlebarSeparatorStyle = .none
        tabbingMode = .disallowed
        collectionBehavior = [.fullScreenPrimary]
        contentMinSize = NSSize(width: 840, height: 560)
    }

    // In a full-screen Space AppKit handles Escape before the focused SwiftUI view's cancel shortcut.
    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, event.keyCode == 53, attachedSheet == nil,
           event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty,
           handleEscape() { return }
        super.sendEvent(event)
    }

    func bringForward(enterFullScreen: Bool = false) {
        #if DEBUG
        // A script on somebody's desktop must not switch Spaces or take the keyboard from them.
        if GlassPanel.refusesKey {
            orderBack(nil)
            return
        }
        #endif
        if enterFullScreen {
            NSApp.setActivationPolicy(.regular)
            NSApp.mainMenu = Self.menu()
            wantsFullScreen = true
        }
        if isMiniaturized { deminiaturize(nil) }
        makeKeyAndOrderFront(nil)
        NSApp.activate()
        enterFullScreenWhenReady()
    }

    /// An accessory becoming a regular app can take more than one run loop to acquire focus.
    /// AppKit rolls back a Space transition requested while the application is inactive.
    func enterFullScreenWhenReady() {
        guard wantsFullScreen else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.wantsFullScreen, self.isVisible, self.isKeyWindow, NSApp.isActive,
                  self.attachedSheet == nil else { return }
            self.wantsFullScreen = false
            guard !self.styleMask.contains(.fullScreen) else { return }
            self.toggleFullScreen(nil)
        }
    }

    func returnToMenuBar() {
        wantsFullScreen = false
        guard NSApp.activationPolicy() == .regular else { return }
        NSApp.mainMenu = nil
        NSApp.setActivationPolicy(.accessory)
    }

    // A SwiftPM app has no main menu nib. In particular the text fields in sheets need the standard
    // Edit menu's key equivalents, sent through the first responder.
    private static func menu() -> NSMenu {
        let menu = NSMenu()
        func submenu(_ title: String) -> NSMenu {
            let child = NSMenu(title: title)
            menu.addItem(withTitle: title, action: nil, keyEquivalent: "").submenu = child
            return child
        }
        let app = submenu("Toolsy")
        app.addItem(withTitle: String(localized: "Hide Toolsy"), action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        app.addItem(withTitle: String(localized: "Quit Toolsy"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let edit = submenu(String(localized: "Edit"))
        edit.addItem(withTitle: String(localized: "Undo"), action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: String(localized: "Redo"), action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: String(localized: "Cut"), action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: String(localized: "Copy"), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: String(localized: "Paste"), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: String(localized: "Select All"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        let window = submenu(String(localized: "Window"))
        window.addItem(withTitle: String(localized: "Minimise"), action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        window.addItem(withTitle: String(localized: "Close"), action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        window.addItem(withTitle: String(localized: "Full Screen"), action: #selector(NSWindow.toggleFullScreen(_:)),
                       keyEquivalent: "f").keyEquivalentModifierMask = [.command, .control]
        return menu
    }
}
