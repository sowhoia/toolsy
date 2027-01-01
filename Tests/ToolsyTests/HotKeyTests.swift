import AppKit
import Testing
@testable import Toolsy

@MainActor
private final class TestShortcuts: ShortcutRegistry {
    var reserved: KeyCombination?
    var callbacks: [KeyCombination: () -> Void] = [:]

    func register(_ key: KeyCombination, pressed: @escaping () -> Void) -> Bool {
        guard key != reserved, callbacks[key] == nil else { return false }
        callbacks[key] = pressed
        return true
    }
    func remove(_ key: KeyCombination) { callbacks[key] = nil }
    func stop() { callbacks.removeAll() }
}

@MainActor
struct HotKeyTests {
    private let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    private var file: URL { folder.appending(path: "Shortcuts.json") }

    @Test func ordinaryKeysNeedAModifierAndFunctionKeysDoNot() {
        #expect(!KeyCombination(code: 9, flags: [.shift, .capsLock]).isValid)
        #expect(!KeyCombination(code: 53, flags: .command).isValid)
        #expect(!KeyCombination(code: 54, flags: .control).isValid)
        #expect(!KeyCombination(code: 500, flags: .command).isValid)
        #expect(KeyCombination(code: 122, flags: .function).isValid)
        #expect(KeyCombination(code: 90, flags: []).caps == ["F20"])
        #expect(KeyCombination(code: 123, flags: [.command, .numericPad, .shift]).caps == ["⇧", "⌘", "←"])
        #expect(KeyCombination(code: 49, flags: .option).equivalent == " ")
        #expect(Set(HotKeyAction.allCases.map(\.suggested)).count == HotKeyAction.allCases.count)
        #expect(HotKeyAction.allCases.allSatisfy { $0.suggested.isValid })
        #expect(HotKeyAction.allCases.prefix(2) == [.openPanel, .clipboard])
        #expect(HotKeyAction.clipboard.suggested == KeyCombination(code: 9, flags: [.control, .option]))
        #expect(WorkspaceMatch.pages(canAdd: true).first { $0.id == .page(.clipboard) }?.hotKey == nil)
    }

    @Test func nothingByDefaultAndRecordingCanBeCancelledOrCleared() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let registry = TestShortcuts()
        let keys = HotKeys(file: file, isSimulated: true, registry: registry)
        keys.start()
        #expect(registry.callbacks.isEmpty && !FileManager.default.fileExists(atPath: file.path))
        keys.record(.note)
        keys.receive(code: 45, flags: .shift)
        #expect(keys.recording == .note && keys.message != nil && keys.bindings.isEmpty)
        keys.receive(code: 53, flags: [])
        #expect(keys.recording == nil && registry.callbacks.isEmpty)
        keys.record(.note)
        keys.receive(code: 122, flags: [])
        #expect(keys.recording == nil && keys.bindings[.note]?.caps == ["F1"])
        let permissions = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
        #expect(permissions == 0o600)
        keys.record(.note)
        keys.receive(code: 51, flags: [])
        #expect(keys.bindings.isEmpty && registry.callbacks.isEmpty)
        let restored = HotKeys(file: file, isSimulated: true)
        restored.start()
        #expect(restored.bindings.isEmpty && restored.error == nil)
    }

    @Test func movingARegisteredKeyDuringRecordingDoesNotTriggerItsAction() {
        defer { try? FileManager.default.removeItem(at: folder) }
        let registry = TestShortcuts()
        let keys = HotKeys(file: file, isSimulated: true, registry: registry)
        var fired: [HotKeyAction] = []
        keys.perform = { fired.append($0) }
        keys.suggest()
        keys.record(.shelf)
        registry.callbacks[HotKeyAction.search.suggested]?()
        #expect(keys.bindings[.search] == nil && keys.bindings[.shelf] == HotKeyAction.search.suggested)
        #expect(keys.message != nil && fired.isEmpty && registry.callbacks[HotKeyAction.shelf.suggested] == nil)
        #expect(keys.movedTo == .shelf)
        registry.callbacks[HotKeyAction.search.suggested]?()
        #expect(fired == [.shelf])
        keys.suggest()
        #expect(keys.bindings[.shelf] == HotKeyAction.search.suggested && keys.bindings[.search] == nil)
        keys.stop()
        #expect(registry.callbacks.isEmpty)
    }

    @Test func refusalPreservesTheOldKeyAndIsReportedAfterRelaunch() {
        defer { try? FileManager.default.removeItem(at: folder) }
        let registry = TestShortcuts()
        let keys = HotKeys(file: file, isSimulated: true, registry: registry)
        keys.suggest()
        registry.reserved = KeyCombination(code: 2, flags: .option)
        keys.record(.search)
        keys.receive(code: 2, flags: .option)
        #expect(keys.bindings[.search] == HotKeyAction.search.suggested && keys.message != nil)
        keys.stop()
        registry.reserved = HotKeyAction.search.suggested
        let restored = HotKeys(file: file, isSimulated: true, registry: registry)
        restored.start()
        #expect(restored.bindings == keys.bindings && restored.refused == [.search])
        #expect(registry.callbacks.count == HotKeyAction.allCases.count - 1)
    }

    /// The clipboard offers its own key where it is used, one at a time.
    @Test func oneSuggestionTakesOneKeyOrSaysWhyNot() {
        defer { try? FileManager.default.removeItem(at: folder) }
        let registry = TestShortcuts()
        let keys = HotKeys(file: file, isSimulated: true, registry: registry)
        registry.reserved = HotKeyAction.clipboard.suggested
        #expect(keys.canSuggest(.clipboard) && keys.suggest(.clipboard) != nil && keys.bindings.isEmpty)
        registry.reserved = nil
        #expect(keys.suggest(.clipboard) == nil && keys.bindings == [.clipboard: HotKeyAction.clipboard.suggested])
        #expect(!keys.canSuggest(.clipboard) && keys.canSuggest(.note) && registry.callbacks.count == 1)
    }

    @Test func pasteNextIsOptInAndDoesNotTakeAnOccupiedShortcut() {
        defer { try? FileManager.default.removeItem(at: folder) }
        let registry = TestShortcuts()
        let keys = HotKeys(file: file, isSimulated: true, registry: registry)
        let shortcut = KeyCombination(code: 11, flags: [.control, .option])
        #expect(HotKeyAction(rawValue: "paste-next") == .pasteNext && HotKeyAction.pasteNext.suggested == shortcut)
        #expect(keys.canSuggest(.pasteNext) && registry.callbacks.isEmpty)
        keys.record(.note)
        keys.receive(code: 11, flags: [.control, .option])
        #expect(!keys.canSuggest(.pasteNext) && keys.bindings[.note] == shortcut)
        keys.record(.note)
        keys.receive(code: 51, flags: [])
        var fired: [HotKeyAction] = []
        keys.perform = { fired.append($0) }
        #expect(keys.suggest(.pasteNext) == nil)
        registry.callbacks[shortcut]?()
        #expect(keys.bindings == [.pasteNext: shortcut] && fired == [.pasteNext])
    }

    @Test func badOrNewerFilesAreLeftAlone() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for text in ["?", #"{"version":2,"keys":{}}"#] {
            try Data(text.utf8).write(to: file)
            let keys = HotKeys(file: file, isSimulated: true)
            keys.start()
            #expect(keys.error != nil && keys.bindings.isEmpty)
            keys.stop()
            #expect(try String(contentsOf: file, encoding: .utf8) == text)
        }
    }
}
