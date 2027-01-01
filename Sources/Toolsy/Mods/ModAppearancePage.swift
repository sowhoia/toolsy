import AppKit
import SwiftUI
import ToolsyEngine

/// Where the user gives a mod a name, a colour and an icon of their own, and its tile a finish, a size, its parts and a
/// place. Each choice applies at once wherever Toolsy shows the mod, and each falls back to the mod's own or to what all
/// tiles have.
struct ModAppearancePage: View {
    let id: String
    @Environment(ModsModel.self) private var model

    var body: some View {
        if let mod = model.mod(id: id) {
            AppearanceEditor(mod: mod)
        } else {
            PageScaffold(String(localized: "Appearance")) {
                Tile {
                    EmptyState(String(localized: "This mod is no longer installed"), symbol: "puzzlepiece.extension")
                }
            }
        }
    }
}

private struct AppearanceEditor: View {
    let mod: Mod
    @Environment(ModsModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(PanelState.self) private var panel
    @State private var part = Part.look

    private enum Part { case look, tile, place }

    var body: some View {
        let look = model.preferences.look(of: mod.id)
        let appearance = model.appearance(of: mod)
        // Only the choices scroll. The tile stays at its actual size even at the end of the symbol palette.
        VStack(spacing: Metrics.tileSpacing) {
            PageHeader(title: String(localized: "Appearance"), subtitle: appearance.name,
                       showsBack: !panel.path.isEmpty, onBack: panel.pop) {
                EmptyView()
            } accessory: {
                EmptyView()
            }
            ModPreview(mod: mod)
            SegmentedPicker(selection: Binding(
                get: { part },
                set: { new in withAnimation(Motion.resolve(Motion.gentle, reduceMotion: reduceMotion)) { part = new } }
            ), options: [
                PickerOption(value: .look, label: String(localized: "Look")),
                PickerOption(value: .tile, label: String(localized: "Tile")),
                PickerOption(value: .place, label: String(localized: "Place")),
            ], label: String(localized: "Appearance"))
            .debugAnchor("look-part")
            ScrollView {
                VStack(spacing: Metrics.tileSpacing) {
                    switch part {
                    case .look: LookChoices(mod: mod, look: look, change: change)
                    case .tile: TileChoices(mod: mod, look: look, change: change)
                    case .place: SectionGroup { ModPlacementRows(mod: mod) }
                    }
                }
                .padding(.horizontal, Metrics.panelPadding)
                .padding(.vertical, 4)
            }
            .id(part)
            .padding(.horizontal, -Metrics.panelPadding)
            .debugAnchor("scroll")
            .transition(.opacity)
        }
        .frame(maxHeight: panel.isExpanded ? nil : panel.maxPageHeight, alignment: .top)
    }

    private func change(_ body: (inout ModLook) -> Void) {
        var look = model.preferences.look(of: mod.id)
        body(&look)
        withAnimation(Motion.resolve(Motion.snappy, reduceMotion: reduceMotion)) { model.setLook(look, of: mod) }
    }
}

/// The mod as its list shows it, as large as it is there and changing with every choice. Only to be looked at.
private struct ModPreview: View {
    let mod: Mod
    @Environment(ModsModel.self) private var model
    @State private var width = Metrics.panelWidth - 2 * Metrics.panelPadding

    var body: some View {
        let geometry = GridGeometry(width: width, tileHeight: Metrics.gridTileHeight)
        let appearance = model.appearance(of: mod)
        Group {
            switch model.tileStyle(of: mod) {
            case .grid:
                let span = model.tileSize(of: mod).span
                let surface = model.surface(of: mod).keySurface
                ModTileFace(mod: mod, span: span)
                    .onTile(surface)
                    .groupSurface(surface)
                    .frame(width: geometry.width(ofSpan: span.columns))
            case .icons:
                ModIconFace(mod: mod).frame(width: 78)
            case .compact:
                SectionGroup { CompactModRow(mod: mod) }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .environment(\.modTint, appearance.tint)
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(appearance.name)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 4)
        .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { width = $0 }
        .debugAnchor("look-preview")
    }
}

/// The mod's name, colour and icon.
private struct LookChoices: View {
    let mod: Mod
    let look: ModLook
    let change: ((inout ModLook) -> Void) -> Void

