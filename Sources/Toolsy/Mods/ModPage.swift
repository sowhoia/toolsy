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
        PageScaffold(appearance.name, subtitle: appearance.isRenamed ? appearance.originalName : nil,
                     badge: PageBadge(symbol: appearance.symbol, tint: appearance.tint,
                                      isLit: !mod.hasSwitch || model.isSwitchedOn(mod))) {
            AttentionBanners(mod: mod)
            ModHeadline(mod: mod)
            if !manifest.ui.isEmpty {
                ModControls(mod: mod)
            }
            VStack(alignment: .leading, spacing: 8) {
                Hairline().padding(.vertical, 6)
                if !manifest.widgets.isEmpty {
                    ModWidgetsSection(mod: mod)
                }
                PresentationSection(mod: mod)
                AboutMod(mod: mod)
            }
            .padding(.horizontal, Metrics.gridTilePadding)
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

/// Read status here so that a countdown never rebuilds the controls or interrupts a drag.
private struct ModHeadline: View {
    let mod: Mod
    @Environment(ModsModel.self) private var model

    var body: some View {
        let title = leadingTitle
        VStack(alignment: .leading, spacing: 6) {
            if let status = mod.status, !status.isEmpty {
                if let remaining = ModTileFace.status(status, beyond: title) {
                    statusLine(remaining, isHeadline: title == nil)
                }
            } else if mod.hasSwitch {
                statusLine(model.isSwitchedOn(mod) ? String(localized: "On") : String(localized: "Off"), isHeadline: title == nil)
            }
            if mod.manifest.ui.isEmpty {
                Text(mod.hasSwitch
                     ? String(localized: "This mod has no settings. Turn it on or off with the switch above.")
                     : String(localized: "This mod has no settings."))
                    .font(.rowLabel)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Metrics.gridTilePadding)
        .padding(.top, 4)
    }

    /// A leading title can already show the reading in the status, for instance a countdown.
    private var leadingTitle: String? {
        guard let first = mod.manifest.ui.first, case .text(let text) = first.kind, text.style == .title,
              mod.isVisible(first) else { return nil }
        let title = mod.render(text.text)
        return title.isEmpty ? nil : title
    }

    private func statusLine(_ status: String, isHeadline: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            if let level = mod.level.flatMap({ StatusLevel(rawValue: $0.rawValue) }),
               !mod.hasSwitch || level == .warn || level == .error {
                Circle().fill(level.color).frame(width: 8, height: 8)
                    .alignmentGuide(.firstTextBaseline) { $0[.bottom] + (isHeadline ? 4 : 1) }
            }
            Text(status)
                .font(.system(size: isHeadline ? 28 : 13, weight: isHeadline ? .bold : .semibold).monospacedDigit())
                .tracking(isHeadline ? -0.6 : 0)
                .fixedSize(horizontal: false, vertical: true)
                .tickingValue()
        }
    }
}

/// Missing administrator access with the one action that fixes it, and the mod's current error.
private struct AttentionBanners: View {
    let mod: Mod
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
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
                withAnimation(Motion.resolve(Motion.snappy, reduceMotion: reduceMotion)) { mod.dismissError() }
            }
            .debugAnchor("error-banner")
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
        VStack(alignment: .leading, spacing: 10) {
            Text("Widgets").font(.tileTitle).foregroundStyle(.secondary).accessibilityAddTraits(.isHeader)
            ForEach(mod.manifest.widgets, id: \.id) { widget in
                let id = WidgetID.mod(mod.id, widget: widget.id)
                let info = WidgetInfo(id: id, content: .mod(mod, widget, appearance))
                let switchTitle = widget.title.flatMap { $0.isEmpty || $0.contains("{{") ? nil : $0 } ?? appearance.name
                HStack(spacing: 8) {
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
        let preferences = model.preferences
        SectionRows {
            ListRow(String(localized: "Appearance"), subtitle: String(localized: "Name, colour, icon and tile"),
                    value: preferences.look(of: mod.id).isEmpty ? nil : String(localized: "Your own"),
                    icon: "paintpalette") {
                panel.push(.modAppearance(mod.id))
            }
            .debugAnchor("mod-appearance")
            SwitchRow(String(localized: "Show in the List of Mods"), icon: "list.bullet", isOn: Binding(
                get: { !preferences.isHidden(mod.id) },
                set: { shown in withAnimation(Motion.resolve(Motion.gentle, reduceMotion: reduceMotion)) { preferences.setHidden(!shown, mod.id) } }
            ))
            .debugAnchor("mod-listed")
        }
    }
}

/// Leaf badge for a mod widget so templated tints do not invalidate `ModWidgetsSection` or `GlassSwitch`.
private struct ModWidgetBadge: View {
    let info: WidgetInfo

    var body: some View {
        SymbolImage(info.symbol, renderingMode: .monochrome)
            .font(.system(size: 14, weight: .medium))
            .foregroundStyle(info.tint)
            .frame(width: 18)
            .accessibilityHidden(true)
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
/// enclosing rows or their switches.
private struct ModWidgetValueText: View {
    let mod: Mod
    let template: String

    var body: some View {
        Text(mod.render(template))
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .tickingValue()
    }
}

/// Summary and website.
private struct AboutMod: View {
    let mod: Mod

    var body: some View {
        let manifest = mod.manifest
        VStack(alignment: .leading, spacing: 6) {
            Text("About This Mod")
                .font(.tileTitle)
                .foregroundStyle(.secondary)
                .accessibilityAddTraits(.isHeader)
            if let summary = manifest.summary, !summary.isEmpty {
                StyledText(summary)
            }
            if let website = manifest.homepage.flatMap(URL.init(string:)) {
                ListRow(String(localized: "Website"), value: website.host(), icon: "safari") {
                    NSWorkspace.shared.open(website)
                }
            }
        }
        .padding(.top, 4)
    }
}

private struct RemoveModButton: View {
    let mod: Mod
    @Environment(ModsModel.self) private var model

    var body: some View {
        let manifest = mod.manifest
        HStack(spacing: 12) {
            Text([manifest.author, manifest.version].compactMap { $0 }.joined(separator: " · "))
                .font(.system(size: 11, weight: .medium).monospacedDigit())
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            GlassButton(String(localized: "Remove Mod…"), icon: "trash", kind: .destructive,
                        isBusy: model.removing.contains(mod.id)) {
                model.remove(mod)
            }
            .fixedSize()
            .debugAnchor("remove-mod")
        }
        .padding(.horizontal, Metrics.gridTilePadding)
        .padding(.vertical, 6)
    }
}
