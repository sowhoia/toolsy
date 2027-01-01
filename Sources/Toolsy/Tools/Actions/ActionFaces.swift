import SwiftUI

struct SwitchFace: View {
    let tool: Tool
    let span: TileSpan
    @Environment(SystemActions.self) private var actions

    var body: some View {
        let on = actions.isOn(tool)
        let symbol = tool.kind == .microphone && on == false ? "mic.slash.fill" : tool.kind.symbol
        let state = on.map { $0 ? String(localized: "On") : String(localized: "Off") } ?? String(localized: "Unavailable")
        let detail = switch tool.kind {
        case .microphone: String(localized: "All inputs")
        case .darkMode: String(localized: "Mac appearance")
        default: String(localized: "Warmer display colours")
        }
        let small = span.columns == 1 && span.rows == 1
        let note = if on == nil || small { state } else { state + (span.rows > 1 ? "\n" : "  ") + detail }
        ToolPlate(title: tool.title, symbol: symbol, note: note, span: span)
            .overlay(alignment: .topTrailing) { ActionIndicator(tool: tool) }
            .allowsHitTesting(false)
            .help(on == nil ? ActionError.unavailable.message : detail)
    }
}

struct ActionFace: View {
    let tool: Tool
    let span: TileSpan
    @Environment(SystemActions.self) private var actions
    @Environment(PanelState.self) private var panel
    @State private var image: NSImage?
    @State private var missing = false

    private var target: URL? {
        tool.kind == .launch ? tool.argument.flatMap(ToolChoice.target) : nil
    }

    private var detail: String? {
        switch tool.kind {
        case .screenshot: String(localized: "Copy and put on the shelf")
        case .screenText: String(localized: "Copy text, QR codes or barcodes")
        case .colour: String(localized: "Copy a hex colour")
        case .lock: String(localized: "Lock this Mac immediately")
        case .screenSaver: String(localized: "Start the screen saver")
        case .eject: actions.disks?.map(\.lastPathComponent).joined(separator: ", ")
        case .launch: target?.isFileURL == true ? target?.deletingLastPathComponent().lastPathComponent : target?.absoluteString
        case .shortcut: String(localized: "Run shortcut")
        default: nil
        }
    }

    private var note: String? {
        switch actions.states[tool] {
        case .busy: return String(localized: "In progress")
        case .done: return String(localized: "Done")
        case .failed: return String(localized: "Failed")
        case nil: break
        }
        if missing { return String(localized: "Not found") }
        if tool.kind == .colour, let colour = actions.lastColour { return colour }
        if tool.kind == .eject {
            if actions.diskError != nil { return String(localized: "Unavailable") }
            if let disks = actions.disks { return String(localized: "Disks: \(disks.count)") }
        }
        return span.rows > 1 || span.columns > 1 ? detail : nil
    }

    private var help: String {
        if case .failed(let message) = actions.states[tool] { return message }
        if missing { return String(localized: "File not found. Choose it again in Customise.") }
        if tool.kind == .eject, let error = actions.diskError { return error }
        if let target, target.isFileURL { return target.path(percentEncoded: false) }
        return detail ?? tool.title
    }

    var body: some View {
        let symbol = target?.isFileURL == false ? "globe" : tool.kind.symbol
        ToolPlate(title: tool.title, symbol: symbol, note: note, image: image, span: span)
            .overlay(alignment: .topTrailing) {
                if tool.kind == .colour, let colour = Tint.resolve(actions.lastColour), actions.states[tool] == nil {
                    Circle().fill(colour).frame(width: 20, height: 20)
                        .overlay { Circle().strokeBorder(Color.primary.opacity(0.3)) }
                        .padding(Metrics.gridTilePadding)
                } else {
                    ActionIndicator(tool: tool)
                }
            }
            .allowsHitTesting(false)
            .help(help)
            .task(id: panel.isVisible ? target : nil) {
                guard panel.isVisible, let target, target.isFileURL else {
                    image = nil
                    missing = tool.kind == .launch && tool.argument != nil && target == nil
                    return
                }
                let icon = await actions.calls.icon(target)
                guard !Task.isCancelled else { return }
                image = icon
                missing = icon == nil
            }
    }
}

private struct ActionIndicator: View {
    let tool: Tool
    @Environment(SystemActions.self) private var actions

    var body: some View {
        let state = actions.states[tool]
        Group {
            switch state {
            case .busy: ProgressView().controlSize(.small).accessibilityLabel(String(localized: "In progress"))
            case .done: Image(systemName: "checkmark").accessibilityLabel(String(localized: "Done"))
            case .failed(let reason): Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).accessibilityLabel(reason)
            case nil: EmptyView()
            }
        }
        .font(.system(size: 14, weight: .bold))
        .padding(Metrics.gridTilePadding)
        .animation(Motion.fade, value: state)
    }
}
