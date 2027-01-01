import SwiftUI

/// Scratch runs have their own devices and their own clipboard. No system object is needed to construct them.
final class SimulatedActions {
    let sound = SimulatedSound()
    var switches: [ToolKind: Bool] = [.darkMode: true, .nightShift: false]
    var screenAccess = true
    var settingsOpened = false
    var clipboard: String?
    var image: Data?
    var disks = [URL(filePath: "/Volumes/Studio", directoryHint: .isDirectory),
                 URL(filePath: "/Volumes/Travel", directoryHint: .isDirectory)]
    var busyDisk: URL?
    var lastOpened: URL?
    var shortcut: String?
    var lastHUD: (String, String)?

    var calls: ActionCalls {
        ActionCalls(sound: sound, switches: { self.switches }, change: { self.switches[$0] = $1 }, observe: { _ in },
                    disks: { self.disks }, eject: { disk in
            if self.busyDisk == disk { throw ActionError(String(localized: "Disk in use")) }
            self.disks.removeAll { $0 == disk }
        }, screenAccess: { _ in self.screenAccess }, settings: { self.settingsOpened = true }, screenshot: {
            let preview = VStack(alignment: .leading, spacing: 18) {
                Image(systemName: "calendar").font(.system(size: 42))
                Text("Studio meeting").font(.system(size: 32, weight: .bold))
                Text(verbatim: "14:00").font(.system(size: 48, weight: .medium))
            }
            .padding(40).frame(width: 480, height: 300, alignment: .leading)
            .foregroundStyle(.white).background(.indigo)
            guard let image = ImageRenderer(content: preview).cgImage,
                  let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
                throw ActionError.unavailable
            }
            return png
        }, copyImage: { self.image = $0 }, readScreen: { String(localized: "Studio meeting") + "\n14:00" },
        sample: { "#FF7A00" }, copy: { self.clipboard = $0 }, lock: {}, saver: {}, open: { self.lastOpened = $0 },
        choose: { _ in URL(filePath: "/Documents/Studio.pdf", directoryHint: .notDirectory) }, applications: {
            ["Safari", "Music", "Calendar", "Mail", "Maps", "Numbers", "Pages", "Preview", "Terminal"].map {
                ToolChoice(id: "file:///Applications/\($0).app", name: $0, running: $0 == "Safari" || $0 == "Music")
            }.sorted(by: ToolChoice.precedes)
        }, icon: { url in
            guard url.lastPathComponent != "Missing" else { return nil }
            let symbol = switch url.deletingPathExtension().lastPathComponent {
            case "Safari": "safari.fill"
            case "Music": "music.note"
            case "Mail": "envelope.fill"
            case "Calendar": "calendar"
            case "Maps": "map.fill"
            case "Terminal": "terminal.fill"
            default: url.pathExtension == "app" ? "app.fill" : "doc.fill"
            }
            return NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        }, shortcuts: {
            let names = [String(localized: "Start focus time"), String(localized: "Join next meeting"), String(localized: "Resize photos")]
            return names.enumerated().map { ToolChoice(id: "306BED96-8E6B-4322-8CD7-B9C293E7635\($0.offset):\($0.element)", name: $0.element) }
        }, run: { id in
            self.shortcut = id
            try await Task.sleep(for: .milliseconds(450))
        }, hud: { self.lastHUD = ($0, $1) }, announce: { _ in }, stop: { self.lastHUD = nil })
    }
}

actor SimulatedSound: SoundSource {
    private var state = SoundState(outputs: [
        SoundDevice(id: 1, name: String(localized: "MacBook Air Speakers"), symbol: "speaker.wave.2.fill", level: 0.64, muted: false),
        SoundDevice(id: 2, name: "AirPods Pro", symbol: "airpodspro", level: 0.46, muted: false),
        SoundDevice(id: 3, name: "LG UltraFine HDMI", symbol: "display")
    ], inputs: [
        SoundDevice(id: 1, name: String(localized: "MacBook Air Microphone"), symbol: "mic.fill", level: 0.78, muted: false),
        SoundDevice(id: 2, name: "AirPods Pro", symbol: "airpodspro", level: 0.56, muted: false)
    ], output: 1, input: 1)
    private var listener: (@Sendable () -> Void)?
    var listening: Bool { listener != nil }

    func read() -> SoundState { state }
    func observe(_ changed: (@Sendable () -> Void)?) { listener = changed }

    func change(_ change: SoundChange, on direction: SoundDirection) throws {
        var devices = state.devices(direction)
        switch change {
        case .select(let id):
            guard devices.contains(where: { $0.id == id }) else { throw ActionError.unavailable }
            if direction == .output { state.output = id } else { state.input = id }
        case .level(let id, let value):
            guard let index = devices.firstIndex(where: { $0.id == id }), devices[index].level != nil else {
                throw ActionError.unavailable
            }
            devices[index].level = value
        case .mute(let id, let muted):
            guard let index = devices.firstIndex(where: { $0.id == id }), devices[index].muted != nil else {
                throw ActionError.unavailable
            }
            devices[index].muted = muted
        }
        if direction == .output { state.outputs = devices } else { state.inputs = devices }
        listener?()
    }
}