    var body: some View {
        let own = ModAppearance(manifest: mod.manifest)
        let tint = ModAppearance(manifest: mod.manifest, look: look).tint
        VStack(alignment: .leading, spacing: 6) {
            TextFieldRow(String(localized: "Name"), placeholder: own.name, value: look.name ?? "") { name in
                change { $0.name = name }
            }
            .debugAnchor("look-name")
            Text("Leave it empty for the mod’s own name, “\(own.name)”.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(Metrics.gridTilePadding)
        VStack(alignment: .leading, spacing: 10) {
            Text("Colour").font(.system(size: 15, weight: .bold)).accessibilityAddTraits(.isHeader)
            ColourChoices(selection: look.tint, own: own.tint) { name in change { $0.tint = name } }
                .padding(.vertical, 2)
            SpectrumField(colour: tint) { hex in change { $0.tint = hex } }
                .padding(.vertical, 2)
        }
        .padding(.horizontal, Metrics.gridTilePadding)
        VStack(alignment: .leading, spacing: 8) {
            Text("Icon").font(.system(size: 15, weight: .bold)).accessibilityAddTraits(.isHeader)
            SymbolChoices(selection: look.icon, own: own.symbol) { symbol in change { $0.icon = symbol } }
                .padding(.vertical, 2)
            SymbolNameRow(selection: look.icon) { symbol in change { $0.icon = symbol } }
        }
        .padding(Metrics.gridTilePadding)
        GlassButton(String(localized: "Use the Mod’s Own Look"), icon: "arrow.uturn.backward") {
            // A name still being typed is kept when its field loses focus; it does, and then everything goes.
            NSApp.keyWindow?.makeFirstResponder(nil)
            DispatchQueue.main.async { change { $0 = ModLook(finish: $0.finish) } }
        }
        .disabled(ModLook(finish: look.finish) == look)
        .debugAnchor("look-reset")
    }
}

/// The finish, the size and the parts of the mod's tile.
private struct TileChoices: View {
    let mod: Mod
    let look: ModLook
    let change: ((inout ModLook) -> Void) -> Void
    @Environment(ModsModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if model.tileStyle(of: mod) == .grid {
            SectionGroup(String(localized: "Tile Finish")) {
                FinishPicker(selection: look.finish, standard: model.preferences.tileFinish, tint: model.appearance(of: mod).tint) { finish in
                    change { $0.finish = finish }
                }
                .padding(.vertical, 2)
            }
            SectionGroup {
                ModSizeRow(mod: mod)
            }
            SectionGroup(String(localized: "On the Tile"),
                         footer: mod.manifest.widgets.isEmpty ? nil : String(localized: "The value and chart are shown on tiles of two rows.")) {
                partSwitch(.status, label: String(localized: "Status"), icon: "text.alignleft")
                if !mod.manifest.quick.isEmpty {
                    partSwitch(.controls, label: String(localized: "Quick Controls"), icon: "switch.2")
                }
                if !mod.manifest.widgets.isEmpty {
                    partSwitch(.reading, label: String(localized: "Value and Chart"), icon: "chart.xyaxis.line")
                    if let reading = model.tileReading(of: mod) {
                        ReadingChoices(mod: mod, reading: reading)
                    }
                }
            }
        } else {
            Tile {
                EmptyState(String(localized: "This list has no tiles"), symbol: "square.grid.2x2",
                           message: String(localized: "Choose the grid for the mod’s list in Customise to give it a tile."))
            }
        }
    }

    private func partSwitch(_ part: ModTilePart, label: String, icon: String) -> some View {
        SwitchRow(label, icon: icon, isOn: Binding(
            get: { model.preferences.shows(part, of: mod.id) },
            set: { shows in
                withAnimation(Motion.resolve(Motion.gentle, reduceMotion: reduceMotion)) { model.preferences.setShows(shows, part, of: mod.id) }
            }
        ))
        .debugAnchor("tile-part:\(part.rawValue)")
    }
}

/// Which of the mod's values its tile shows, and how it is drawn.
private struct ReadingChoices: View {
    let mod: Mod
    let reading: ModTileReading
    @Environment(ModsModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let appearance = model.appearance(of: mod)
        if mod.manifest.widgets.count > 1 {
            PickerRow(String(localized: "Value"), selection: Binding(
                get: { reading.widget.id },
                set: { id in change { $0.widget = id } }
            ), options: mod.manifest.widgets.map {
                PickerOption(value: $0.id, label: ModInterface.widgetTitle($0, of: mod, appearance: appearance))
            }, presentation: .menu)
            .debugAnchor("reading-widget")
        }
        // A round dial has no place beside the badge.
        let styles = WidgetInfo.styles(of: reading.widget).filter { $0 != .gauge(.dial) }
        if styles.count > 1 {
            StyleRow(styles: styles, selection: reading.style, tint: appearance.tint) { style in
                change { reading in
                    switch style {
                    case .chart(let style): reading.chartStyle = style
                    case .gauge(let style): reading.gaugeStyle = style
                    }
                }
            }
            .debugAnchor("reading-style")
        }
    }

    private func change(_ body: (inout ModReading) -> Void) {
        var reading = model.preferences.reading(of: mod.id)
        body(&reading)
        withAnimation(Motion.resolve(Motion.gentle, reduceMotion: reduceMotion)) { model.preferences.setReading(reading, of: mod.id) }
    }
}

/// Any colour: a field with every hue from side to side, light at the top and deep at the bottom, and a drop to drag over
/// it; under it the colour as text. The colour is kept when the drop is let go.
private struct SpectrumField: View {
    let colour: Color
    let onSelect: (String) -> Void
    @Environment(\.self) private var environment
    /// Where the drop is while it is dragged.
    @State private var dragged: SpectrumPoint?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var size: CGSize = .zero

    var body: some View {
        let resolved = colour.resolve(in: environment)
        let hex = SpectrumPoint.hex(red: Double(resolved.red), green: Double(resolved.green), blue: Double(resolved.blue))
        let point = dragged ?? SpectrumPoint(red: Double(resolved.red), green: Double(resolved.green), blue: Double(resolved.blue))
        let shape = RoundedRectangle(cornerRadius: Metrics.innerRadius, style: .continuous)
        VStack(spacing: 8) {
            shape
                .fill(LinearGradient(colors: stride(from: 0.0, through: 1, by: 1 / 12).map { Color(hue: $0, saturation: 1, brightness: 1) },
                                     startPoint: .leading, endPoint: .trailing))
                .overlay {
                    shape.fill(LinearGradient(stops: [
                        .init(color: .white.opacity(1 - SpectrumPoint.leastSaturation), location: 0),
                        .init(color: .white.opacity(0), location: 0.5),
                        .init(color: .black.opacity(0), location: 0.5),
                        .init(color: .black.opacity(1 - SpectrumPoint.leastBrightness), location: 1),
                    ], startPoint: .top, endPoint: .bottom))
                }
                .frame(height: 60)
                .onGeometryChange(for: CGSize.self, of: { $0.size }) { size = $0 }
                .overlay {
                    Circle()
                        .fill(dragged?.colour ?? colour)
                        .strokeBorder(.white, lineWidth: 2.5)
                        .shadow(color: .black.opacity(0.35), radius: 3, y: 1)
                        .frame(width: 22, height: 22)
                        .scaleEffect(dragged == nil || reduceMotion ? 1 : 1.2)
                        .animation(Motion.resolve(Motion.snappy, reduceMotion: reduceMotion), value: dragged == nil)
                        .position(x: 11 + point.hue * max(size.width - 22, 0), y: 11 + point.depth * max(size.height - 22, 0))
                }
                .contentShape(shape)
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { dragged = self.point(at: $0.location) }
                    .onEnded { value in
                        onSelect(self.point(at: value.location).hex)
                        dragged = nil
                    })
                .debugAnchor("look-spectrum")
                .accessibilityElement()
                .accessibilityLabel(String(localized: "Any Colour"))
                .accessibilityValue(hex)
                .accessibilityAdjustableAction { direction in
                    var next = point
                    next.hue = min(max(point.hue + (direction == .increment ? 0.05 : -0.05), 0), 1)
                    onSelect(next.hex)
                }
            TextFieldRow(String(localized: "Any Colour"), placeholder: "#RRGGBB", value: dragged?.hex ?? hex) { text in
                let hex = text.hasPrefix("#") ? text : "#" + text
                if Tint.resolve(hex) != nil { onSelect(hex.uppercased()) }
            }
            .debugAnchor("look-hex")
        }
    }

    private func point(at location: CGPoint) -> SpectrumPoint {
        SpectrumPoint(hue: min(max((location.x - 11) / max(size.width - 22, 1), 0), 1),
                      depth: min(max((location.y - 11) / max(size.height - 22, 1), 0), 1))
    }
}

/// A place in the field of colours, both ways from 0 to 1.
nonisolated struct SpectrumPoint: Equatable {
    var hue: Double
    /// From light at 0 over the pure hue in the middle to deep at 1.
    var depth: Double

    static let leastSaturation = 0.25
    static let leastBrightness = 0.3

    init(hue: Double, depth: Double) {
        self.hue = hue
        self.depth = depth
    }

    /// The place closest to a colour; the field has no greys.
    init(red: Double, green: Double, blue: Double) {
        let high = max(red, green, blue), low = min(red, green, blue), range = high - low
        let saturation = high > 0 ? range / high : 0
        var hue = 0.0
        if range > 0 {
            hue = if high == red { (green - blue) / range } else if high == green { 2 + (blue - red) / range } else { 4 + (red - green) / range }
            hue = (hue / 6).truncatingRemainder(dividingBy: 1)
            if hue < 0 { hue += 1 }
        }
        let lightness = (1 - saturation) / (1 - Self.leastSaturation), darkness = (1 - high) / (1 - Self.leastBrightness)
        self.init(hue: hue, depth: min(max(0.5 + (darkness - lightness) / 2, 0), 1))
    }

    private var components: (saturation: Double, brightness: Double) {
        depth < 0.5 ? (Self.leastSaturation + (1 - Self.leastSaturation) * depth * 2, 1)
                    : (1, 1 - (1 - Self.leastBrightness) * (depth - 0.5) * 2)
    }

    var colour: Color {
        Color(hue: hue, saturation: components.saturation, brightness: components.brightness)
    }

    /// The colour as a look keeps it.
    var hex: String {
        let (saturation, brightness) = components
        func channel(_ offset: Double) -> Double {
            let k = (offset + hue * 6).truncatingRemainder(dividingBy: 6)
            return brightness * (1 - saturation * max(0, min(k, 4 - k, 1)))
        }
        return Self.hex(red: channel(5), green: channel(3), blue: channel(1))
    }

    static func hex(red: Double, green: Double, blue: Double) -> String {
        "#" + [red, green, blue].map { value in
            let digits = String(Int((min(max(value, 0), 1) * 255).rounded()), radix: 16, uppercase: true)
            return digits.count == 1 ? "0" + digits : digits
        }.joined()
    }
}

/// Any SF Symbol by its name, for one that is not among those offered. A name macOS does not know changes nothing and
/// says so.
private struct SymbolNameRow: View {
    let selection: String?
    let onSelect: (String) -> Void
    @State private var unknown: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            TextFieldRow(String(localized: "Any SF Symbol"), placeholder: "airplane", value: unknown ?? selection ?? "") { text in
                let name = text.trimmingCharacters(in: .whitespaces)
                let exists = SymbolImage.exists(name)
                unknown = exists || name.isEmpty ? nil : name
                if exists { onSelect(name) }
            }
            .debugAnchor("look-symbol-name")
            if unknown != nil {
                Text("macOS has no symbol with this name. The SF Symbols app from Apple lists them all.")
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .onChange(of: selection) { unknown = nil }
    }
}

/// Seven to a row: the mod's own colour first, then the palette.
private struct ColourChoices: View {
    let selection: String?
    let own: Color
    let onSelect: (String?) -> Void

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 0), count: 7), spacing: 8) {
            ColourSwatch(colour: own, isSelected: selection == nil, label: String(localized: "The mod’s own colour"), isOwn: true) {
                onSelect(nil)
            }
            .debugAnchor("look-tint:own")
            ForEach(ModLook.palette, id: \.self) { name in
                ColourSwatch(colour: Tint.color(name), isSelected: selection == name, label: Self.label(of: name)) {
                    onSelect(name)
                }
                .debugAnchor("look-tint:\(name)")
            }
        }
    }

    private static func label(of name: String) -> String {
        switch name {
        case "red": String(localized: "Red")
        case "orange": String(localized: "Orange")
        case "yellow": String(localized: "Yellow")
        case "green": String(localized: "Green")
        case "mint": String(localized: "Mint")
        case "teal": String(localized: "Teal")
        case "cyan": String(localized: "Cyan")
        case "blue": String(localized: "Blue")
        case "indigo": String(localized: "Indigo")
        case "purple": String(localized: "Purple")
        case "pink": String(localized: "Pink")
        case "brown": String(localized: "Brown")
        default: String(localized: "Grey")
        }
    }
}

