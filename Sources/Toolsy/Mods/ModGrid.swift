import AppKit
import SwiftUI
import ToolsyEngine
import ToolsyShared

extension ModsModel {
    /// The columns a mod's tile asks for: the size the user chose, or the one its quick controls need.
    func tileSize(of mod: Mod) -> WidgetSize {
        preferences.tileSize(of: mod.id) ?? Self.automaticTileSize(quick: mod.manifest.quick)
    }

    /// Gives a mod's tile a size. The size its quick controls need is no choice of the user's, so that the tile still
    /// follows them when an update of the mod changes them.
    func setTileSize(_ size: WidgetSize, of mod: Mod) {
        preferences.setTileSize(size == Self.automaticTileSize(quick: mod.manifest.quick) ? nil : size, of: mod.id)
    }

    /// A small tile for a mod without quick controls, or with only a button with an icon, which sits in the tile's
    /// corner; a medium one, which has room for a row of two, for any other. Read from the manifest rather than from
    /// what `when` shows now, so that a tile never changes size by itself.
    static func automaticTileSize(quick: [ModControl]) -> WidgetSize {
        switch quick.count {
        case 0: .small
        case 1: ModTileControls.fitsCorner(quick[0]) ? .small : .medium
        default: .medium
        }
    }
}

/// The mods as tiles in a grid of three columns, in the user's order (`ModListStyle.grid`). In the list a tile opens its
/// mod's page, its round badge switches the mod and its quick controls work in place. In Customise (`isEditing`) the
/// grid holds every mod, hidden ones dimmed: a tile is dragged into another place, hidden or shown with its badge, and
/// clicked for its options.
struct ModGrid: View {
    let mods: [Mod]
    let isEditing: Bool
    @Environment(ModsModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var selected: String?

    var body: some View {
        let preferences = model.preferences
        TileGrid(mods, span: { model.tileSize(of: $0).columns }, isEditing: isEditing, accessoryID: $selected,
                 editHint: String(localized: "Shows its options"),
                 onMove: { id, position, among in preferences.move(id, toPosition: position, among: among) }) { mod, columns in
            if isEditing {
                EditableModTile(mod: mod, columns: columns, isSelected: selected == mod.id)
            } else {
                ModTile(mod: mod, columns: columns)
            }
        } accessory: { mod in
            ModTileOptions(mod: mod)
        } lifted: { mod, columns in
            ModTileFace(mod: mod, columns: columns)
                .padding(ModTileFace.padding)
                .environment(\.modTint, model.appearance(of: mod).tint)
        } editActions: { mod in
            let isHidden = preferences.isHidden(mod.id)
            Button(isHidden ? String(localized: "Show in the List") : String(localized: "Hide from the List")) {
                withAnimation(Motion.resolve(Motion.gentle, reduceMotion: reduceMotion)) { preferences.setHidden(!isHidden, mod.id) }
            }
        }
    }
}

/// Where a tile of `columns` columns shows the quick controls of its mod that are shown now: in a row along its bottom,
/// two on a medium tile and four on a wide one, or on a small tile the first one in its top corner when that is a button
/// with an icon. The mod's context menu has them all.
struct ModTileControls {
    var corner: (index: Int, control: ModControl)?
    var row: [(index: Int, control: ModControl)] = []

    init(columns: Int, shown: [(index: Int, control: ModControl)]) {
        guard columns > 1 else {
            corner = shown.first.flatMap { Self.fitsCorner($0.control) ? $0 : nil }
            return
        }
        row = Array(shown.prefix(columns >= GridPacking.columns ? 4 : 2))
    }

    /// Only a button with an icon fits the corner of a small tile, as a round icon button.
    static func fitsCorner(_ control: ModControl) -> Bool {
        if case .button(let button) = control.kind { button.icon != nil } else { false }
    }
}

/// A mod's tile in the list: a click opens the mod's page. Its switch and quick controls lie over the tile's button
/// rather than in it, so a click on them is theirs; the face leaves their places free.
private struct ModTile: View {
    let mod: Mod
    let columns: Int
    @Environment(ModsModel.self) private var model
    @Environment(PanelState.self) private var panel

