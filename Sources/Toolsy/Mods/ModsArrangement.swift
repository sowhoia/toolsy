import SwiftUI
import ToolsyEngine

// The lists of mods in the panel's Customise mode, where they are on the page: the user's groups and the mods in none,
// each with its style and its mods, hidden ones too, to drag anywhere, to hide and to give their options.

/// The lists that are above or below the dashboard.
struct ModsArrangement: View {
    let place: ModPlace
    @Environment(ModsModel.self) private var model
    @Environment(PanelState.self) private var panel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if !model.store.mods.isEmpty {
            ForEach(model.preferences.lists.filter { $0.place == place }) { list in
                ModListEditor(list: list)
                    .id(list.id ?? "")
            }
            if place == .belowDashboard {
                GlassButton(String(localized: "New Group"), icon: "plus", fillsWidth: true, action: addGroup)
                    .debugAnchor("group-add")
            }
        }
    }

    /// The new group may be out of sight: the page scrolls to it.
    private func addGroup() {
        var id: String?
        withAnimation(Motion.resolve(Motion.gentle, reduceMotion: reduceMotion), completionCriteria: .logicallyComplete) {
            id = model.preferences.addGroup(named: String(localized: "New Group"))
        } completion: {
            panel.scrollTarget = id
        }
    }
}

private struct ModListEditor: View {
    let list: ModList
    @Environment(ModsModel.self) private var model

    var body: some View {
        VStack(spacing: Metrics.tileSpacing) {
            ModListEditorHeader(list: list)
            Group {
                let grid = ModGrid(list: list, mods: model.mods(in: list), isEditing: true)
                if list.style == .compact {
                    grid
                        .padding(.horizontal, Metrics.tilePadding)
                        .padding(.vertical, 5)
                        .groupSurface()
                } else {
                    grid
                }
            }
            .id(list.style)
            .transition(.opacity)
        }
        .debugAnchor("mods-arrangement")
    }
}

/// The name of a list, a group's to be typed over, its style, and a menu with its place and what else a group has.
private struct ModListEditorHeader: View {
    let list: ModList
    @Environment(ModsModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let styles = [
        PickerOption(value: ModListStyle.grid, label: String(localized: "Grid"), icon: "square.grid.2x2"),
        PickerOption(value: ModListStyle.compact, label: String(localized: "List"), icon: "list.bullet"),
        PickerOption(value: ModListStyle.icons, label: String(localized: "Icons"), icon: "circle.grid.2x2"),
    ]

    private var motion: Animation {
        Motion.resolve(Motion.gentle, reduceMotion: reduceMotion)
    }

    var body: some View {
        let preferences = model.preferences
        HStack(spacing: 8) {
            Group {
                if let id = list.id, let name = list.name {
                    TextFieldRow(placeholder: String(localized: "Group Name"), value: name) { preferences.renameGroup(id, to: $0) }
                        .debugAnchor("group-name")
                } else {
                    Text("Mods")
                        .font(.system(size: 13, weight: .semibold))
                        .accessibilityAddTraits(.isHeader)
                        .padding(.leading, Metrics.gridTilePadding)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            SegmentedPicker(selection: Binding(
                get: { list.style },
                set: { style in withAnimation(motion) { preferences.setStyle(style, ofList: list.id) } }
            ), options: Self.styles, label: String(localized: "List Style"), showsOnlyIcons: true)
            .frame(width: 114)
            .debugAnchor("mods-style")
            IconMenu("ellipsis", label: String(localized: "More")) {
                Picker(String(localized: "Place"), selection: Binding(
                    get: { list.place },
                    set: { place in withAnimation(motion) { preferences.setPlace(place, ofList: list.id) } }
                )) {
                    ForEach(ModPlace.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                .pickerStyle(.inline)
                if let id = list.id {
                    let index = preferences.groups.firstIndex { $0.id == id }
                    Button(String(localized: "Move Up"), systemImage: "arrow.up") {
                        withAnimation(motion) { preferences.moveGroup(id, by: -1) }
                    }
                    .disabled(index == 0)
                    Button(String(localized: "Move Down"), systemImage: "arrow.down") {
                        withAnimation(motion) { preferences.moveGroup(id, by: 1) }
                    }
                    .disabled(index == preferences.groups.count - 1)
                    Divider()
                    // Its mods stay installed and go back to the mods in no group, so there is nothing to ask.
                    Button(String(localized: "Delete Group"), systemImage: "trash", role: .destructive) {
                        withAnimation(motion) { preferences.removeGroup(id) }
                    }
                }
            }
            .debugAnchor("list-menu")
        }
        .padding(.top, 6)
    }
}

extension ModPlace {
    var label: String {
        switch self {
        case .aboveDashboard: String(localized: "Above the widgets")
        case .belowDashboard: String(localized: "Below the widgets")
        }
    }
}

/// A mod among the rows of a list in Customise: what it looks like, whether it is listed, and the handle that says it can be
/// dragged.
struct ArrangedMod: View {
    let mod: Mod
    let isFirst: Bool
    let isSelected: Bool
    @Environment(ModsModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let appearance = model.appearance(of: mod)
        let isHidden = model.preferences.isHidden(mod.id)
        HStack(spacing: 10) {
            HStack(spacing: 10) {
                IconBadge(appearance.symbol, tint: appearance.tint, size: 26)
                Text(appearance.name)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
            }
            // A hidden mod is greyed, as hidden files are in Finder.
            .opacity(isHidden ? 0.45 : 1)
            .accessibilityElement(children: .combine)
            .accessibilityValue(isHidden ? String(localized: "Hidden") : "")
            Spacer(minLength: 8)
            Button {
                withAnimation(Motion.resolve(Motion.snappy, reduceMotion: reduceMotion)) { model.preferences.setHidden(!isHidden, mod.id) }
            } label: {
                Image(systemName: isHidden ? "eye.slash" : "eye")
                    .font(.system(size: 13))
                    .foregroundStyle(isHidden ? .tertiary : .secondary)
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(GlyphButtonStyle())
            .help(isHidden ? String(localized: "Show in the List") : String(localized: "Hide from the List"))
            .accessibilityLabel(isHidden ? String(localized: "Show “\(appearance.name)” in the List")
                                         : String(localized: "Hide “\(appearance.name)” from the List"))
            .debugAnchor("tile-listed:\(mod.id)")
            Image(systemName: "line.3.horizontal")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.tertiary)
                .accessibilityHidden(true)
        }
        .frame(height: GridShape.rows.emptyRowHeight)
        .background {
            RoundedRectangle(cornerRadius: GridShape.rows.corner, style: .continuous)
                .fill(Color.accentColor.opacity(isSelected ? 0.18 : 0))
                .padding(.horizontal, -8)
        }
        .overlay(alignment: .top) { if !isFirst { Hairline() } }
        .contentShape(.rect)
        .contextMenu { ModMenu(mod: mod) }
        .debugAnchor("tile:\(mod.id)")
    }
}

/// A small round button around a symbol, lit up under the pointer.
private struct GlyphButtonStyle: ButtonStyle {
    @State private var isHovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background {
                Circle().fill(Color.primary.opacity(configuration.isPressed ? 0.14 : isHovered ? 0.07 : 0))
            }
            .contentShape(.circle)
            .contentShape(.focusEffect, .circle)
            .animation(Motion.fade, value: isHovered)
            .onHover { isHovered = $0 }
    }
}
