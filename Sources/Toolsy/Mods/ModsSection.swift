import AppKit
import SwiftUI
import ToolsyEngine

/// The lists of mods that are above or below the dashboard: the user's groups, each under its name, and the mods in no
/// group, whose header has the install button.
struct ModsSection: View {
    let place: ModPlace
    @Environment(ModsModel.self) private var model

    var body: some View {
        ForEach(model.preferences.lists.filter { $0.place == place }) { list in
            if let name = list.name {
                ModGroupSection(list: list, name: name)
            } else {
                MainModsSection(list: list)
            }
        }
    }
}

/// The title of a list of mods, with its buttons at the end.
private struct ModListHeader<Buttons: View>: View {
    let title: String
    @ViewBuilder let buttons: Buttons

    var body: some View {
        HStack(spacing: 6) {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .lineLimit(1)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            buttons
        }
        .padding(.leading, Metrics.gridTilePadding)
        .padding(.trailing, (Metrics.headerHeight - Metrics.iconButtonSize) / 2)
        .padding(.top, 6)
    }
}

/// One of the user's groups; nothing while none of its mods is shown.
private struct ModGroupSection: View {
    let list: ModList
    let name: String
    @Environment(ModsModel.self) private var model

    var body: some View {
        let shown = model.mods(in: list).filter { !model.preferences.isHidden($0.id) }
        if !shown.isEmpty {
            VStack(spacing: Metrics.tileSpacing) {
                ModListHeader(title: name) {}
                ModListContent(list: list, mods: shown)
            }
            .debugAnchor("mod-group:\(name)")
        }
    }
}

/// The shown mods of a list in its style.
private struct ModListContent: View {
    let list: ModList
    let mods: [Mod]

    var body: some View {
        switch list.style {
        case .grid, .icons: ModGrid(list: list, mods: mods, isEditing: false)
        case .compact:
            SectionGroup {
                ForEach(mods) { mod in
                    CompactModRow(mod: mod)
                }
            }
        }
    }
}

/// The mods in no group: a header with the install button, the mods in the user's order, every hidden mod folded away at
/// the end, the folders that failed to load, or the empty state.
private struct MainModsSection: View {
    let list: ModList
    @Environment(ModsModel.self) private var model

    var body: some View {
        let store = model.store
        let preferences = model.preferences
        let shown = model.mods(in: list).filter { !preferences.isHidden($0.id) }
        let hidden = model.arrangedMods.filter { preferences.isHidden($0.id) && !model.isOnDashboard($0) }
        VStack(spacing: Metrics.tileSpacing) {
            ModListHeader(title: String(localized: "Mods")) {
                if model.isInstalling {
                    ProgressView().controlSize(.small).padding(.trailing, 4)
                }
                IconButton("plus", label: String(localized: "Install a mod…"), action: chooseMods)
                    .debugAnchor("install")
            }

            if !shown.isEmpty {
                ModListContent(list: list, mods: shown)
            }
            if !hidden.isEmpty {
                @Bindable var model = model
                SectionGroup(String(localized: "Hidden (\(hidden.count))"), isExpanded: $model.showsHiddenMods) {
                    ForEach(hidden) { mod in
                        CompactModRow(mod: mod)
                    }
                }
                .debugAnchor("hidden-mods")
            }
            ForEach(store.loadProblems) { problem in
                LoadProblemTile(problem: problem)
            }
            if store.mods.isEmpty, store.loadProblems.isEmpty {
                Tile {
                    EmptyState(
                        String(localized: "No mods yet"),
                        symbol: "puzzlepiece.extension",
                        message: String(localized: "Add a .toolsymod file with + or drop it on the menu bar icon.")
                    )
                }
            }
        }
    }

    private func chooseMods() {
        model.chooseAndInstall()
    }
}

