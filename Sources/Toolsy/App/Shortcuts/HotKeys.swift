import AppKit
import Observation

/// What can be done from anywhere with a combination of keys.
enum HotKeyAction: String, CaseIterable, Sendable {
    case openPanel = "open", clipboard, pasteNext = "paste-next", search, shelf, note, screenshot, screenText = "screen-text",
         colour = "color", darkMode = "dark-mode", microphone, lock

    /// The tool it uses, for those that are one.
    var tool: Tool? {
        switch self {
        case .openPanel, .search, .clipboard, .pasteNext, .shelf, .note: nil
        case .screenshot: Tool(kind: .screenshot)
        case .screenText: Tool(kind: .screenText)
        case .colour: Tool(kind: .colour)
        case .darkMode: Tool(kind: .darkMode)
        case .microphone: Tool(kind: .microphone)
        case .lock: Tool(kind: .lock)
        }
    }
}

extension HotKeyAction {
    var title: String {
        switch self {
        case .openPanel: String(localized: "Open Toolsy")
        case .search: String(localized: "Search Toolsy")
        case .clipboard: String(localized: "Quick clipboard")
        case .pasteNext: String(localized: "Paste next")
        case .shelf: ToolKind.shelf.name
        case .note: String(localized: "New note")
        default: tool?.title ?? ""
        }
    }

    var symbol: String {
        switch self {
        case .openPanel: MenuBarImage.icon
        case .search: "magnifyingglass"
        case .clipboard: ToolKind.clipboard.symbol
        case .pasteNext: "list.number"
        case .shelf: ToolKind.shelf.symbol
        case .note: "square.and.pencil"
        default: tool?.kind.symbol ?? ""
        }
    }
}

/// Registration follows the combination, not the action. Moving a key never releases it to another app in between.
@Observable
final class HotKeys {
    @ObservationIgnored var perform: (HotKeyAction) -> Void = { _ in }
    @ObservationIgnored private let file: URL
    @ObservationIgnored private let isSimulated: Bool
    @ObservationIgnored private var registry: (any ShortcutRegistry)?
    private(set) var bindings: [HotKeyAction: KeyCombination] = [:]
    private(set) var refused: Set<HotKeyAction> = []
    private(set) var recording: HotKeyAction?
    private(set) var movedTo: HotKeyAction?
    private(set) var message: String?
    private(set) var error: String?

    private struct Saved: Codable {
        let version: Int
        var keys: [String: KeyCombination]
    }

    init(file: URL, isSimulated: Bool, registry: (any ShortcutRegistry)? = nil) {
        self.file = file
        self.isSimulated = isSimulated
        self.registry = registry
    }

    /// Production alone opts in to Carbon. Tests can inject a registry with no connection to the system.
    #if !DEBUG
    func enableGlobalKeys() {
        if !isSimulated { registry = CarbonShortcuts() }
    }
    #endif

    func start() {
        do {
            guard let saved = try ToolFile.read(Saved.self, from: file) else { return }
            guard saved.version == 1 else { throw CocoaError(.fileReadUnknown) }
            var unique: Set<KeyCombination> = []
            for action in HotKeyAction.allCases {
                guard let key = saved.keys[action.rawValue], key.isValid, unique.insert(key).inserted else { continue }
                bindings[action] = key
                if !register(key) { refused.insert(action) }
            }
        } catch {
            self.error = String(localized: "Can’t read Shortcuts.json. Recording a shortcut will replace it.")
        }
    }

    func stop() {
        recording = nil
        registry?.stop()
    }

    func record(_ action: HotKeyAction?) {
        recording = action
        movedTo = nil
        message = nil
    }

    @discardableResult
    func receive(code: UInt16, flags: NSEvent.ModifierFlags) -> Bool {
        guard let action = recording else { return false }
        switch code {
        case 53: record(nil)
        case 51, 117: assign(nil, to: action)
        default:
            let key = KeyCombination(code: code, flags: flags)
            guard key.isValid else {
                message = String(localized: "Include ⌘, ⌃ or ⌥, or press a function key.")
                return true
            }
            assign(key, to: action)
        }
        return true
    }

    func suggest() {
        record(nil)
        var failures: [String] = []
        for action in HotKeyAction.allCases where canSuggest(action) {
            if register(action.suggested) { bindings[action] = action.suggested } else { failures.append(action.title) }
        }
        if !failures.isEmpty { message = Self.unavailable(failures.joined(separator: ", ")) }
        save()
    }

    var canSuggest: Bool { HotKeyAction.allCases.contains(where: canSuggest) }

    func canSuggest(_ action: HotKeyAction) -> Bool {
        bindings[action] == nil && !bindings.values.contains(action.suggested)
    }

    /// Why it could not be done, if so.
    func suggest(_ action: HotKeyAction) -> String? {
        record(nil)
        assign(action.suggested, to: action)
        return bindings[action] == nil ? message : error
    }

    private func assign(_ key: KeyCombination?, to action: HotKeyAction) {
        let previous = key.flatMap { key in bindings.first { $0.value == key }?.key }
        if let key, previous == nil || previous.map(refused.contains) == true, !register(key) {
            message = Self.unavailable(key.caps.joined())
            return
        }
        record(nil)
        if let old = bindings[action], old != key, !refused.contains(action) { registry?.remove(old) }
        if let previous, previous != action {
            bindings[previous] = nil
            refused.remove(previous)
            movedTo = action
            message = String(localized: "Shortcut moved from “\(previous.title)”.")
        }
        refused.remove(action)
        bindings[action] = key
        save()
    }

    private static func unavailable(_ name: String) -> String {
        String(localized: "macOS refused this shortcut (\(name)). Try another.")
    }

    private func register(_ key: KeyCombination) -> Bool {
        guard let registry else { return true }
        return registry.register(key) { [weak self] in
            guard let self, let action = bindings.first(where: { $0.value == key })?.key else { return }
            // An existing global key reaches Carbon before the recorder's local key-down event.
            if !receive(code: key.code, flags: key.flags) { perform(action) }
        }
    }

    private func save() {
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let pairs = bindings.map { ($0.key.rawValue, $0.value) }
            let saved = Saved(version: 1, keys: Dictionary(uniqueKeysWithValues: pairs))
            try ToolFile.write(encoder.encode(saved), to: file, replacing: true)
            error = nil
        } catch {
            self.error = String(localized: "Couldn’t save shortcuts. Check the permissions on the Toolsy folder.")
        }
    }
}
