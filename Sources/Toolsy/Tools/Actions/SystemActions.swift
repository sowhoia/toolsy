import AppKit
import Observation

@Observable
final class SystemActions {
    enum State: Equatable {
        case busy, done, failed(String)
    }

    let sound: Sound
    private(set) var states: [Tool: State] = [:]
    private(set) var lastColour: String?
    private(set) var disks: [URL]?
    private(set) var diskError: String?
    private var switches: [ToolKind: Bool] = [:]
    @ObservationIgnored private let panel: PanelState
    @ObservationIgnored let calls: ActionCalls
    @ObservationIgnored let simulation: SimulatedActions?
    @ObservationIgnored private let putOnShelf: ((Data, String) async throws -> Void)?
    @ObservationIgnored private var observing = false
    @ObservationIgnored private var tasks: [Tool: Task<Void, Never>] = [:]
    @ObservationIgnored private var listing: Task<[ToolChoice], Error>?
    @ObservationIgnored private var permissionDialog: UUID?
    @ObservationIgnored private var stopped = false
    @ObservationIgnored private var readingDisks: Task<Void, Never>?
    @ObservationIgnored var presentPanel: () -> Void = {}

    convenience init(panel: PanelState, isSimulated: Bool, shelf: ShelfModel? = nil) {
        let simulation = isSimulated ? SimulatedActions() : nil
        self.init(panel: panel, calls: simulation?.calls ?? .live(), simulation: simulation) { data, name in
            guard let shelf else { throw ActionError(String(localized: "Screenshot copied. Shelf unavailable.")) }
            if let failure = shelf.readError { throw ActionError(failure) }
            let previous = shelf.error
            let first = shelf.items.first?.id
            shelf.add(data, named: name)
            await shelf.waitForWork()
            if let failure = shelf.error, failure != previous || shelf.items.first?.id == first {
                throw ActionError(failure)
            }
        }
    }

    init(panel: PanelState, calls: ActionCalls, simulation: SimulatedActions? = nil,
         putOnShelf: ((Data, String) async throws -> Void)? = nil) {
        self.panel = panel
        self.calls = calls
        self.simulation = simulation
        self.putOnShelf = putOnShelf
        sound = Sound(source: calls.sound)
        panel.addSamplingHandler { [weak self] visible in self?.observe(visible) }
    }

    private func observe(_ visible: Bool) {
        guard !stopped else { return }
        observing = visible
        sound.observe(visible)
        if visible {
            calls.observe { [weak self] in
                Task { @MainActor in self?.refresh() }
            }
            refresh()
        } else {
            calls.observe(nil)
            readingDisks?.cancel()
        }
    }

    func stop() {
        guard !stopped else { return }
        stopped = true
        observing = false
        calls.observe(nil)
        sound.stop()
        readingDisks?.cancel()
        listing?.cancel()
        for task in tasks.values { task.cancel() }
        tasks.removeAll()
        states.removeAll()
        if let permissionDialog, panel.dialog?.id == permissionDialog { panel.dismissDialog(confirmed: false) }
        calls.stop()
    }