    var body: some View {
        let appearance = model.appearance(of: mod)
        let isOn = mod.hasSwitch && model.isSwitchedOn(mod)
        let controls = ModTileControls(columns: columns, shown: model.shownQuickControls(of: mod))
        let padding = ModTileFace.padding
        // A mod that is on glows in its colour.
        Tile(tint: isOn ? appearance.tint : nil, padding: padding, action: { panel.push(.mod(mod.id)) }) {
            ModTileFace(mod: mod, columns: columns, leavesRoomForControls: true)
        }
        .accessibilityHint(String(localized: "Opens the mod"))
        .overlay(alignment: .topLeading) {
            if mod.hasSwitch {
                ModPowerButton(mod: mod)
                    .padding(padding)
                    .debugAnchor("tile-switch:\(mod.id)")
            }
        }
        .overlay(alignment: .topTrailing) {
            if let corner = controls.corner {
                ModQuickControl(mod: mod, control: corner.control, inRow: true)
                    .padding(.top, padding + (ModTileFace.badgeSize - Metrics.iconButtonSize) / 2)
                    .padding(.trailing, padding)
                    .debugAnchor("quick:\(mod.id)/\(corner.index)")
            }
        }
        .overlay(alignment: .bottom) {
            if !controls.row.isEmpty {
                ModQuickRow(mod: mod, controls: controls.row)
                    .padding([.horizontal, .bottom], padding)
            }
        }
        .environment(\.modTint, appearance.tint)
        .contextMenu { ModMenu(mod: mod) }
        .debugAnchor("tile:\(mod.id)")
    }
}

/// A mod's tile in Customise: what it shows in the list, inert, greyed while the mod is hidden from the list (as hidden
/// files are in Finder), with a badge that hides or shows it.
private struct EditableModTile: View {
    let mod: Mod
    let columns: Int
    let isSelected: Bool
    @Environment(ModsModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let appearance = model.appearance(of: mod)
        let isHidden = model.preferences.isHidden(mod.id)
        ModTileFace(mod: mod, columns: columns)
            .environment(\.tileCaptionInset, 18)
            .padding(ModTileFace.padding)
            .allowsHitTesting(false)
            .opacity(isHidden ? 0.45 : 1)
            .groupSurface(tint: isSelected ? .accentColor : nil)
            .overlay(alignment: .topTrailing) {
                ListedBadge(isHidden: isHidden, name: appearance.name) {
                    withAnimation(Motion.resolve(Motion.snappy, reduceMotion: reduceMotion)) {
                        model.preferences.setHidden(!isHidden, mod.id)
                    }
                }
                .debugAnchor("tile-listed:\(mod.id)")
            }
            .environment(\.modTint, appearance.tint)
            .accessibilityValue(isHidden ? String(localized: "Hidden") : "")
            .debugAnchor("tile:\(mod.id)")
    }
}

/// The badge in the corner of a mod's tile in Customise: open while the mod is in the list, crossed out while it is
/// hidden from it; a click changes which.
private struct ListedBadge: View {
    let isHidden: Bool
    let name: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: isHidden ? "eye.slash.circle.fill" : "eye.circle.fill")
                .symbolRenderingMode(.palette)
                .foregroundStyle(.white, isHidden ? Color.gray : Color.accentColor)
                .font(.system(size: 15, weight: .semibold))
                .contentTransition(.symbolEffect(.replace))
                .padding(6)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .help(isHidden ? String(localized: "Show in the List") : String(localized: "Hide from the List"))
        .accessibilityLabel(isHidden ? String(localized: "Show “\(name)” in the List")
                                     : String(localized: "Hide “\(name)” from the List"))
    }
}

/// What a mod's tile shows: its badge, name and status, and its quick controls. Without a row of quick controls the
/// badge is at the top and the name and status at the bottom, as in Control Center; with one the name is beside the
/// badge and the controls run along the bottom. It fills the tile, which is as tall as its row.
private struct ModTileFace: View {
    let mod: Mod
    let columns: Int
    /// In the list the switch and the quick controls are live views laid over the tile (`ModTile`), so the face only
    /// leaves their places free; otherwise (Customise, a tile being dragged) it draws the switch and the row of quick
    /// controls itself, inert. A small tile's corner is left to the eye badge of Customise.
    var leavesRoomForControls = false
    @Environment(ModsModel.self) private var model
    @Environment(\.tileCaptionInset) private var captionInset

    static let padding: CGFloat = 10
    static let badgeSize: CGFloat = 34