/// A round drop of colour; the chosen one is ringed in ink. The mod's own carries a mark that says so.
private struct ColourSwatch: View {
    let colour: Color
    let isSelected: Bool
    let label: String
    var isOwn = false
    let action: () -> Void
    @State private var isHovered = false
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle().fill(colour)
                Circle().strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
                if isOwn || isSelected {
                    Image(systemName: isOwn ? "arrow.uturn.backward" : "checkmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(colour.prefersDarkLabel(in: colorScheme, above: 0.3) ? .black : .white)
                }
            }
            .frame(width: 26, height: 26)
            .padding(4)
            .overlay {
                Circle()
                    .strokeBorder(Color.ink, lineWidth: 2)
                    .opacity(isSelected ? 1 : 0)
            }
            .overlay { Circle().strokeBorder(Color.ink.opacity(isHovered && !isSelected ? 0.4 : 0), lineWidth: 1) }
            .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .contentShape(.focusEffect, .circle)
        .help(label)
        .accessibilityLabel(label)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .animation(Motion.fade, value: isSelected)
        .animation(Motion.fade, value: isHovered)
        .onHover { isHovered = $0 }
    }
}

/// Seven to a row: the mod's own icon first, then the icons offered for mods.
private struct SymbolChoices: View {
    let selection: String?
    let own: String
    let onSelect: (String?) -> Void

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 0), count: 7), spacing: 6) {
            // A chosen icon that is the mod's own (an update of the mod can make it so) is shown as the mod's own.
            SymbolCell(symbol: own, isSelected: selection == nil || selection == own,
                       label: String(localized: "The mod’s own icon")) {
                onSelect(nil)
            }
            .debugAnchor("look-icon:own")
            ForEach(ModLook.symbols.filter { $0 != own }, id: \.self) { symbol in
                SymbolCell(symbol: symbol, isSelected: selection == symbol) { onSelect(symbol) }
                    .debugAnchor("look-icon:\(symbol)")
            }
        }
    }
}

/// An icon lies directly on the panel until it is chosen. Without a `label` VoiceOver reads the
/// symbol's own description.
struct SymbolCell: View {
    let symbol: String
    let isSelected: Bool
    var label: String?
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        let surface = TileSurface.choice(isSelected)
        let shape = RoundedRectangle(cornerRadius: Metrics.innerRadius, style: .continuous)
        Button(action: action) {
            SymbolImage(symbol, renderingMode: .monochrome)
                .font(.system(size: 16, weight: .medium))
                .frame(width: 36, height: 36)
                .onTile(surface)
                .background { shape.fill(Color.ink.opacity(isSelected ? 1 : isHovered ? 0.1 : 0)) }
                .contentShape(shape)
        }
        .buttonStyle(.plain)
        .contentShape(.focusEffect, shape)
        .modifier(OptionalLabel(label: label))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .animation(Motion.fade, value: isSelected)
        .animation(Motion.fade, value: isHovered)
        .onHover { isHovered = $0 }
    }
}

private struct OptionalLabel: ViewModifier {
    let label: String?

    func body(content: Content) -> some View {
        if let label {
            content.help(label).accessibilityLabel(label)
        } else {
            content
        }
    }
}