    /// The command belongs to both the open chooser and the app's lifetime.
    func listShortcuts() async throws -> [ToolChoice] {
        try Task.checkCancellation()
        guard !stopped else { throw CancellationError() }
        listing?.cancel()
        let task = Task {
            try Task.checkCancellation()
            return try await calls.shortcuts()
        }
        listing = task
        defer { if listing == task { listing = nil } }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    func refresh() {
        guard observing else { return }
        switches = calls.switches()
        readingDisks?.cancel()
        readingDisks = Task {
            do {
                let urls = try await calls.disks()
                guard !Task.isCancelled else { return }
                disks = urls
                diskError = nil
            } catch {
                guard !Task.isCancelled else { return }
                disks = nil
                diskError = error.localizedDescription
            }
        }
    }

    func isOn(_ tool: Tool) -> Bool? {
        tool.kind == .microphone ? sound.state.microphoneOn : switches[tool.kind]
    }

    func disabled(_ tool: Tool) -> Bool {
        states[tool] == .busy || (tool.kind.behaviour == .switches && isOn(tool) == nil)
    }

    func use(_ tool: Tool) {
        use(tool, fromKeys: false)
    }

    func use(_ tool: Tool, fromKeys: Bool) {
        guard !stopped, states[tool] != .busy, tool.kind.behaviour == .switches || tool.kind.behaviour == .acts else { return }
        // Two interactive pickers must never compete for the same mouse event.
        if tool.kind.needsScreen, states.contains(where: { $0.key.kind.needsScreen && $0.value == .busy }) { return }
        tasks[tool]?.cancel()
        states[tool] = .busy
        tasks[tool] = Task {
            // A second press can replace the task while its completion tick is still showing.
            defer { if !Task.isCancelled { tasks[tool] = nil } }
            do {
                try Task.checkCancellation()
                let outcome = try await perform(tool)
                try Task.checkCancellation()
                guard let result = outcome else { states[tool] = nil; return }
                states[tool] = .done
                if fromKeys || !panel.isPresented || tool.kind.needsScreen {
                    calls.hud(result, symbol(for: tool))
                } else {
                    calls.announce(result)
                }
                try await Task.sleep(for: .milliseconds(1400))
                try Task.checkCancellation()
                states[tool] = nil
            } catch {
                guard !Task.isCancelled else { return }
                let reason = error.localizedDescription
                states[tool] = .failed(reason)
                if panel.isPresented, panel.dialog == nil {
                    panel.confirm(ConfirmationRequest(title: tool.title, message: reason, icon: "exclamationmark.triangle",
                                                      iconTint: .orange, confirmTitle: String(localized: "Close"), cancelTitle: nil))
                } else {
                    calls.hud(reason, "exclamationmark.triangle.fill")
                }
            }
        }
    }

    private func symbol(for tool: Tool) -> String {
        if tool.kind == .microphone, isOn(tool) == false { return "mic.slash.fill" }
        return tool.kind.symbol
    }

    /// Nil is a cancellation. Do not announce success when the user presses Escape.
    private func perform(_ tool: Tool) async throws -> String? {
        if tool.kind == .screenshot || tool.kind == .screenText {
            guard try await canCapture(tool.kind) else { return nil }
        }
        if tool.kind.needsScreen || tool.kind == .lock || tool.kind == .screenSaver || tool.kind == .launch {
            panel.stepAside()
            // orderOut is synchronous, but the compositor has yet to paint the window below.
            try await Task.sleep(for: .milliseconds(120))
            try Task.checkCancellation()
            if !panel.isExpanded && panel.isVisible { return nil }
        }
        switch tool.kind {
        case .microphone:
            let on = try await sound.toggleMicrophone()
            return on ? String(localized: "Microphone on") : String(localized: "Microphone off")
        case .darkMode, .nightShift:
            // A global key may be the first action since the last time the panel was visible.
            switches = calls.switches()
            guard let previous = isOn(tool) else { throw ActionError.unavailable }
            try calls.change(tool.kind, !previous)
            switches = calls.switches()
            if isOn(tool) != !previous {
                try await Task.sleep(for: .milliseconds(250))
                switches = calls.switches()
            }
            guard isOn(tool) == !previous else { throw ActionError.unavailable }
            if tool.kind == .darkMode { return previous ? String(localized: "Dark Mode off") : String(localized: "Dark Mode on") }
            return previous ? String(localized: "Night Shift off") : String(localized: "Night Shift on")
        case .screenshot:
            guard let png = try await calls.screenshot() else { return nil }
            try Task.checkCancellation()
            try calls.copyImage(png)
            guard let putOnShelf else { throw ActionError(String(localized: "Screenshot copied. Shelf unavailable.")) }
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
            let stamp = formatter.string(from: .now)
            try await putOnShelf(png, tool.title + " " + stamp + ".png")
            return String(localized: "Screenshot copied")
        case .screenText:
            guard let text = try await calls.readScreen() else { return nil }
            try Task.checkCancellation()
            guard !text.isEmpty else { throw ActionError(String(localized: "No text or code found. Select a larger area.")) }
            try calls.copy(text)
            return String(localized: "Text copied: \(text.count) characters")
        case .colour:
            guard let hex = try await calls.sample() else { return nil }
            try Task.checkCancellation()
            try calls.copy(hex)
            lastColour = hex
            return String(localized: "\(hex) copied")
        case .lock:
            try calls.lock()
            return String(localized: "Screen locked")
        case .screenSaver:
            try await calls.saver()
            return tool.title
        case .eject:
            let urls = try await calls.disks()
            guard !urls.isEmpty else { throw ActionError(String(localized: "No disks to eject")) }
            defer { refresh() }
            var failures: [String] = []
            for url in urls {
                try Task.checkCancellation()
                do { try await calls.eject(url) }
                catch { failures.append(url.lastPathComponent) }
            }
            if !failures.isEmpty {
                let names = failures.joined(separator: ", ")
                throw ActionError(String(localized: "Could not eject \(names). Close any files in use and try again."))
            }
            return String(localized: "Disks ejected")
        case .launch:
            guard let url = tool.argument.flatMap(ToolChoice.target) else { throw ActionError.unavailable }
            try await calls.open(url)
            return tool.title
        case .shortcut:
            guard let shortcut = tool.argument.flatMap(ToolChoice.shortcut) else { throw ActionError.unavailable }
            try await calls.run(shortcut.id)
            return String(localized: "\(shortcut.name) finished")
        default: return nil
        }
    }

    private func canCapture(_ kind: ToolKind) async throws -> Bool {
        if calls.screenAccess(false) { return true }
        if !panel.isPresented { presentPanel() }
        let reason = kind == .screenshot
            ? String(localized: "Toolsy needs access to capture the area you select. The picture goes to the clipboard and the shelf.")
            : String(localized: "Toolsy needs access to read the area you select. Text and codes are recognised on this Mac.")
        guard panel.isPresented, try await ask(ConfirmationRequest(
            title: String(localized: "Allow Screen Recording?"), message: reason,
            icon: "rectangle.dashed", confirmTitle: String(localized: "Continue")
        )) else { return false }
        if await panel.holdingOpen({ calls.screenAccess(true) }) { return true }
        if try await ask(ConfirmationRequest(
            title: String(localized: "Screen Recording is off"),
            message: String(localized: "Allow Toolsy in Privacy & Security, then quit and reopen Toolsy."),
            icon: "lock.fill", confirmTitle: String(localized: "Open System Settings")
        )) { try calls.settings() }
        return false
    }

    private func ask(_ request: ConfirmationRequest) async throws -> Bool {
        try Task.checkCancellation()
        permissionDialog = request.id
        defer { permissionDialog = nil }
        let result = await panel.ask(request)
        try Task.checkCancellation()
        return result
    }
}

private extension ToolKind {
    var needsScreen: Bool { self == .screenshot || self == .screenText || self == .colour }
}