    var body: some View {
        let appearance = model.appearance(of: mod)
        let controls = ModTileControls(columns: columns, shown: model.shownQuickControls(of: mod))
        Group {
            if controls.row.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    badge(appearance)
                    Spacer(minLength: 8)
                    title(appearance)
                    status
                }
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 10) {
                        badge(appearance)
                        VStack(alignment: .leading, spacing: 2) {
                            title(appearance)
                            status
                        }
                        .padding(.trailing, captionInset)
                    }
                    Spacer(minLength: 0)
                    if leavesRoomForControls {
                        Color.clear.frame(height: Metrics.controlHeight)
                    } else {
                        ModQuickRow(mod: mod, controls: controls.row)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    /// The round switch of a mod that has one, or its icon.
    @ViewBuilder
    private func badge(_ appearance: ModAppearance) -> some View {
        if !mod.hasSwitch {
            IconBadge(appearance.symbol, tint: appearance.tint, size: Self.badgeSize)
        } else if leavesRoomForControls {
            Color.clear.frame(width: Self.badgeSize, height: Self.badgeSize)
        } else {
            IconBadge(appearance.symbol, tint: appearance.tint, size: Self.badgeSize, isLit: model.isSwitchedOn(mod), isRound: true)
        }
    }

    private func title(_ appearance: ModAppearance) -> some View {
        HStack(spacing: 5) {
            // A third of the panel is narrow for a long name: it shrinks a little before it is cut short.
            Text(appearance.name)
                .font(.system(size: 13, weight: .semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            ModAttention(mod: mod)
        }
    }

    /// The mod's status, or what it is while it has none.
    @ViewBuilder
    private var status: some View {
        if let status = mod.status, !status.isEmpty {
            ModStatus(mod: mod, status: status)
        } else if let summary = mod.manifest.summary, !summary.isEmpty {
            Text(summary).font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
    }
}

/// A mod's main switch on its tile: its badge as a round button that is lit in the mod's colour while the mod is on, as
/// the switches of Control Center are. While the switch changes, a spinner takes the place of the symbol.
private struct ModPowerButton: View {
    let mod: Mod
    @Environment(ModsModel.self) private var model

    var body: some View {
        let appearance = model.appearance(of: mod)
        let isOn = model.isSwitchedOn(mod)
        let isBusy = model.requestedSwitch[mod.id] != nil || mod.isSwitching
        Button {
            guard model.canSwitch(mod) else { return }
            model.setEnabled(mod, !isOn)
            NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
        } label: {
            IconBadge(appearance.symbol, tint: appearance.tint, size: ModTileFace.badgeSize, isLit: isOn, isRound: true,
                      isBusy: isBusy)
        }
        .buttonStyle(PowerButtonStyle())
        .disabled(model.removing.contains(mod.id))
        .help(isOn ? String(localized: "Turn Off") : String(localized: "Turn On"))
        .accessibilityRepresentation {
            // The toggle says on or off; while it changes, its hint says so.
            Toggle(appearance.name, isOn: Binding(get: { isOn }, set: { model.setEnabled(mod, $0) }))
                .accessibilityHint(isBusy ? String(localized: "In progress") : "")
        }
    }
}

/// A round button that swells a little under the pointer and gives under a press.
private struct PowerButtonStyle: ButtonStyle {
    @State private var isHovered = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        let hovered = isHovered && isEnabled
        configuration.label
            .brightness(configuration.isPressed ? -0.04 : hovered ? 0.05 : 0)
            .scaleEffect(reduceMotion ? 1 : configuration.isPressed ? 0.92 : hovered ? 1.06 : 1)
            .opacity(isEnabled ? 1 : 0.45)
            .contentShape(.circle)
            .contentShape(.focusEffect, .circle)
            .animation(Motion.liquid, value: configuration.isPressed)
            .animation(Motion.snappy, value: hovered)
            .onHover { isHovered = $0 }
    }
}

/// The options of a mod's tile in Customise, under its row: its size, whether it is in the list, and its appearance.
private struct ModTileOptions: View {
    let mod: Mod
    @Environment(ModsModel.self) private var model
    @Environment(PanelState.self) private var panel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var motion: Animation {
        Motion.resolve(Motion.gentle, reduceMotion: reduceMotion)
    }

    var body: some View {
        let appearance = model.appearance(of: mod)
        let preferences = model.preferences
        SectionGroup(appearance.name) {
            // A size moves tiles to other rows, so it animates.
            PickerRow(String(localized: "Size"), selection: Binding(
                get: { model.tileSize(of: mod) },
                set: { size in withAnimation(motion) { model.setTileSize(size, of: mod) } }
            ), options: WidgetSize.pickerOptions)
            .debugAnchor("tile-option-size")
            SwitchRow(String(localized: "Show in the List"), icon: "eye", isOn: Binding(
                get: { !preferences.isHidden(mod.id) },
                set: { shown in withAnimation(motion) { preferences.setHidden(!shown, mod.id) } }
            ))
            .debugAnchor("tile-option-listed")
            ListRow(String(localized: "Appearance"), subtitle: String(localized: "Name, colour and icon"),
                    icon: appearance.symbol, tint: appearance.tint) {
                panel.push(.modAppearance(mod.id))
            }
            .debugAnchor("tile-option-appearance")
        }
    }
}