/// One installed mod as a row of a group: icon, name, its status below it, and at the end its main switch or, for a
/// mod without one, its first quick control. Clicking it elsewhere opens the mod's page.
struct CompactModRow: View {
    let mod: Mod
    @Environment(ModsModel.self) private var model
    @Environment(PanelState.self) private var panel

    var body: some View {
        let appearance = model.appearance(of: mod)
        let quick = mod.hasSwitch ? nil : model.shownQuickControls(of: mod).first
        HStack(spacing: 8) {
            Button { panel.push(.mod(mod.id)) } label: {
                HStack(spacing: 10) {
                    ModSymbol(appearance: appearance).frame(width: 24)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 5) {
                            Text(appearance.name)
                                .font(.system(size: 13, weight: .semibold))
                                .lineLimit(1)
                            ModAttention(mod: mod)
                        }
                        if let status = mod.status, !status.isEmpty {
                            ModStatus(mod: mod, status: status)
                        }
                    }
                    Spacer(minLength: 4)
                }
                .frame(minHeight: Metrics.rowMinHeight)
                .contentShape(.rect)
            }
            .buttonStyle(RowButtonStyle())
            // Beside the row's button rather than inside it, so a click on the control is the control's.
            if mod.hasSwitch {
                ModSwitch(mod: mod)
                    .debugAnchor("tile-switch:\(mod.id)")
            } else if let quick {
                ModQuickControl(mod: mod, control: quick.control, place: .end)
                    .fixedSize()
                    .debugAnchor("quick:\(mod.id)/\(quick.index)")
            }
        }
        .environment(\.modTint, appearance.tint)
        .contextMenu { ModMenu(mod: mod) }
        .debugAnchor("tile:\(mod.id)")
    }
}

/// A mod's status with the dot of its level, or as plain text without one. That a mod with a switch is on or off the
/// switch says; its dot is there when something is the matter.
struct ModStatus: View {
    let mod: Mod
    let status: String

    var body: some View {
        if let level = mod.level.flatMap({ StatusLevel(rawValue: $0.rawValue) }), !mod.hasSwitch || level == .warn || level == .error {
            StatusLabel(status, level: level)
        } else {
            StatusText(status)
        }
    }
}

/// A quiet mark next to a mod's name when something needs the user: a failure or missing access.
struct ModAttention: View {
    let mod: Mod
    @Environment(ModsModel.self) private var model
    @Environment(\.tileIsFilled) private var tileIsFilled

    var body: some View {
        let remedy = ModInterface.remedy(for: mod.access)
        let name = model.appearance(of: mod).name
        if remedy == .reinstallModified {
            SymbolImage("exclamationmark.triangle.fill")
                .font(.system(size: 11))
                .foregroundStyle(tileIsFilled ? .primary : Color.red)
                .help(ModInterface.explanation(of: .reinstallModified, modName: name).title)
                .accessibilityLabel(String(localized: "Files changed after installation"))
        } else if let error = mod.error {
            Image(systemName: "exclamationmark.circle.fill")
                .font(.system(size: 11))
                .foregroundStyle(tileIsFilled ? .primary : Color.red)
                .help(ModInterface.displayedError(error, of: mod.manifest, named: name))
                .accessibilityLabel(String(localized: "Error"))
        } else if remedy != nil {
            Image(systemName: "lock.fill")
                .font(.system(size: 10))
                .foregroundStyle(tileIsFilled ? .primary : Color.orange)
                .help(String(localized: "Needs administrator access"))
                .accessibilityLabel(String(localized: "Needs administrator access"))
        }
    }
}

