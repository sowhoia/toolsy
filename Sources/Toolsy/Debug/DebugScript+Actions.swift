#if DEBUG
import SwiftUI

extension DebugScript.Runner {
    /// Only on scratch data:
    /// tool demo small|tall|medium|wide|large    Put actions at the front of the tools page in that size.
    /// tool choose clock|launch|shortcut        Open the real catalogue chooser.
    /// tool use <kind>[:<argument>]             Press the corresponding global key.
    /// tool access on|off                       Simulate permission for reading the screen.
    /// tool busy-disk on|off                    Make the first disk refuse ejection.
    /// tool sound                               Print both readings and the global microphone switch.
    /// tool hud <name>                          Render the last word offscreen into the capture folder.
    /// tool snapshot <name>                     Capture only this process's window, even in compact mode.
    func tool(_ rest: String) async throws {
        let actions = app.toolbox.actions
        guard let simulation = actions.simulation else { throw ScriptError("tool needs a simulated run") }
        let parts = rest.split(separator: " ", maxSplits: 1).map(String.init)
        let value = parts.count > 1 ? parts[1] : ""
        let store = app.dashboard
        switch parts.first {
        case "demo":
            guard let size = WidgetSize(rawValue: value) else { throw ScriptError("tool demo <size>") }
            store.isEditing = false
            store.show(page: DashboardPage.tools)
            store.expanded = nil
            let shortcut = try await actions.calls.shortcuts().first?.id
            let tiles: [WidgetID] = [.tool(.sound), .tool(.clock, "Asia/Tokyo"), .tool(.clock, "America/New_York"),
                                     .tool(.darkMode), .tool(.nightShift), .tool(.microphone),
                                     .tool(.screenshot), .tool(.screenText), .tool(.colour), .tool(.lock), .tool(.screenSaver),
                                     .tool(.eject), .tool(.launch, "https://apple.com"), .tool(.launch, "file:///Applications/Safari.app"),
                                     .tool(.shortcut, shortcut)]
            var ordered = tiles
            if size == .medium || size == .large { ordered.swapAt(1, 2) }
            for (index, tile) in ordered.enumerated() {
                if !store.contains(tile) { store.add(tile) }
                store.move(tile, to: index)
                store.setSize(tiles.prefix(2).contains(tile) ? size : .small, of: tile)
            }
        case "choose":
            guard let kind = ToolKind(rawValue: value), kind.needsArgument else { throw ScriptError("tool choose clock|launch|shortcut") }
            if !store.isArranging {
                store.editedPart = .arrangement
                store.isEditing = true
                // Entering Customise clears the previous chooser in RootPage.onChange.
                try await Task.sleep(for: .milliseconds(300))
            }
            store.selection = nil
            store.choosingTool = kind
        case "use":
            guard let tool = WidgetID(rawValue: "tool:" + value).tool else { throw ScriptError("tool use <kind>[:<argument>]") }
            actions.use(tool, fromKeys: true)
            try await waitFor("action") { actions.states[tool] != .busy }
            say("ACTION \(value) \(String(describing: actions.states[tool]))")
        case "access": simulation.screenAccess = value == "on"
        case "busy-disk": simulation.busyDisk = value == "on" ? simulation.disks.first : nil
        case "sound":
            let state = actions.sound.state
            for side in [SoundDirection.output, .input] {
                if let device = state.selected(side) {
                    say("SOUND \(side) id=\(device.id) level=\(device.percent ?? "fixed") muted=\(String(describing: device.muted))")
                }
            }
            say("SOUND microphone=\(String(describing: state.microphoneOn))")
        case "snapshot":
            guard let window, window.windowNumber > 0, !value.isEmpty, !value.contains("/") else {
                throw ScriptError("tool snapshot <name> needs an open panel")
            }
            try await capture(value, windowOnly: true)
        case "hud":
            guard let (word, symbol) = simulation.lastHUD, !value.isEmpty, !value.contains("/") else {
                throw ScriptError("tool hud <name> needs a completed action")
            }
            let dark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let renderer = ImageRenderer(content: ToolHUD.Word(text: word, symbol: symbol)
                .environment(\.colorScheme, dark ? .dark : .light))
            renderer.scale = 2
            guard let image = renderer.cgImage, let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
            else { throw ScriptError("could not render HUD") }
            try data.write(to: captureFolder.appending(path: value + ".png"), options: .atomic)
        default: throw ScriptError("tool demo|choose|use|access|busy-disk|sound|hud|snapshot")
        }
        try await Task.sleep(for: .milliseconds(350))
    }
}
#endif
