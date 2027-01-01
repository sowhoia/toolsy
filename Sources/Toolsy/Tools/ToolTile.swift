import SwiftUI

/// What the tile of a tool shows. With `isLive` the controls on it work; in Customise, in the list of tiles and under the
/// pointer they are only drawn.
struct ToolFace: View {
    let tool: Tool
    let span: TileSpan
    var isLive = false

    var body: some View {
        switch tool.kind {
        case .clipboard: ClipboardFace(span: span, isLive: isLive)
        case .shelf: ShelfFace(span: span, isLive: isLive)
        case .notes: NotesFace(span: span, isLive: isLive)
        case .sound: SoundFace(span: span, isLive: isLive)
        case .speed: SpeedFace(span: span, isLive: isLive)
        case .ports: PortsFace(span: span, isLive: isLive)
        case .devices: DevicesFace(span: span, isLive: isLive)
        case .clock: ClockFace(zone: tool.argument ?? "", span: span)
        case .darkMode, .nightShift, .microphone: SwitchFace(tool: tool, span: span)
        case .screenshot, .screenText, .colour, .lock, .screenSaver, .eject, .launch, .shortcut: ActionFace(tool: tool, span: span)
        }
    }
}

/// The details of a tool that unfolds, under the row of its tile.
struct ToolDetail: View {
    let tool: Tool

    var body: some View {
        Tile(padding: Metrics.gridTilePadding) {
            if tool.kind == .sound { SoundDetail() }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(tool.kind.name)
        .debugAnchor("tool-detail:\(tool.kind.rawValue)")
    }
}

/// The tile of a tool on the dashboard. The button lies under its face, so that the controls on it keep their clicks.
struct ToolTile: View {
    let tool: Tool
    let span: TileSpan
    let isUnfolded: Bool
    let unfold: () -> Void
    let customise: () -> Void
    @Environment(PanelState.self) private var panel
    @Environment(SystemActions.self) private var actions
    @Environment(DashboardStore.self) private var store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var id: WidgetID { .tool(tool.kind, tool.argument) }

    var body: some View {
        let isOn = tool.kind.behaviour == .switches ? actions.isOn(tool) : nil
        let surface = TileSurface.choice(isOn == true || isUnfolded)
        ToolFace(tool: tool, span: span, isLive: true)
            .onTile(surface)
            .modifier(Behaviour(tool: tool, surface: surface, isOn: isOn, isUnfolded: isUnfolded, action: use))
            .disabled(actions.disabled(tool))
            .animation(Motion.resolve(Motion.snappy, reduceMotion: reduceMotion), value: isOn)
            .contextMenu {
                if tool.kind.behaviour != .shows {
                    Button(actionTitle(isOn), systemImage: tool.kind.symbol, action: use)
                        .disabled(actions.disabled(tool))
                    Divider()
                }
                Picker(String(localized: "Size"), systemImage: "square.resize", selection: Binding(
                    get: { store.widgets.first { $0.id == id }?.size ?? tool.kind.defaultSize },
                    set: { size in
                        withAnimation(Motion.resolve(Motion.gentle, reduceMotion: reduceMotion)) { store.setSize(size, of: id) }
                    }
                )) {
                    ForEach(WidgetSize.allCases, id: \.self) { size in Text(size.label).tag(size) }
                }
                MoveToPageMenu(id: id)
                Button(String(localized: "Customise"), systemImage: "square.grid.2x2", action: customise)
                Divider()
                Button(String(localized: "Remove from Dashboard"), systemImage: "minus.circle", role: .destructive) {
                    withAnimation(Motion.resolve(Motion.gentle, reduceMotion: reduceMotion)) { store.remove(id) }
                }
            }
    }

    private func actionTitle(_ isOn: Bool?) -> String {
        switch tool.kind.behaviour {
        case .opens: String(localized: "Open")
        case .unfolds: isUnfolded ? String(localized: "Hide details") : String(localized: "Show details")
        case .switches: isOn == true ? String(localized: "Turn Off") : String(localized: "Turn On")
        case .acts: tool.kind == .launch ? String(localized: "Open") : tool.title
        case .shows: tool.title
        }
    }

    private func use() {
        switch tool.kind.behaviour {
        case .opens(let page): panel.push(page)
        case .unfolds: unfold()
        case .switches, .acts: actions.use(tool)
        case .shows: break
        }
    }

    private struct Behaviour: ViewModifier {
        let tool: Tool
        let surface: TileSurface
        let isOn: Bool?
        let isUnfolded: Bool
        let action: () -> Void

        func body(content: Content) -> some View {
            if tool.kind.behaviour == .shows {
                content.groupSurface(surface).focusable().contentShape(.focusEffect, .rect(cornerRadius: Metrics.tileRadius))
            } else if tool.kind.behaviour == .switches || tool.kind.behaviour == .acts {
                Tile(surface: surface, padding: 0, action: action) { content }
                    .accessibilityLabel(tool.title)
                    .accessibilityValue(value)
                    .accessibilityHint(hint)
            } else {
                content.tileButton(surface, label: tool.title, value: value, hint: hint, action: action)
                    .accessibilityAddTraits(isUnfolded ? .isSelected : [])
            }
        }

        private var value: String {
            isOn.map { $0 ? String(localized: "On") : String(localized: "Off") }
                ?? (tool.kind.behaviour == .switches ? String(localized: "Unavailable") : "")
        }

        private var hint: String {
            switch tool.kind.behaviour {
            case .opens: String(localized: "Opens the tool")
            case .unfolds: isUnfolded ? String(localized: "Hides details") : String(localized: "Shows details")
            case .switches: String(localized: "Switches it on or off")
            case .acts, .shows: ""
            }
        }
    }
}

/// The face of a tile that is a button or a switch: its symbol at the top, what it does at the bottom and under that a
/// word on how it is. The same places as on the switches in Settings, so that one ink tile looks like another.
struct ToolPlate: View {
    let title: String
    let symbol: String
    var note: String?
    /// A picture instead of the symbol, such as the icon of an app.
    var image: NSImage?
    let span: TileSpan

    var body: some View {
        let large = span.rows > 1
        let iconSize: CGFloat = large ? 40 : 28
        VStack(alignment: .leading, spacing: 2) {
            Group {
                if let image {
                    Image(nsImage: image).resizable().interpolation(.high).frame(width: iconSize, height: iconSize).padding(.leading, -2)
                } else {
                    SymbolImage(symbol, renderingMode: .monochrome).font(.system(size: large ? 26 : 18, weight: .semibold))
                }
            }
            .frame(height: iconSize, alignment: .leading)
            Spacer(minLength: 4)
            Text(title)
                .font(large || span.columns > 1 ? .system(size: 14, weight: .semibold) : .tileTitle)
                .lineLimit(large ? 4 : 2)
                .minimumScaleFactor(0.85)
            if let note {
                Text(note)
                    .font(.system(size: 11))
                    .tileSecondary()
                    .lineLimit(large ? 3 : 1)
            }
        }
        .multilineTextAlignment(.leading)
        .padding(Metrics.gridTilePadding)
        .frame(maxWidth: .infinity, minHeight: span.minHeight, maxHeight: .infinity, alignment: .topLeading)
        .accessibilityElement(children: .combine)
        .allowsHitTesting(false)
    }
}
