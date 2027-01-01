import AppKit
@preconcurrency import ApplicationServices
import UniformTypeIdentifiers
import Vision

/// The empty environment is a private, inert clipboard. In particular, constructing one never asks AppKit for .general.
struct ClipboardAccess {
    var changeCount: () -> Int = { 0 }
    var denied: () -> Bool = { false }
    /// macOS will put a question before every copy that is read, until the user allows Toolsy for good.
    var asks: () -> Bool = { false }
    var read: (_ excluded: [String: String]) -> (ClipPayload, ClipSource)? = { _ in nil }
    var write: (ClipPayload, _ plain: Bool) -> Bool = { _, _ in true }
    var observe: (_ present: @escaping (Bool) -> Void, _ leaving: @escaping (ClipSource) -> Void) -> Void = { _, _ in }
    var stop: () -> Void = {}
    var trusted: (_ request: Bool) -> Bool = { _ in true }
    var paste: (_ change: Int) async -> Bool = { _ in true }
    var open: (URL) -> Bool = { _ in true }
    var reveal: ([URL]) -> Bool = { _ in true }
    var save: (Data, ClipPayload.PictureFormat) async throws -> Void = { _, _ in }
    var recognise: (Data) async throws -> String = { _ in "" }
    var icon: (String) -> NSImage? = { _ in nil }
    var fileIcon: (URL) -> NSImage? = { _ in nil }
    var announce: (String) -> Void = { _ in }
    var hud: (String, String) -> Void = { _, _ in }
    var runningApps: () -> [ToolChoice] = { [] }
    var chooseApp: (PanelState) async throws -> ClipSource? = { _ in nil }

    static var simulated: Self {
        #if DEBUG
        // The only picture in a scripted history is the studio pass.
        Self(recognise: { _ in
            Bundle.main.preferredLocalizations.first == "ru" ? "СЕВЕР\nСТУДИЯ / ЗАЛ 04" : "NORTH\nSTUDIO / ROOM 04"
        }, icon: { id in
            let icons = ["studio.mail": "envelope.fill", "studio.messages": "message.fill",
                         "studio.figma": "square.stack.3d.up.fill", "studio.paper": "doc.text.fill"]
            return icons[id].flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }
        }, runningApps: {
            let ru = Bundle.main.preferredLocalizations.first == "ru"
            return [ToolChoice(id: "studio.mail", name: ru ? "Почта" : "Mail"), ToolChoice(id: "studio.paper", name: "Paper"),
                    ToolChoice(id: "studio.messages", name: ru ? "Сообщения" : "Messages"), ToolChoice(id: "studio.figma", name: "Figma")]
        }, chooseApp: { _ in ClipSource(id: "studio.editor", name: "Editor") })
        #else
        Self()
        #endif
    }

    static func live() -> Self {
        let mac = MacClipboard()
        return Self(changeCount: { NSPasteboard.general.changeCount }, denied: {
            if #available(macOS 15.4, *) { return NSPasteboard.general.accessBehavior == .alwaysDeny }
            return false
        }, asks: {
            if #available(macOS 15.4, *) { return NSPasteboard.general.accessBehavior == .ask }
            return false
        }, read: mac.read, write: mac.write, observe: mac.observe, stop: mac.stop, trusted: { request in
            if !request { return AXIsProcessTrusted() }
            return AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue(): true] as CFDictionary)
        }, paste: mac.paste, open: { NSWorkspace.shared.open($0) }, reveal: { urls in
            guard urls.allSatisfy({ FileManager.default.fileExists(atPath: $0.path) }) else { return false }
            NSWorkspace.shared.activateFileViewerSelecting(urls)
            return true
        }, save: { data, format in
            let save = NSSavePanel()
            save.allowedContentTypes = [format.type]
            save.nameFieldStringValue = String(localized: "Picture") + "." + format.rawValue
            guard save.runModal() == .OK, let url = save.url else { return }
            try await Task.detached { try data.write(to: url, options: .atomic) }.value
        }, recognise: { data in
            try await Task.detached(priority: .userInitiated) {
                let request = VNRecognizeTextRequest()
                request.recognitionLevel = .accurate
                request.recognitionLanguages = ["en-US", "ru-RU"]
                try VNImageRequestHandler(data: data).perform([request])
                return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
            }.value
        }, icon: mac.icon, fileIcon: { url in
            NSWorkspace.shared.icon(for: UTType(filenameExtension: url.pathExtension) ?? .data)
        }, announce: VoiceOver.announce, hud: ToolHUD.show, runningApps: {
            NSWorkspace.shared.runningApplications.compactMap { app in
                guard app.activationPolicy == .regular, !app.isTerminated, let id = app.bundleIdentifier else { return nil }
                return ToolChoice(id: id, name: app.localizedName ?? id)
            }
        }, chooseApp: { panel in
            let open = NSOpenPanel()
            open.allowedContentTypes = [.applicationBundle]
            open.directoryURL = FileManager.default.urls(for: .applicationDirectory, in: .localDomainMask).first
            guard let url = await panel.chooseFiles(open).first else { return nil }
            guard let id = Bundle(url: url)?.bundleIdentifier, !id.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
            return ClipSource(id: id, name: url.deletingPathExtension().lastPathComponent)
        })
    }
}

extension ClipPayload.PictureFormat {
    var type: UTType {
        switch self {
        case .png: .png
        case .jpeg: .jpeg
        case .tiff: .tiff
        }
    }
}

