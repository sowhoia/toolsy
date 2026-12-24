import AppKit
import SwiftUI
import ToolsyEngine
import ToolsyShared

/// The page of one installed mod: header with its switch, what needs attention, its interface as
/// the manifest describes it, and what the mod is.
///
/// The page body depends only on the manifest; each part below reads the state it shows, so a patch
/// re-renders controls in place without re-creating them (focus, drags and spinners survive).
struct ModPage: View {
    let id: String
    @Environment(ModsModel.self) private var model

    var body: some View {
        if let mod = model.mod(id: id) {
            ModPageContent(mod: mod)
        } else if let problem = model.store.loadProblems.first(where: { $0.folder == id }) {
            // Its folder stopped loading, as when a mod being edited has a mistake; fixed, the mod comes back here.
            PageScaffold(id) {
                Tile {
                    EmptyState(String(localized: "This mod couldn’t be loaded"), symbol: "exclamationmark.triangle",
                               message: problem.message)
                        .textSelection(.enabled)
                }
            }
        } else {
            // Removed (or replaced by a version that failed to load) while its page was open.
            PageScaffold(String(localized: "Mod")) {
                Tile {
                    EmptyState(String(localized: "This mod is no longer installed"), symbol: "puzzlepiece.extension")
                }
            }
        }
    }
}

private struct ModPageContent: View {
    let mod: Mod
    @Environment(ModsModel.self) private var model

    var body: some View {
        let manifest = mod.manifest
        let appearance = model.appearance(of: mod)
        // Under a name of the user's own, the manifest's says which mod this is.
        let subtitle = appearance.isRenamed ? [manifest.name, manifest.version] : [manifest.version, manifest.author].compactMap(\.self)
        PageScaffold(
            appearance.name,
            subtitle: subtitle.joined(separator: " · "),
            badge: PageBadge(symbol: appearance.symbol, tint: appearance.tint, isLit: !mod.hasSwitch || model.isSwitchedOn(mod))
        ) {
            AttentionBanners(mod: mod)
            if manifest.ui.isEmpty {
                PlainModTile(mod: mod)
            } else {
                ModControls(mod: mod)
            }
            if !manifest.widgets.isEmpty {
                ModWidgetsSection(mod: mod)
            }
            PresentationSection(mod: mod)
            AboutMod(mod: mod)
            if model.developerMode {
                DeveloperSection(mod: mod)
            }
            RemoveModButton(mod: mod)
        } accessory: {
            if mod.hasSwitch {
                ModSwitch(mod: mod)
                    .padding(.trailing, 8)
                    .debugAnchor("page-switch")
            }
        }
        .environment(\.modTint, appearance.tint)
    }
}

/// Missing administrator access with the one action that fixes it, and the mod's current error.
private struct AttentionBanners: View {
    let mod: Mod
    @Environment(ModsModel.self) private var model

    var body: some View {
        let name = model.appearance(of: mod).name
        if let remedy = ModInterface.remedy(for: mod.access) {
            // Changed files are a warning, not just something missing.
            InlineBanner(ModInterface.explanation(of: remedy, modName: name).message,
                         kind: remedy == .reinstallModified ? .error : .warning,
                         action: InlineBanner.Action(
                             title: remedy == .updateHelper ? String(localized: "Update…") : String(localized: "Choose File…"),
                             isBusy: remedy == .updateHelper && model.isChangingHelper,
                             perform: { model.fixAccess(of: mod) }
                         ))
        }
        if let error = mod.error {
            InlineBanner(ModInterface.displayedError(error, of: mod.manifest, named: name), kind: .error) {
                withAnimation(Motion.snappy) { mod.dismissError() }
            }
            .debugAnchor("error-banner")
        }
    }
}

/// The page of a mod whose manifest declares no interface: what it is and how it is doing.
private struct PlainModTile: View {
    let mod: Mod
    @Environment(ModsModel.self) private var model

