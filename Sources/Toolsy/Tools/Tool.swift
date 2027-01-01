import Foundation

/// A tile that is there to be used rather than read: a tool with a page of its own, a switch, or a button that does one
/// thing. It stands among the widgets of a page of the dashboard as `tool:<kind>`, followed by `:<argument>` for a kind that
/// can be there more than once, such as the clock of a city.
struct Tool: Hashable, Sendable {
    let kind: ToolKind
    /// What tells it from others of its kind: a time zone, what is opened, a shortcut. Nil for a kind that has none.
    var argument: String?
}

enum ToolKind: String, CaseIterable, Sendable {
    case clipboard, shelf, notes, sound, speed, ports, devices, clock
    case darkMode = "dark-mode", nightShift = "night-shift", microphone
    case screenshot, screenText = "screen-text", colour = "color", lock, screenSaver = "screen-saver", eject
    /// Opens an app, a file, a folder or a website.
    case launch
    /// Runs one of the user's shortcuts.
    case shortcut
}

/// What a click on the tile of a tool does.
enum ToolBehaviour: Equatable, Sendable {
    /// Opens the page of the tool.
    case opens(PanelPage)
    /// Unfolds its details under the row, as those of a reading do.
    case unfolds
    /// Switches something on or off; the tile is ink while it is on.
    case switches
    /// Does one thing.
    case acts
    /// Nothing: it is only looked at.
    case shows
}

/// The parts of the list tiles are chosen from.
enum TileCategory: String, CaseIterable, Sendable {
    case all, mac, tools, switches, actions, mods
}

extension ToolKind {
    var category: TileCategory {
        switch self {
        case .clipboard, .shelf, .notes, .sound, .speed, .ports, .devices, .clock: .tools
        case .darkMode, .nightShift, .microphone: .switches
        case .screenshot, .screenText, .colour, .lock, .screenSaver, .eject, .launch, .shortcut: .actions
        }
    }

    var behaviour: ToolBehaviour {
        switch self {
        case .clipboard: .opens(.clipboard)
        case .shelf: .opens(.shelf)
        case .notes: .opens(.notes)
        case .speed, .ports, .devices: .opens(.network)
        case .sound: .unfolds
        case .clock: .shows
        case .darkMode, .nightShift, .microphone: .switches
        case .screenshot, .screenText, .colour, .lock, .screenSaver, .eject, .launch, .shortcut: .acts
        }
    }

    /// Whether it says nothing until something was chosen for it, which is then its argument.
    var needsArgument: Bool {
        switch self {
        case .clock, .launch, .shortcut: true
        default: false
        }
    }

    var name: String {
        switch self {
        case .clipboard: String(localized: "Clipboard")
        case .shelf: String(localized: "Shelf")
        case .notes: String(localized: "Notes")
        case .sound: String(localized: "Sound")
        case .speed: String(localized: "Speed Test")
        case .ports: String(localized: "Ports")
        case .devices: String(localized: "Devices")
        case .clock: String(localized: "Clock")
        case .darkMode: String(localized: "Dark Mode")
        case .nightShift: String(localized: "Night Shift")
        case .microphone: String(localized: "Microphone")
        case .screenshot: String(localized: "Screenshot")
        case .screenText: String(localized: "Text from Screen")
        case .colour: String(localized: "Colour Picker")
        case .lock: String(localized: "Lock Screen")
        case .screenSaver: String(localized: "Screen Saver")
        case .eject: String(localized: "Eject Disks")
        case .launch: String(localized: "Open")
        case .shortcut: String(localized: "Shortcut")
        }
    }

    var symbol: String {
        switch self {
        case .clipboard: "doc.on.clipboard"
        case .shelf: "tray"
        case .notes: "note.text"
        case .sound: "speaker.wave.2.fill"
        case .speed: "speedometer"
        case .ports: "point.3.connected.trianglepath.dotted"
        case .devices: "headphones"
        case .clock: "clock"
        case .darkMode: "moon.fill"
        case .nightShift: "sun.horizon.fill"
        case .microphone: "mic.fill"
        case .screenshot: "rectangle.dashed"
        case .screenText: "text.viewfinder"
        case .colour: "eyedropper"
        case .lock: "lock.fill"
        case .screenSaver: "sparkles.tv"
        case .eject: "eject.fill"
        case .launch: "arrow.up.forward.app"
        case .shortcut: "square.stack.3d.up"
        }
    }

    var defaultSize: WidgetSize {
        switch self {
        case .clipboard: .large
        case .sound: .tall
        case .shelf, .notes: .medium
        default: .small
        }
    }
}

extension WidgetID {
    static func tool(_ kind: ToolKind, _ argument: String? = nil) -> WidgetID {
        WidgetID(rawValue: ["tool", kind.rawValue, argument].compactMap(\.self).joined(separator: ":"))
    }

    /// The tool whose tile it is. One that lacks what it needs is not one that can be shown.
    var tool: Tool? {
        let parts = rawValue.split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false)
        guard parts.count > 1, parts[0] == "tool", let kind = ToolKind(rawValue: String(parts[1])) else { return nil }
        let argument = parts.count > 2 && !parts[2].isEmpty ? String(parts[2]) : nil
        return kind.needsArgument == (argument != nil) ? Tool(kind: kind, argument: argument) : nil
    }
}