private final class MacClipboard {
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    private var previous: NSRunningApplication?
    private var target: NSRunningApplication?
    private let icons = NSCache<NSString, NSImage>()

    func icon(_ id: String) -> NSImage? {
        if let icon = icons.object(forKey: id as NSString) { return icon }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { return nil }
        let icon = NSWorkspace.shared.icon(forFile: url.path)
        icons.countLimit = 64
        icons.setObject(icon, forKey: id as NSString)
        return icon
    }

    private func source(_ app: NSRunningApplication?) -> ClipSource? {
        guard let app, let id = app.bundleIdentifier ?? app.localizedName else { return nil }
        return ClipSource(id: id, name: app.localizedName ?? id)
    }

    func observe(present: @escaping (Bool) -> Void, leaving: @escaping (ClipSource) -> Void) {
        stop()
        let center = NSWorkspace.shared.notificationCenter
        let distributed = DistributedNotificationCenter.default()
        func listen(_ center: NotificationCenter, _ name: Notification.Name, _ run: @escaping @MainActor () -> Void) {
            let token = center.addObserver(forName: name, object: nil, queue: .main) { _ in MainActor.assumeIsolated { run() } }
            observers.append((center, token))
        }
        func update() {
            let session = CGSessionCopyCurrentDictionary() as? [String: Any]
            let unlocked = session?["CGSSessionScreenIsLocked"] as? Bool != true
            present(unlocked && AppActivity.isSessionOnConsole() && CGDisplayIsAsleep(CGMainDisplayID()) == 0)
        }
        for name in Absence.notifications { listen(center, name) { present(false) } }
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification,
                     NSWorkspace.sessionDidBecomeActiveNotification] {
            listen(center, name, update)
        }
        listen(distributed, .init("com.apple.screenIsLocked")) { present(false) }
        listen(distributed, .init("com.apple.screenIsUnlocked"), update)
        observeFront()
        listen(center, NSWorkspace.didActivateApplicationNotification) { [weak self] in
            guard let self else { return }
            if let source = self.source(self.previous) { leaving(source) }
            self.observeFront()
        }
        update()
    }

    private func observeFront() {
        previous = NSWorkspace.shared.frontmostApplication
        if let previous, previous != .current { target = previous }
    }

    func stop() {
        for (center, token) in observers { center.removeObserver(token) }
        observers.removeAll()
        previous = nil
        target = nil
    }

    func read(excluding excluded: [String: String]) -> (ClipPayload, ClipSource)? {
        guard let front = source(NSWorkspace.shared.frontmostApplication), !front.isPrivate(excluding: excluded),
              let items = NSPasteboard.general.pasteboardItems, let item = items.first,
              items.allSatisfy({ ClipSource.allows($0.types.map(\.rawValue)) }) else { return nil }

        // Some clipboard utilities publish the original bundle ID. Check every item before asking for any content.
        var origin = front
        for part in items {
            guard let id = part.string(forType: .init("org.nspasteboard.source")), !id.isEmpty else { continue }
            let source = ClipSource(id: id, name: id)
            guard !source.isPrivate(excluding: excluded) else { return nil }
            if id != front.id { origin = source }
        }

        let files = items.compactMap { $0.string(forType: .fileURL).flatMap(URL.init(string:)) }.filter(\.isFileURL)
        if !files.isEmpty { return (.files(files), origin) }
        if let link = item.string(forType: .URL) {
            return (.text(link, rtf: item.data(forType: .rtf), html: item.data(forType: .html)), origin)
        }
        for format in [ClipPayload.PictureFormat.png, .jpeg, .tiff] {
            if let data = item.data(forType: .init(format.type.identifier)) { return (.picture(data, format), origin) }
        }
        let rtf = item.data(forType: .rtf), html = item.data(forType: .html)
        // Importing HTML in an attributed string can fetch external resources.
        guard let text = item.string(forType: .string) ?? rtf.flatMap({ NSAttributedString(rtf: $0, documentAttributes: nil)?.string })
        else { return nil }
        return (.text(text, rtf: rtf, html: html), origin)
    }

    func write(_ value: ClipPayload, plain: Bool) -> Bool {
        let board = NSPasteboard.general
        let item = NSPasteboardItem()
        switch value {
        case .text(let text, let rtf, let html):
            guard item.setString(text, forType: .string) else { return false }
            if let rtf, !item.setData(rtf, forType: .rtf) { return false }
            if let html, !item.setData(html, forType: .html) { return false }
            if !plain, let url = value.link, !item.setString(url.absoluteString, forType: .URL) { return false }
        case .picture(let data, let format):
            guard item.setData(data, forType: .init(format.type.identifier)) else { return false }
        case .files(let urls):
            board.clearContents()
            return board.writeObjects(urls as [NSURL])
        }
        board.clearContents()
        return board.writeObjects([item])
    }

    /// Never send keystrokes to a replacement app or paste something that changed while focus was moving.
    func paste(change: Int) async -> Bool {
        guard let target, !target.isTerminated, target.isActive || target.activate(options: []) else { return false }
        do { try await Task.sleep(for: .milliseconds(150)) } catch { return false }
        guard !Task.isCancelled, target.isActive, !target.isTerminated, NSPasteboard.general.changeCount == change,
              let down = CGEvent(keyboardEventSource: nil, virtualKey: 9, keyDown: true),
              let up = CGEvent(keyboardEventSource: nil, virtualKey: 9, keyDown: false) else { return false }
        for event in [down, up] {
            event.flags = .maskCommand
            event.postToPid(target.processIdentifier)
        }
        return true
    }
}
