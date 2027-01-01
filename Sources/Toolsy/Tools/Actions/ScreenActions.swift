import AppKit
import OSLog
import ScreenCaptureKit
import ToolsyShared
import Vision

final class ScreenActions {
    private var captureFolder: URL?
    private var sampleReply: CheckedContinuation<NSColor?, Never>?

    func stop() {
        ScreenSelection.cancel()
        sampleReply?.resume(returning: nil)
        sampleReply = nil
        discardCapture()
    }

    /// A second copy can replace the general pasteboard before screencapture even exits.
    func screenshot(run: (ProcessRunner.Request) async throws -> CommandResult = ProcessRunner.run) async throws -> Data? {
        try Task.checkCancellation()
        let folder = FileManager.default.temporaryDirectory.appending(path: "Toolsy-\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        captureFolder = folder
        defer { discardCapture() }
        let file = folder.appending(path: "Screenshot.png")
        try ToolFile.write(Data(), to: file)
        let capture = ProcessRunner.Request(executable: URL(filePath: "/usr/sbin/screencapture"),
                                            arguments: ["-i", "-t", "png", file.path(percentEncoded: false)],
                                            environment: ProcessInfo.processInfo.environment, timeout: 180)
        let result = try await run(capture)
        try Task.checkCancellation()
        if !result.succeeded {
            if !result.timedOut, result.exitCode == 1, result.stderr.isEmpty { return nil }
            throw ActionError(String(localized: "Could not take a screenshot. Check Screen Recording in System Settings."))
        }
        return try await Self.readPicture(file)
    }

    @concurrent private static func readPicture(_ file: URL) async throws -> Data? {
        let path = file.path(percentEncoded: false)
        // After Escape the file is empty or gone.
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        // The system tool may replace the file rather than write through the original descriptor.
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
        let png = try Data(contentsOf: file)
        return png.isEmpty ? nil : png
    }

    private func discardCapture() {
        guard let captureFolder else { return }
        do {
            try FileManager.default.removeItem(at: captureFolder)
            self.captureFolder = nil
        } catch {
            Logger(subsystem: ToolsyPaths.bundleIdentifier, category: "screenshot")
                .error("Cannot remove temporary screenshot: \(error.localizedDescription)")
        }
    }

    static func imageItem(_ png: Data) throws -> NSPasteboardItem {
        let item = NSPasteboardItem()
        guard item.setData(png, forType: .png),
              item.setString(ToolsyPaths.bundleIdentifier, forType: .init("org.nspasteboard.source")) else {
            throw ActionError(String(localized: "Couldn’t copy. Try again."))
        }
        return item
    }

    func sample() async throws -> String? {
        let value: NSColor? = await withCheckedContinuation { continuation in
            sampleReply = continuation
            NSColorSampler().show { [weak self] colour in
                MainActor.assumeIsolated {
                    self?.sampleReply?.resume(returning: colour)
                    self?.sampleReply = nil
                }
            }
        }
        guard let value else { return nil }
        guard let rgb = value.usingColorSpace(.sRGB) else { throw ActionError(String(localized: "Could not read this colour.")) }
        return SpectrumPoint.hex(red: rgb.redComponent, green: rgb.greenComponent, blue: rgb.blueComponent)
    }

    /// An OCR selection can contain private text. Keep the pixels out of both the file system and clipboard history.
    static func read() async throws -> String? {
        guard let area = await ScreenSelection.choose() else { return nil }
        try Task.checkCancellation()
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        try Task.checkCancellation()
        guard let display = content.displays.first(where: { $0.displayID == area.display }) else {
            throw ActionError(String(localized: "Display disconnected. Select the area again."))
        }
        let filter = SCContentFilter(display: display, excludingWindows: [])
        let configuration = SCStreamConfiguration()
        configuration.sourceRect = area.rect
        configuration.width = Int(area.rect.width * area.scale)
        configuration.height = Int(area.rect.height * area.scale)
        configuration.showsCursor = false
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
        return try await recognise(image)
    }

    @concurrent private static func recognise(_ image: CGImage) async throws -> String {
        try Task.checkCancellation()
        let text = VNRecognizeTextRequest()
        text.recognitionLevel = .accurate
        text.recognitionLanguages = ["ru-RU", "en-US"]
        let codes = VNDetectBarcodesRequest()
        try VNImageRequestHandler(cgImage: image).perform([text, codes])
        let lines = (text.results ?? []).compactMap { $0.topCandidates(1).first?.string }
        let values = (codes.results ?? []).compactMap(\.payloadStringValue)
        return combined(lines: lines, codes: values)
    }

    nonisolated static func combined(lines: [String], codes: [String]) -> String {
        var seen = Set(lines)
        return (lines + codes.filter { seen.insert($0).inserted }).joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

private final class ScreenSelection: NSView {
    struct Area {
        let display: CGDirectDisplayID
        let rect: CGRect
        let scale: CGFloat
    }

    private final class Overlay: NSPanel {
        override var canBecomeKey: Bool { true }
    }

    private var start: CGPoint?
    private var selection: CGRect = .zero
    private var finish: ((Area?) -> Void)?
    private static weak var active: ScreenSelection?

    static func cancel() { active?.finish?(nil) }

    static func choose() async -> Area? {
        let overlays = NSScreen.screens.map { screen in
            let panel = Overlay(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel],
                                backing: .buffered, defer: false)
            panel.level = .screenSaver
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            panel.backgroundColor = .clear
            panel.isOpaque = false
            panel.hasShadow = false
            panel.hidesOnDeactivate = false
            panel.contentView = ScreenSelection(frame: NSRect(origin: .zero, size: screen.frame.size))
            return panel
        }
        guard !overlays.isEmpty else { return nil }
        return await withCheckedContinuation { continuation in
            for panel in overlays {
                guard let view = panel.contentView as? ScreenSelection else { continue }
                active = view
                view.finish = { area in
                    active = nil
                    for overlay in overlays {
                        (overlay.contentView as? ScreenSelection)?.finish = nil
                        overlay.orderOut(nil)
                    }
                    continuation.resume(returning: area)
                }
                panel.orderFrontRegardless()
                panel.makeFirstResponder(view)
            }
            (overlays.first { $0.frame.contains(NSEvent.mouseLocation) } ?? overlays.first)?.makeKey()
            VoiceOver.announce(String(localized: "Drag to select text or a code. Press Escape to cancel."))
        }
    }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }
    override func cancelOperation(_ sender: Any?) { finish?(nil) }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { finish?(nil) } else { super.keyDown(with: event) }
    }
    override func rightMouseDown(with event: NSEvent) { finish?(nil) }

    override func mouseDown(with event: NSEvent) {
        start = event.locationInWindow
        selection = .zero
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start else { return }
        let point = event.locationInWindow
        selection = CGRect(x: start.x, y: start.y, width: point.x - start.x, height: point.y - start.y)
            .standardized.intersection(bounds).integral
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        mouseDragged(with: event)
        guard let screen = window?.screen, let id = screen.deviceDescription[.init("NSScreenNumber")] as? CGDirectDisplayID,
              selection.width > 2, selection.height > 2 else { finish?(nil); return }
        let rect = CGRect(x: selection.minX, y: bounds.height - selection.maxY, width: selection.width, height: selection.height)
        finish?(Area(display: id, rect: rect, scale: screen.backingScaleFactor))
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.withAlphaComponent(0.28).setFill()
        bounds.fill()
        guard !selection.isEmpty else { return }
        NSColor.clear.setFill()
        selection.fill(using: .copy)
        NSColor.white.setStroke()
        NSBezierPath(rect: selection).stroke()
    }
}