    var body: some View {
        let appearance = model.appearance(of: mod)
        Tile {
            VStack(spacing: 6) {
                IconBadge(appearance.symbol, tint: appearance.tint, size: 44, isLit: !mod.hasSwitch || model.isSwitchedOn(mod))
                    .padding(.bottom, 4)
                if let status = mod.status, !status.isEmpty {
                    StatusLabel(status, level: mod.level.flatMap { StatusLevel(rawValue: $0.rawValue) } ?? .off)
                        .equatable()
                }
                if let summary = mod.manifest.summary, !summary.isEmpty {
                    Text(summary)
                        .font(.system(size: 13))
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text(mod.hasSwitch
                     ? String(localized: "This mod has no settings. Turn it on or off with the switch above.")
                     : String(localized: "This mod has no settings."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
        }
    }
}

/// The mod's dashboard widgets, each with its current value and a switch that puts it on the dashboard
/// or takes it off. Templated widget titles, tints, and values are isolated in leaf views so 1 Hz
/// state patches never re-evaluate this section or its switches.
private struct ModWidgetsSection: View {
    let mod: Mod
    @Environment(DashboardStore.self) private var dashboard
    @Environment(ModsModel.self) private var model

    var body: some View {
        let appearance = model.appearance(of: mod)
        SectionGroup(String(localized: "Widgets")) {
            ForEach(mod.manifest.widgets, id: \.id) { widget in
                let id = WidgetID.mod(mod.id, widget: widget.id)
                let info = WidgetInfo(id: id, content: .mod(mod, widget, appearance))
                let switchTitle = widget.title.flatMap { $0.isEmpty || $0.contains("{{") ? nil : $0 } ?? appearance.name
                HStack(spacing: 10) {
                    ModWidgetBadge(info: info)
                    VStack(alignment: .leading, spacing: 1) {
                        ModWidgetTitle(info: info)
                        ModWidgetValueText(mod: mod, template: widget.value)
                    }
                    Spacer(minLength: 8)
                    GlassSwitch(isOn: Binding(get: { dashboard.contains(id) },
                                              set: { $0 ? dashboard.add(id) : dashboard.remove(id) }),
                                label: String(localized: "Show “\(switchTitle)” on the dashboard"))
                        .debugAnchor("widget-switch:\(id.rawValue)")
                }
                .frame(minHeight: Metrics.rowMinHeight)
            }
        }
        .debugAnchor("mod-widgets")
    }
}

/// How the mod looks in Toolsy, whether it is in the list of mods, and how wide its tile is there.
private struct PresentationSection: View {
    let mod: Mod
    @Environment(ModsModel.self) private var model
    @Environment(PanelState.self) private var panel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let appearance = model.appearance(of: mod)
        let preferences = model.preferences
        SectionGroup {
            ListRow(String(localized: "Appearance"), subtitle: String(localized: "Name, colour and icon"),
                    value: preferences.look(of: mod.id).isEmpty ? nil : String(localized: "Your own"),
                    icon: appearance.symbol, tint: appearance.tint) {
                panel.push(.modAppearance(mod.id))
            }
            .debugAnchor("mod-appearance")
            SwitchRow(String(localized: "Show in the List of Mods"), icon: "list.bullet", isOn: Binding(
                get: { !preferences.isHidden(mod.id) },
                set: { shown in withAnimation(Motion.resolve(Motion.gentle, reduceMotion: reduceMotion)) { preferences.setHidden(!shown, mod.id) } }
            ))
            .debugAnchor("mod-listed")
            if preferences.listStyle == .grid, !preferences.isHidden(mod.id) {
                PickerRow(String(localized: "Tile Size"), icon: "square.resize", selection: Binding(
                    get: { model.tileSize(of: mod) },
                    set: { model.setTileSize($0, of: mod) }
                ), options: WidgetSize.pickerOptions)
                .debugAnchor("mod-tile-size")
            }
        }
    }
}

/// Leaf badge for a mod widget so templated tints do not invalidate `ModWidgetsSection` or `GlassSwitch`.
private struct ModWidgetBadge: View {
    let info: WidgetInfo

    var body: some View {
        IconBadge(info.symbol, tint: info.tint, size: 24)
    }
}

/// Leaf title for a mod widget so templated titles do not invalidate `ModWidgetsSection` or `GlassSwitch`.
private struct ModWidgetTitle: View {
    let info: WidgetInfo

    var body: some View {
        Text(info.name).font(.rowLabel).lineLimit(1)
    }
}

/// Leaf readout for a mod widget's live value so frequent state patches do not re-evaluate the
/// enclosing `SectionGroup`, `IconBadge`, and `GlassSwitch` rows.
private struct ModWidgetValueText: View {
    let mod: Mod
    let template: String

    var body: some View {
        Text(mod.render(template))
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .contentTransition(.identity)
    }
}

/// Summary and website.
private struct AboutMod: View {
    let mod: Mod

    var body: some View {
        let manifest = mod.manifest
        // The plain page already shows the summary.
        let summary = manifest.ui.isEmpty ? nil : manifest.summary.flatMap { $0.isEmpty ? nil : $0 }
        let website = manifest.homepage.flatMap(URL.init(string:))
        if summary != nil || website != nil {
            SectionGroup(String(localized: "About This Mod")) {
                if let summary {
                    StyledText(summary)
                }
                if let website {
                    ListRow(String(localized: "Website"), value: website.host(), icon: "safari", tint: .blue) {
                        NSWorkspace.shared.open(website)
                    }
                }
            }
        }
    }
}

private struct RemoveModButton: View {
    let mod: Mod
    @Environment(ModsModel.self) private var model

    var body: some View {
        GlassButton(String(localized: "Remove Mod…"), icon: "trash", kind: .destructive,
                    isBusy: model.removing.contains(mod.id), fillsWidth: true) {
            model.remove(mod)
        }
        .debugAnchor("remove-mod")
    }
}
