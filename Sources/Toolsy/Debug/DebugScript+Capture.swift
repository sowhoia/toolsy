#if DEBUG
import AppKit

extension DebugScript.Runner {
    // MARK: Captures

    /// Captures the panel's region of the screen (a region capture shows the glass; a window capture
    /// does not), over a backdrop the size of the panel so nothing of the owner's screen is in it.
    func capture(_ name: String, anchor: String? = nil, windowOnly: Bool = false) async throws {
        guard let window else { throw ScriptError("the panel is not open") }
        if panel.isExpanded || windowOnly {
            guard anchor == nil else { throw ScriptError("dashboard captures take the whole window") }
            // A scripted dashboard stays behind the user's windows. Never include them in the capture.
            try await screencapture(["-o", "-l\(window.windowNumber)"], to: name)
            return
        }
        // The panel may still be on its way to a new height; the backdrop goes where it has come to rest.
        var covered = try panelRegion(in: window)
        for _ in 0..<4 {
            showBackdrop(covering: covered, behind: window)
            try await Task.sleep(for: .seconds(0.7))
            let settled = try panelRegion(in: window)
            if settled == covered { break }
            covered = settled
        }
        let wanted = try anchor.map { window.convertToScreen(try frame(of: $0)).insetBy(dx: -12, dy: -12) } ?? covered
        let region = wanted.intersection(covered)
        guard !region.isEmpty else { throw ScriptError("\(anchor ?? "the panel") is not on the panel now") }
        // Whatever another app shows in front of the backdrop would be in the picture. A notification
        // banner, which appears right where the panel hangs, leaves by itself.
        var patience = 20
        while case let owners = foreignWindows(over: region), !owners.isEmpty {
            guard patience > 0 else {
                throw ScriptError("not captured: a window of \(owners.joined(separator: ", ")) is in front of the panel")
            }
            patience -= 1
            try await Task.sleep(for: .seconds(0.5))
        }
        try await screencapture(region, to: name)
    }

    /// `count` pictures of the panel's region as fast as they can be taken, to see something move. The panel must be over the
    /// backdrop already, and nothing is waited for.
    func burst(_ name: String, count: Int) async throws {
        guard let window else { throw ScriptError("the panel is not open") }
        for index in 0..<count {
            try await screencapture(try panelRegion(in: window), to: "\(name)-\(index)")
        }
    }

    /// The apps whose windows are in front of the backdrop and reach into `region` (in screen coordinates).
    func foreignWindows(over region: NSRect) -> [String] {
        guard let backdrop, let windows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] else {
            return []
        }
        // Quartz counts from the top left of the main display.
        let screenHeight = NSScreen.screens.first?.frame.height ?? 0
        let target = CGRect(x: region.minX, y: screenHeight - region.maxY, width: region.width, height: region.height)
        var owners: [String] = []
        // The list runs from the front to the back, so what comes after the backdrop is behind it.
        for window in windows.prefix(while: { $0[kCGWindowNumber as String] as? Int != backdrop.windowNumber }) {
            guard window[kCGWindowOwnerPID as String] as? pid_t != ProcessInfo.processInfo.processIdentifier,
                  window[kCGWindowAlpha as String] as? Double != 0,
                  let bounds = window[kCGWindowBounds as String] as? NSDictionary,
                  CGRect(dictionaryRepresentation: bounds)?.intersects(target) == true else { continue }
            owners.append(window[kCGWindowOwnerName as String] as? String ?? "another app")
        }
        return owners
    }

    /// The part of its window the panel occupies right now: the glass and the inset around it. The
    /// window itself is as tall as the panel may get and transparent below it.
    func panelRegion(in window: NSWindow) throws -> NSRect {
        window.convertToScreen(try frame(of: "panel")).insetBy(dx: -Metrics.panelInset, dy: -Metrics.panelInset)
    }

    /// Only the menu bar icon itself, none of its neighbours.
    func captureStatusItem(_ name: String) async throws {
        guard let frame = app.statusItemFrame else { throw ScriptError("no status item") }
        try await Task.sleep(for: .seconds(0.4))
        try await screencapture(frame, to: name)
    }

    func screencapture(_ frame: NSRect, to name: String) async throws {
        let screenHeight = NSScreen.screens.first?.frame.height ?? 0
        let region = "\(Int(frame.minX)),\(Int(screenHeight - frame.maxY)),\(Int(frame.width)),\(Int(frame.height))"
        try await screencapture(["-R", region], to: name)
    }

    private func screencapture(_ arguments: [String], to name: String) async throws {
        let file = captureFolder.appending(path: "\(name).png")
        let process = Process()
        process.executableURL = URL(filePath: "/usr/sbin/screencapture")
        process.arguments = ["-x"] + arguments + [file.path(percentEncoded: false)]
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            process.terminationHandler = { _ in continuation.resume() }
            do { try process.run() } catch { continuation.resume(throwing: error) }
        }
        guard process.terminationStatus == 0 else { throw ScriptError("screencapture failed (\(process.terminationStatus))") }
        say("CAPTURE \(file.path(percentEncoded: false))")
    }

    func showBackdrop(covering region: NSRect, behind panelWindow: NSWindow) {
        let backdrop = self.backdrop ?? {
            let made = NSWindow(contentRect: region, styleMask: .borderless, backing: .buffered, defer: false)
            made.isReleasedWhenClosed = false
            made.ignoresMouseEvents = true
            made.hasShadow = false
            made.level = NSWindow.Level(rawValue: panelWindow.level.rawValue - 1)
            made.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .transient]
            made.contentView = BackdropView()
            self.backdrop = made
            return made
        }()
        backdrop.setFrame(region, display: true)
        backdrop.contentView?.needsDisplay = true
        backdrop.orderFront(nil)
    }
}

/// A desktop-like gradient with soft colour, so the glass in captures has something to refract.
private final class BackdropView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let colors: [NSColor] = dark
            ? [NSColor(srgbRed: 0.10, green: 0.12, blue: 0.22, alpha: 1), NSColor(srgbRed: 0.22, green: 0.10, blue: 0.26, alpha: 1),
               NSColor(srgbRed: 0.05, green: 0.20, blue: 0.24, alpha: 1)]
            : [NSColor(srgbRed: 0.66, green: 0.78, blue: 0.95, alpha: 1), NSColor(srgbRed: 0.93, green: 0.76, blue: 0.86, alpha: 1),
               NSColor(srgbRed: 0.72, green: 0.90, blue: 0.84, alpha: 1)]
        NSGradient(colors: colors)?.draw(in: bounds, angle: -60)
        for (index, color) in [NSColor.systemOrange, .systemTeal, .systemPurple].enumerated() {
            let size = bounds.width * 0.7
            let center = NSPoint(x: bounds.width * [0.15, 0.9, 0.3][index], y: bounds.height * [0.8, 0.45, 0.1][index])
            let blob = NSRect(x: center.x - size / 2, y: center.y - size / 2, width: size, height: size)
            NSGradient(colors: [color.withAlphaComponent(dark ? 0.35 : 0.45), color.withAlphaComponent(0)])?
                .draw(in: NSBezierPath(ovalIn: blob), relativeCenterPosition: .zero)
        }
    }
}
#endif
