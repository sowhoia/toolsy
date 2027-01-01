import AppKit
import SwiftUI

/// Neither a script nor a test should so much as ask for the general pasteboard or installed sharing services.
struct ToolExchange {
    var copy: ([any NSPasteboardWriting]) throws -> Void
    var share: ([Any]) throws -> Void
    var open: (URL) throws -> Void
    var reveal: ([URL]) -> Void
    var airDrop: ([URL]) throws -> Void

    static let simulated = Self(copy: { _ in }, share: { _ in }, open: { _ in }, reveal: { _ in }, airDrop: { _ in })

    static let live = Self(copy: { items in
        let board = NSPasteboard.general
        board.clearContents()
        guard board.writeObjects(items) else { throw Failure(String(localized: "Couldn’t copy. Try again.")) }
    }, share: { items in
        guard let view = NSApp.keyWindow?.contentView else { throw Failure(String(localized: "Open Toolsy again to share.")) }
        let point = view.convert(view.window?.mouseLocationOutsideOfEventStream ?? .zero, from: nil)
        NSSharingServicePicker(items: items).show(relativeTo: NSRect(origin: point, size: .zero), of: view, preferredEdge: .minY)
    }, open: { url in
        guard NSWorkspace.shared.open(url) else { throw Failure(String(localized: "Couldn’t open \(url.lastPathComponent).")) }
    }, reveal: { NSWorkspace.shared.activateFileViewerSelecting($0) }, airDrop: { items in
        guard let service = NSSharingService(named: .sendViaAirDrop), service.canPerform(withItems: items) else {
            throw Failure(String(localized: "AirDrop is unavailable. Check Wi-Fi and Bluetooth."))
        }
        service.perform(withItems: items)
    })

    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }
}

/// A page has a single keyboard target, also while its search field has the insertion point. The window handles
/// Escape before SwiftUI sees it, so it offers the active page the chance to back out of an editor or a search.
struct ToolPageKeys: NSViewRepresentable {
    let panel: PanelState
    let page: PanelPage
    let escape: () -> Bool
    let press: (Key) -> Bool

    struct Key: Sendable {
        let code: UInt16
        let modifiers: NSEvent.ModifierFlags
        let text: String
        let inField: Bool
    }

    static func escape(in window: NSWindow) -> Bool {
        guard let view = KeyView.current, view.window === window, let keys = view.active else { return false }
        return keys.escape()
    }

    func makeNSView(context: Context) -> KeyView { KeyView() }
    func updateNSView(_ view: KeyView, context: Context) {
        view.keys = self
        if panel.currentPage == page { KeyView.current = view }
    }

    final class KeyView: NSView {
        static weak var current: KeyView?
        var keys: ToolPageKeys?
        var monitor: Any?
        var active: ToolPageKeys? {
            guard let keys, keys.panel.currentPage == keys.page, keys.panel.isPresented,
                  keys.panel.dialog == nil, !keys.panel.isSearching, window?.attachedSheet == nil else { return nil }
            return keys
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                let number = event.windowNumber, code = event.keyCode, text = event.characters ?? ""
                let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
                let handled = MainActor.assumeIsolated {
                    guard let self, let keys = self.active, let window = self.window, number == window.windowNumber,
                          (window.firstResponder as? NSTextView)?.hasMarkedText() != true else { return false }
                    return keys.press(Key(code: code, modifiers: flags, text: text, inField: window.firstResponder is NSTextView))
                }
                return handled ? nil : event
            }
        }

        isolated deinit {
            if let monitor { NSEvent.removeMonitor(monitor) }
        }
    }
}