/// The context menu of a mod's tile: open it, switch it, use its quick controls, change how it looks, the size of its
/// tile or where it is, hide it, remove it.
struct ModMenu: View {
    let mod: Mod
    @Environment(ModsModel.self) private var model
    @Environment(PanelState.self) private var panel
    @Environment(DashboardStore.self) private var dashboard
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let isHidden = model.preferences.isHidden(mod.id), isOnDashboard = model.isOnDashboard(mod)
        Button(String(localized: "Open"), systemImage: "arrow.right.circle") { panel.push(.mod(mod.id)) }
        if mod.hasSwitch {
            let isOn = model.isSwitchedOn(mod)
            Button(isOn ? String(localized: "Turn Off") : String(localized: "Turn On"), systemImage: "power") {
                model.setEnabled(mod, !isOn)
            }
            .disabled(!model.canSwitch(mod))
        }
        ModQuickMenuItems(mod: mod)
        Divider()
        Button(String(localized: "Appearance…"), systemImage: "paintbrush") { panel.push(.modAppearance(mod.id)) }
        if model.tileStyle(of: mod) == .grid, isOnDashboard || !isHidden {
            Picker(String(localized: "Tile Size"), systemImage: "square.resize", selection: Binding(
                get: { model.tileSize(of: mod) },
                set: { size in withAnimation(Motion.resolve(Motion.gentle, reduceMotion: reduceMotion)) { model.setTileSize(size, of: mod) } }
            )) {
                ForEach(WidgetSize.allCases, id: \.self) { size in
                    Text(size.label).tag(size)
                }
            }
        }
        Picker(String(localized: "Place"), systemImage: "square.grid.3x1.below.line.grid.1x2", selection: Binding(
            get: { model.home(of: mod) },
            set: { home in withAnimation(Motion.resolve(Motion.gentle, reduceMotion: reduceMotion)) { model.move(mod, to: home) } }
        )) {
            ForEach(model.homes) { option in
                Text(option.label).tag(option.value)
            }
        }
        MoveToPageMenu(id: .tile(ofMod: mod.id))
        if !isOnDashboard {
            Button(isHidden ? String(localized: "Show in the List") : String(localized: "Hide from the List"),
                   systemImage: isHidden ? "eye" : "eye.slash") {
                withAnimation(Motion.resolve(Motion.gentle, reduceMotion: reduceMotion)) { model.preferences.setHidden(!isHidden, mod.id) }
            }
        }
        Button(String(localized: "Customise"), systemImage: "square.grid.2x2") {
            withAnimation(Motion.resolve(Motion.gentle, reduceMotion: reduceMotion)) {
                dashboard.customise(in: panel, selecting: isOnDashboard ? .tile(ofMod: mod.id) : nil)
            }
        }
        Divider()
        Button(String(localized: "Remove…"), systemImage: "trash", role: .destructive) { model.remove(mod) }
    }
}

/// The main switch of a mod, on its row in the compact list and in its page header, in the mod's colour.
struct ModSwitch: View {
    let mod: Mod
    @Environment(ModsModel.self) private var model

    var body: some View {
        let appearance = model.appearance(of: mod)
        GlassSwitch(
            isOn: Binding(get: { model.isSwitchedOn(mod) }, set: { model.setEnabled(mod, $0) }),
            isBusy: model.requestedSwitch[mod.id] != nil || mod.isSwitching,
            tint: appearance.tint,
            label: appearance.name
        )
        .disabled(model.removing.contains(mod.id))
    }
}

/// A mod folder that could not be loaded, with its reason and a way to delete it.
private struct LoadProblemTile: View {
    let problem: LoadProblem
    @Environment(ModsModel.self) private var model

    var body: some View {
        Tile(padding: 10) {
            HStack(alignment: .top, spacing: 10) {
                IconBadge("exclamationmark.triangle.fill", tint: .orange, size: 32)
                VStack(alignment: .leading, spacing: 2) {
                    Text(problem.folder)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                    Text("Couldn’t be loaded: \(problem.message)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
                Spacer(minLength: 4)
                GlassButton(String(localized: "Remove…"), kind: .destructive) { model.removeBrokenMod(problem) }
                    .debugAnchor("remove-broken:\(problem.folder)")
            }
        }
    }
}
