#if DEBUG
import AppKit
import ToolsyShared

extension DebugScript.Runner {
    // MARK: Anchor Resolution

    /// The anchor's frame in window coordinates.
    func frame(of name: String) throws -> NSRect {
        let resolved = try resolve(name)
        guard let rect = DebugAnchors.frame(resolved), let content = window?.contentView else {
            throw ScriptError("no anchor \(resolved) on screen")
        }
        return content.convert(rect, to: nil)
    }

    func center(of name: String) throws -> NSPoint {
        let rect = try frame(of: name)
        return NSPoint(x: rect.midX, y: rect.midY)
    }

    /// `<id>:<field>=<value>` finds the first control of the mod with that field.
    func resolve(_ name: String) throws -> String {
        guard let colon = name.firstIndex(of: ":"), let equals = name.firstIndex(of: "="), colon < equals,
              let mod = mods.mod(id: String(name[..<colon])) else { return name }
        let field = String(name[name.index(after: colon)..<equals])
        let value = String(name[name.index(after: equals)...])
        func search(_ controls: [ModControl], _ path: [Int]) -> [Int]? {
            for (index, control) in controls.enumerated() {
                if Self.field(field, of: control) == value { return path + [index] }
                switch control.kind {
                case .section(let section): if let found = search(section.children, path + [index]) { return found }
                case .row(let row): if let found = search(row.children, path + [index]) { return found }
                default: break
                }
            }
            return nil
        }
        guard let path = search(mod.manifest.ui, []) else { throw ScriptError("\(mod.id) has no control with \(field)=\(value)") }
        return "\(mod.id)/\(path.map(String.init).joined(separator: "."))"
    }

    static func field(_ field: String, of control: ModControl) -> String? {
        switch (field, control.kind) {
        case ("bind", .toggle(let c)): c.bind
        case ("bind", .slider(let c)): c.bind
        case ("bind", .stepper(let c)): c.bind
        case ("bind", .picker(let c)): c.bind
        case ("bind", .input(let c)): c.bind
        case ("bind", .list(let c)): c.bind
        case ("bind", .gauge(let c)): c.bind
        case ("command", .button(let c)): c.command
        case ("label", .button(let c)): c.label
        case ("label", .value(let c)): c.label
        case ("type", _): String(describing: control.kind).split(separator: "(").first.map(String.init)
        default: nil
        }
    }

    // MARK: Event Synthesis

    func send(_ type: NSEvent.EventType, at point: NSPoint) {
        guard let window, let event = NSEvent.mouseEvent(
            with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
            pressure: type == .leftMouseUp ? 0 : 1
        ) else { return }
        if viaQueue { NSApp.postEvent(event, atStart: false) } else { window.sendEvent(event) }
    }

    /// A click as a mouse delivers it: down, a drag event that does not move, up. SwiftUI's drag
    /// gestures (the switch) begin only with a drag event.
    func click(at point: NSPoint) async throws {
        send(.leftMouseDown, at: point)
        try await Task.sleep(for: .milliseconds(40))
        send(.leftMouseDragged, at: point)
        try await Task.sleep(for: .milliseconds(40))
        send(.leftMouseUp, at: point)
        try await Task.sleep(for: .milliseconds(350))
    }

    func clickAt(_ arguments: [String]) async throws {
        guard arguments.count == 3, let fx = Double(arguments[1]), let fy = Double(arguments[2]) else {
            throw ScriptError("clickat <anchor> <x> <y>")
        }
        let rect = try frame(of: arguments[0])
        try await click(at: NSPoint(x: rect.minX + rect.width * fx, y: rect.maxY - rect.height * fy))
    }

    func drag(_ name: String, from: Double, to: Double) async throws {
        let rect = try frame(of: name)
        // A slider's track runs along the bottom of its row, inset by half its thumb.
        let y = rect.minY + 14
        func x(_ fraction: Double) -> CGFloat { rect.minX + 13 + (rect.width - 26) * fraction }
        send(.leftMouseDown, at: NSPoint(x: x(from), y: y))
        for step in 1...12 {
            try await Task.sleep(for: .milliseconds(40))
            send(.leftMouseDragged, at: NSPoint(x: x(from + (to - from) * Double(step) / 12), y: y))
        }
        try await Task.sleep(for: .milliseconds(80))
        send(.leftMouseUp, at: NSPoint(x: x(to), y: y))
        try await Task.sleep(for: .milliseconds(300))
    }

    func pressOrMove(_ command: String, arguments: [String]) async throws {
        guard arguments.count == 3, let fx = Double(arguments[1]), let fy = Double(arguments[2]) else {
            throw ScriptError("\(command) <anchor> <x> <y>")
        }
        let rect = try frame(of: arguments[0])
        let target = NSPoint(x: rect.minX + rect.width * fx, y: rect.maxY - rect.height * fy)
        if command == "press" {
            send(.leftMouseDown, at: target)
            heldAt = target
        }
        guard let start = heldAt else { throw ScriptError("moveto needs press first") }
        // A few drag events on the way, so a gesture sees movement (and a speed) like a real drag.
        for step in 1...6 {
            try await Task.sleep(for: .milliseconds(30))
            let t = CGFloat(step) / 6
            send(.leftMouseDragged, at: NSPoint(x: start.x + (target.x - start.x) * t, y: start.y + (target.y - start.y) * t))
        }
        heldAt = target
        try await Task.sleep(for: .milliseconds(250))
    }

