import AppKit
import Testing
import ToolsyShared
@testable import Toolsy

@MainActor
struct ActionsTests {
    private let panel = PanelState(announce: { _ in })
    private let mac = SimulatedActions()

    private func wait(_ condition: () async -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(8)
        while !(await condition()) {
            try #require(ContinuousClock.now < deadline, "Action did not settle")
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    private func perform(_ tool: Tool, with actions: SystemActions) async throws {
        actions.use(tool)
        #expect(actions.states[tool] == .busy)
        try await wait { actions.states[tool] != .busy }
    }

    @Test func shortcutNamesCanContainColonsAndParentheses() throws {
        let uuid = "C424F7C0-8D4A-4B34-93F8-FBD821389C44"
        let name = "Call: Anna (work)"
        let choices = try ToolChoice.shortcuts("\(name) (\(uuid))\n")
        let item = try #require(choices.first)
        #expect(ToolChoice.shortcut(item.id)?.id == uuid)
        #expect(WidgetID.tool(.shortcut, item.id).tool?.title == name)
        #expect(ToolChoice.shortcut("--help:Not a shortcut") == nil)
        #expect(throws: ActionError.self) { try ToolChoice.shortcuts("Invalid (UUID)") }
        #expect(try ToolChoice.shortcuts("").isEmpty)
    }

    @Test func sitesAndFileNamesRoundTripThroughTheDashboard() throws {
        let site = try #require(ToolChoice.website(" example.org:8443/path?time=10:00 "))
        #expect(site.scheme == "https")
        #expect(WidgetID.tool(.launch, site.absoluteString).tool?.title == "example.org")
        let url = URL(filePath: "/My Folder/Текст: 1.pdf", directoryHint: .notDirectory)
        #expect(WidgetID.tool(.launch, url.absoluteString).tool?.title == "Текст: 1.pdf")
        #expect(WidgetID.tool(.launch, "file:///Applications/Maps.app").tool?.title == "Maps")
        for invalid in ["", "file:///tmp/", "javascript:alert(1)", "https://", "https://a b", "ftp://example.org", "user@host"] {
            #expect(ToolChoice.website(invalid) == nil)
        }
        #expect(ToolChoice.target("file://remote/path") == nil)
        #expect(ToolChoice.target("mailto:someone") == nil)
    }

    @Test func clocksAreLocalisedAndUseTheOffsetOnThatDay() async throws {
        let ru = Locale(identifier: "ru_RU")
        let cities = await ToolChoice.cities(locale: ru)
        let tokyo = try #require(cities.first { $0.id == "Asia/Tokyo" })
        #expect(tokyo.matches("токио Япония"))
        #expect(tokyo.matches("Tokyo"))
        #expect(!tokyo.matches("Япония Лондон"))
        #expect(Tool(kind: .clock, argument: "UTC").title == "UTC")
        let when = Date(timeIntervalSince1970: 1_704_067_200)
        let here = try #require(TimeZone(secondsFromGMT: 0))
        let nepal = try #require(TimeZone(identifier: "Asia/Kathmandu"))
        let city = CityTime(zone: nepal, at: when, here: here)
        #expect(city.difference == "+5:45" && city.time == "05:45")
        #expect(!city.isDay)
        let ny = try #require(TimeZone(identifier: "America/New_York"))
        #expect(CityTime(zone: ny, at: when, here: here).difference == "−5:00")
        #expect(CityTime(zone: ny, at: when.addingTimeInterval(180 * 86400), here: here).difference == "−4:00")
    }

    @Test func soundObservesOnlyWhileVisibleAndFollowsExternalChanges() async throws {
        let actions = SystemActions(panel: panel, isSimulated: true)
        let source = try #require(actions.simulation?.sound)
        #expect(await !source.listening)
        panel.setVisible(true)
        try await wait { actions.sound.state.output == 1 }
        #expect(await source.listening)
        try await source.change(.select(3), on: .output)
        try await wait { actions.sound.state.output == 3 }
        let display = try #require(actions.sound.state.selected(.output))
        #expect(display.level == nil && display.muted == nil)
        panel.setOccluded(true)
        try await wait { await !source.listening }
        try await source.change(.select(2), on: .output)
        panel.setOccluded(false)
        try await wait { actions.sound.state.output == 2 }
        for n in 0...100 { actions.sound.change(.level(2, Double(n) / 80), on: .output) }
        try await wait { actions.sound.state.selected(.output)?.level == 1 }
        panel.setVisible(false)
        try await wait { await !source.listening }
    }

    @Test func aMixedGroupIsMutedTogetherEvenWithThePanelClosed() async throws {
        let actions = SystemActions(panel: panel, calls: mac.calls, simulation: mac)
        try await mac.sound.change(.mute(1, true), on: .input)
        let tool = Tool(kind: .microphone)
        try await perform(tool, with: actions)
        #expect(actions.states[tool] == .done)
        #expect(actions.isOn(tool) == false)
        #expect(actions.sound.state.inputs.allSatisfy { $0.muted == true })
        #expect(mac.lastHUD?.1 == "mic.slash.fill")
        try await perform(tool, with: actions)
        #expect(actions.sound.state.inputs.allSatisfy { $0.muted == false })
        var state = actions.sound.state
        state.inputs[0].selectable = false
        #expect(state.devices(.input).count == 1)
        state.inputs[1].muted = true
        #expect(state.microphoneOn == true)
        state.inputs[0].muted = nil
        #expect(state.microphoneOn == nil)
        #expect(SoundState().microphoneOn == nil)
    }

    @Test func hotKeyWaitsForBothMicrophonesWithoutListeners() async throws {
        var calls = mac.calls
        let source = DelayedInputs()
        calls.sound = source
        let actions = SystemActions(panel: panel, calls: calls, simulation: mac)
        let tool = Tool(kind: .microphone)
        for muted in [true, false] {
            actions.use(tool, fromKeys: true)
            try await wait { actions.states[tool] != .busy }
            #expect(actions.states[tool] == .done)
            #expect(actions.sound.state.inputs.allSatisfy { $0.muted == muted })
        }
        #expect(await source.writes == 4)
    }

    @Test func incompleteInputsNeverReportThatAllMicrophonesAreOff() async throws {
        var calls = mac.calls
        let source = DelayedInputs(complete: false)
        calls.sound = source
        let actions = SystemActions(panel: panel, calls: calls, simulation: mac)
        await actions.sound.refresh()
        let tool = Tool(kind: .microphone)
        #expect(!actions.sound.state.inputs.isEmpty)
        #expect(actions.isOn(tool) == nil && actions.disabled(tool))
        try await perform(tool, with: actions)
        #expect(actions.states[tool] == .failed(ActionError.unavailable.message))
        #expect(await source.writes == 0)
    }

    @Test func unconfirmedMicrophoneWritesTimeOutWithoutRetrying() async throws {
        var calls = mac.calls
        let source = DelayedInputs(stalled: true)
        calls.sound = source
        let actions = SystemActions(panel: panel, calls: calls, simulation: mac)
        let tool = Tool(kind: .microphone)
        try await perform(tool, with: actions)
        guard case .failed = actions.states[tool] else { Issue.record("Mute was never confirmed"); return }
        #expect(actions.isOn(tool) == true)
        #expect(await source.writes == 2)
    }

    @Test func missingSwitchIsDisabledAndAKeyReadsTheCurrentSetting() async throws {
        mac.switches[.nightShift] = nil
        let actions = SystemActions(panel: panel, calls: mac.calls, simulation: mac)
        panel.setVisible(true)
        #expect(actions.disabled(Tool(kind: .nightShift)))
        panel.setVisible(false)
        mac.switches[.darkMode] = false
        try await perform(Tool(kind: .darkMode), with: actions)
        #expect(mac.switches[.darkMode] == true)
    }

    @Test func theImageGoesToBothDestinationsAndTextStaysOutOfTheShelf() async throws {
        var capture: (Data, String)?
        var steppedAside = 0
        panel.stepAside = { steppedAside += 1 }
        let actions = SystemActions(panel: panel, calls: mac.calls, simulation: mac) { capture = ($0, $1) }
        try await perform(Tool(kind: .screenshot), with: actions)
        let (data, name) = try #require(capture)
        #expect(data == mac.image && name.hasSuffix(".png") && !data.isEmpty)
        capture = nil
        try await perform(Tool(kind: .screenText), with: actions)
        #expect(mac.clipboard?.contains("14:00") == true && capture == nil)
        try await perform(Tool(kind: .colour), with: actions)
        #expect(mac.clipboard == "#FF7A00" && actions.lastColour == mac.clipboard)
        #expect(steppedAside == 3)
        #expect(ScreenActions.combined(lines: ["Text", "Text", "123"], codes: ["123", "URL", "URL"]) == "Text\nText\n123\nURL")
    }

    @Test func aFailedShelfWriteIsNotReportedAsSuccess() async throws {
        let actions = SystemActions(panel: panel, calls: mac.calls, simulation: mac) { _, _ in
            throw ActionError("No disk space")
        }
        let tool = Tool(kind: .screenshot)
        try await perform(tool, with: actions)
        #expect(mac.image != nil)
        #expect(actions.states[tool] == .failed("No disk space"))
        #expect(mac.lastHUD?.0 == "No disk space")
    }

    @Test func screenshotCopiesItsOwnBytesAndNeverReadsTheClipboard() async throws {
        let picture = Data("capture".utf8)
        var calls = mac.calls
        calls.screenshot = {
            mac.image = Data("another app".utf8)
            return picture
        }
        var stored: Data?
        let actions = SystemActions(panel: panel, calls: calls, simulation: mac) { data, _ in stored = data }
        try await perform(Tool(kind: .screenshot), with: actions)
        #expect(mac.image == picture && stored == picture)
    }

    @Test func screenshotUsesAPrivateFileAndCleansUpOnEveryExit() async throws {
        let screen = ScreenActions()
        let picture = try #require(try await mac.calls.screenshot())
        for code in [0, 1, 2, 3] {
            var folder: URL?
            do {
                let bytes = try await screen.screenshot { request in
                    #expect(!request.arguments.contains("-c"))
                    let file = URL(filePath: try #require(request.arguments.last))
                    folder = file.deletingLastPathComponent()
                    let manager = FileManager.default
                    #expect(try manager.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int == 0o600)
                    #expect(try manager.attributesOfItem(atPath: file.deletingLastPathComponent().path)[.posixPermissions] as? Int == 0o700)
                    if code == 3 { throw CancellationError() }
                    if code == 0 { try picture.write(to: file) }
                    return CommandResult(exitCode: Int32(code))
                }
                #expect(code == 0 ? bytes == picture : code == 1 && bytes == nil)
            } catch is CancellationError {
                #expect(code == 3)
            } catch is ActionError {
                #expect(code == 2)
            }
            let directory = try #require(folder)
            #expect(!FileManager.default.fileExists(atPath: directory.path))
        }
        let item = try ScreenActions.imageItem(picture)
        #expect(item.data(forType: .png) == picture)
        #expect(item.string(forType: .init("org.nspasteboard.source")) == ToolsyPaths.bundleIdentifier)
        #expect(ClipSource.allows(item.types.map(\.rawValue)))
    }

    @Test func escapeDoesNotReplaceAnEarlierPictureOrPutItOnTheShelf() async throws {
        var calls = mac.calls
        let existing = Data("earlier copy".utf8)
        mac.image = existing
        calls.screenshot = { nil }
        let actions = SystemActions(panel: panel, calls: calls, simulation: mac) { _, _ in Issue.record("Unexpected shelf write") }
        let tool = Tool(kind: .screenshot)
        try await perform(tool, with: actions)
        #expect(actions.states[tool] == nil && mac.image == existing && mac.lastHUD == nil)
    }

    @Test func refusalExplainsAccessBeforeOfferingSettings() async throws {
        mac.screenAccess = false
        let actions = SystemActions(panel: panel, calls: mac.calls, simulation: mac)
        actions.presentPanel = { panel.isPresented = true }
        let tool = Tool(kind: .screenText)
        actions.use(tool)
        try await wait { panel.dialog != nil }
        #expect(!mac.settingsOpened)
        panel.dismissDialog(confirmed: true)
        try await wait { panel.dialog != nil }
        #expect(!mac.settingsOpened)
        panel.dismissDialog(confirmed: true)
        try await wait { actions.states[tool] == nil }
        #expect(mac.settingsOpened && mac.clipboard == nil)
    }

    @Test func cancellationLeavesTheClipboardAloneAndFailureHasAReason() async throws {
        var calls = mac.calls
        calls.sample = { nil }
        calls.readScreen = { "" }
        let actions = SystemActions(panel: panel, calls: calls, simulation: mac)
        let colour = Tool(kind: .colour)
        try await perform(colour, with: actions)
        #expect(actions.states[colour] == nil && actions.lastColour == nil && mac.lastHUD == nil)
        let text = Tool(kind: .screenText)
        try await perform(text, with: actions)
        guard case .failed(let reason) = actions.states[text] else { Issue.record("Expected an error"); return }
        #expect(!reason.isEmpty && mac.clipboard == nil)
    }

    @Test func duplicateKeyPressesRunAShortcutOnlyOnceAndReportItsFailure() async throws {
        var calls = mac.calls
        var runs: [String] = []
        calls.run = { id in runs.append(id); throw ActionError("Missing input") }
        let actions = SystemActions(panel: panel, calls: calls, simulation: mac)
        let first = try #require(try await calls.shortcuts().first)
        let tool = Tool(kind: .shortcut, argument: first.id)
        actions.use(tool)
        actions.use(tool)
        try await wait { actions.states[tool] != .busy }
        #expect(runs == [String(first.id.prefix(36))])
        #expect(actions.states[tool] == .failed("Missing input"))
        #expect(mac.lastHUD?.0 == "Missing input")
    }

    @Test func aBusyDiskIsNamedAndDoesNotStopEjectingTheOthers() async throws {
        let actions = SystemActions(panel: panel, calls: mac.calls, simulation: mac)
        let busy = try #require(mac.disks.first)
        mac.busyDisk = busy
        let tool = Tool(kind: .eject)
        try await perform(tool, with: actions)
        guard case .failed(let reason) = actions.states[tool] else { Issue.record("Expected a busy disk"); return }
        #expect(reason.contains(busy.lastPathComponent))
        #expect(mac.disks == [busy])
    }

    @Test func stoppingCancelsCommandsAndDropsALateRecognitionResult() async throws {
        var calls = mac.calls
        var started = 0, cancelled = 0, dismissals = 0
        calls.run = { _ in
            started += 1
            do { try await Task.sleep(for: .seconds(30)) }
            catch is CancellationError { cancelled += 1; throw CancellationError() }
        }
        calls.readScreen = {
            started += 1
            do { try await Task.sleep(for: .seconds(30)) }
            catch is CancellationError { cancelled += 1 }
            return "Late result"
        }
        calls.stop = { dismissals += 1 }
        let actions = SystemActions(panel: panel, calls: calls, simulation: mac)
        let command = try #require(try await calls.shortcuts().first)
        actions.use(Tool(kind: .shortcut, argument: command.id))
        actions.use(Tool(kind: .screenText))
        try await wait { started == 2 }
        actions.stop()
        actions.stop()
        try await wait { cancelled == 2 }
        actions.use(Tool(kind: .microphone))
        #expect(actions.states.isEmpty && dismissals == 1)
        #expect(mac.clipboard == nil && mac.lastHUD == nil && panel.dialog == nil)
    }

    @Test func closingTheChooserOrQuittingCancelsTheShortcutList() async throws {
        var calls = mac.calls
        var started = 0, cancelled = 0
        calls.shortcuts = {
            started += 1
            do { try await Task.sleep(for: .seconds(30)) }
            catch is CancellationError { cancelled += 1; throw CancellationError() }
            return []
        }
        let actions = SystemActions(panel: panel, calls: calls, simulation: mac)
        let first = Task { try await actions.listShortcuts() }
        try await wait { started == 1 }
        first.cancel()
        await #expect(throws: CancellationError.self) { try await first.value }
        let second = Task { try await actions.listShortcuts() }
        try await wait { started == 2 }
        actions.stop()
        await #expect(throws: CancellationError.self) { try await second.value }
        #expect(cancelled == 2)
    }

    @Test func stopDropsQueuedSoundChanges() async throws {
        let actions = SystemActions(panel: panel, calls: mac.calls, simulation: mac)
        let before = await mac.sound.read()
        actions.sound.change(.select(3), on: .output)
        actions.sound.change(.level(1, 0), on: .output)
        actions.stop()
        actions.sound.change(.mute(1, true), on: .input)
        await Task.yield()
        #expect(await mac.sound.read() == before)
    }

    @Test func aTemporaryFailureToReadNightShiftIsRecheckedBeforeReportingAnError() async throws {
        var calls = mac.calls
        var reads = 0
        calls.switches = {
            reads += 1
            return reads == 2 ? [:] : mac.switches
        }
        let actions = SystemActions(panel: panel, calls: calls, simulation: mac)
        let tool = Tool(kind: .nightShift)
        try await perform(tool, with: actions)
        #expect(actions.states[tool] == .done && actions.isOn(tool) == true)
        #expect(reads == 3)
    }

    @Test func stoppingWhileSelectingAScreenshotDiscardsThePrivateFileImmediately() async throws {
        let screen = ScreenActions()
        var calls = mac.calls
        var folder: URL?
        var cancelled = false
        calls.screenshot = {
            try await screen.screenshot { request in
                folder = URL(filePath: try #require(request.arguments.last)).deletingLastPathComponent()
                do { try await Task.sleep(for: .seconds(30)) }
                catch is CancellationError { cancelled = true; throw CancellationError() }
                return CommandResult(exitCode: 0)
            }
        }
        calls.stop = screen.stop
        let actions = SystemActions(panel: panel, calls: calls, simulation: mac) { _, _ in Issue.record("Unexpected shelf write") }
        actions.use(Tool(kind: .screenshot))
        try await wait { folder != nil }
        let directory = try #require(folder)
        actions.stop()
        #expect(!FileManager.default.fileExists(atPath: directory.path))
        try await wait { cancelled }
        #expect(actions.states.isEmpty && mac.image == nil && mac.lastHUD == nil)
    }

    @Test func stoppingDismissesOnlyOurPermissionDialogAndDetachesListeners() async throws {
        mac.screenAccess = false
        let actions = SystemActions(panel: panel, calls: mac.calls, simulation: mac)
        panel.isPresented = true
        panel.setVisible(true)
        actions.use(Tool(kind: .screenText))
        try await wait { panel.dialog != nil }
        try await wait { await mac.sound.listening }
        actions.stop()
        #expect(panel.dialog == nil && !mac.settingsOpened)
        panel.setVisible(false)
        panel.setVisible(true)
        try await wait { await !mac.sound.listening }
        #expect(actions.states.isEmpty && mac.lastHUD == nil)
    }

    @Test func stoppingAfterAPermissionDialogWasReplacedPreservesItsReplacement() async throws {
        mac.screenAccess = false
        let actions = SystemActions(panel: panel, calls: mac.calls, simulation: mac)
        panel.isPresented = true
        actions.use(Tool(kind: .screenshot))
        try await wait { panel.dialog != nil }
        let other = ConfirmationRequest(title: "Another question", confirmTitle: "OK")
        panel.confirm(other)
        actions.stop()
        #expect(panel.dialog?.id == other.id)
    }
}

private actor DelayedInputs: SoundSource {
    private var state = SoundState(inputs: [
        SoundDevice(id: 1, name: "Built-in", symbol: "mic", muted: false),
        SoundDevice(id: 2, name: "USB", symbol: "mic", muted: false)
    ])
    private var pending: Bool?
    private(set) var writes = 0
    private let stalled: Bool

    init(complete: Bool = true, stalled: Bool = false) {
        self.stalled = stalled
        state.inputsComplete = complete
        if !complete {
            for index in state.inputs.indices { state.inputs[index].muted = true }
        }
    }

    func observe(_ changed: (@Sendable () -> Void)?) {}

    func change(_ change: SoundChange, on direction: SoundDirection) throws {
        guard case .mute(_, let muted) = change else { throw ActionError.unavailable }
        writes += 1
        pending = muted
    }

    func read() -> SoundState {
        let snapshot = state
        if !stalled, let pending, let index = state.inputs.firstIndex(where: { $0.muted != pending }) {
            state.inputs[index].muted = pending
        }
        return snapshot
    }
}