    func releaseMouse() async throws {
        guard let point = heldAt else { throw ScriptError("release needs press first") }
        send(.leftMouseUp, at: point)
        heldAt = nil
        try await Task.sleep(for: .milliseconds(300))
    }

    func typeText(_ text: String) async throws {
        for character in text {
            key(String(character), code: 0)
            try await Task.sleep(for: .milliseconds(30))
        }
    }

    func pressKey(_ name: String) async throws {
        switch name {
        case "return": key("\r", code: 36)
        case "tab": key("\t", code: 48)
        case "escape": key("\u{1b}", code: 53)
        case "up": key("\u{f700}", code: 126)
        case "down": key("\u{f701}", code: 125)
        case "left": key("\u{f702}", code: 123)
        case "right": key("\u{f703}", code: 124)
        case "command-k": key("k", code: 40, modifiers: .command)
        case "command-n": key("n", code: 45, modifiers: .command)
        default: throw ScriptError("unknown key \(name)")
        }
        try await Task.sleep(for: .milliseconds(200))
    }

    func key(_ characters: String, code: UInt16, modifiers: NSEvent.ModifierFlags = []) {
        guard let window else { return }
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            if let event = NSEvent.keyEvent(
                with: type, location: .zero, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, characters: characters,
                charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code
            ) {
                if type == .keyDown, modifiers.contains(.command), window.performKeyEquivalent(with: event) { continue }
                window.sendEvent(event)
            }
        }
    }

    func hitTest(_ anchor: String) throws {
        let point = try center(of: anchor)
        var view = window?.contentView?.hitTest(window?.contentView?.superview?.convert(point, from: nil) ?? point)
        var chain: [String] = []
        while let current = view { chain.append("\(type(of: current))\(current.frame.integral)"); view = current.superview }
        say("HIT \(anchor) at \(point): \(chain.joined(separator: " < "))")
    }

    func focus(_ anchor: String) async throws {
        // Clicks into a text field until its field editor has focus (the first click may only make the panel key).
        for _ in 0..<4 {
            if window?.firstResponder is NSTextView { return say("FOCUSED \(anchor)") }
            viaQueue = true
            defer { viaQueue = false }
            let rect = try frame(of: anchor)
            try await click(at: NSPoint(x: rect.minX + rect.width * 0.75, y: rect.midY))
            try await Task.sleep(for: .milliseconds(300))
        }
        throw ScriptError("\(anchor) did not take focus")
    }

    func clickStatus() async throws {
        // A click on the menu bar icon, delivered to its window like the system would.
        guard let statusWindow = app.statusItemWindow, let content = statusWindow.contentView else { throw ScriptError("no status item") }
        let point = NSPoint(x: content.bounds.midX, y: content.bounds.midY)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            if let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                              windowNumber: statusWindow.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
                                              pressure: type == .leftMouseDown ? 1 : 0) {
                NSApp.postEvent(event, atStart: false)
            }
        }
        try await Task.sleep(for: .milliseconds(800))
        say("PANEL presented=\(panel.isPresented)")
    }

    /// Scrolls the page by `points` (positive: further down the page) by moving the clip view of the
    /// page's scroll view, as a scroll wheel would. (A synthesised wheel event does not reach it.)
    func scroll(by points: CGFloat) {
        func scrollView(in view: NSView) -> NSScrollView? {
            if let found = view as? NSScrollView { return found }
            return view.subviews.lazy.compactMap(scrollView(in:)).first
        }
        guard let content = window?.contentView, let scrollView = scrollView(in: content),
              let document = scrollView.documentView else { return }
        let clip = scrollView.contentView
        let limit = max(0, document.frame.height - clip.bounds.height)
        var origin = clip.bounds.origin
        origin.y = min(max(origin.y + (document.isFlipped ? points : -points), 0), limit)
        clip.scroll(to: origin)
        scrollView.reflectScrolledClipView(clip)
    }

    /// Scrolls until the anchor is inside the scrolling area, roughly centred.
    func reveal(_ name: String) async throws {
        for _ in 0..<8 {
            let target = try frame(of: name)
            let area = try frame(of: "scroll")
            if target.minY >= area.minY - 1, target.maxY <= area.maxY + 1 { return }
            // Window coordinates grow upwards; content further down the page has a smaller y.
            scroll(by: area.midY - target.midY)
            try await Task.sleep(for: .milliseconds(350))
        }
        throw ScriptError("could not scroll \(name) into view")
    }
}
#endif
