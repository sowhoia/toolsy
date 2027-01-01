import AppKit
import os
import SwiftUI
import ToolsyShared

/// Settings: the version and updates, starting at login, developer mode, alerts about the Mac, the administrator helper, the
/// mods folder, diagnostics for a bug report and quitting.
struct SettingsPage: View {
    @Environment(PanelState.self) private var panel
    @Environment(ModsModel.self) private var model
    @Environment(LoginItem.self) private var loginItem
    @Environment(UpdateChecker.self) private var updates
    @Environment(AppSettings.self) private var settings

    var body: some View {
        PageScaffold(String(localized: "Settings")) {
            PageColumns {
                AboutTile()
                TileRows(columns: 2) {
                    loginTile
                    ToggleTile(String(localized: "Auto-check for updates"), symbol: "arrow.triangle.2.circlepath", help: AboutTile.explanation,
                               isOn: Binding(get: { updates.checksAutomatically }, set: { updates.checksAutomatically = $0 }))
                        .debugAnchor("updates-automatic")
                }
                loginNote
                if let error = settings.saveError { InlineBanner(error) }
                MenuBarSection()
                if !panel.isExpanded { HotKeysSection() }
                AlertsSection()
            } trailing: {
                if panel.isExpanded { HotKeysSection() }
                SectionGroup(String(localized: "Mods")) {
                    SettingsSwitch(title: String(localized: "Developer Mode"), icon: "hammer", anchor: "developer-mode",
                                   isOn: Binding(get: { model.developerMode }, set: { model.developerMode = $0 }))
                        .help(String(localized: "Mods reload when their files change, and each mod’s page shows its recent runs."))
                    helper
                    action(String(localized: "Show Mods Folder in Finder"), icon: "folder", perform: showModsFolder)
                }
                SectionGroup {
                    CopyDiagnosticsRow()
                        .help(String(localized: "Diagnostics are text for a bug report: the versions, this Mac, the mods and what they ran lately. Never their settings or what they printed."))
                    #if DEBUG
                    action(String(localized: "Component gallery"), icon: "square.grid.2x2") { panel.push(.gallery) }
                    #endif
                }
                GlassButton(String(localized: "Quit Toolsy"), icon: "power", fillsWidth: true) {
                    NSApp.terminate(nil)
                }
            }
        }
        .onAppear { loginItem.refresh() }
        // The helper can change behind Toolsy's back; show what is true now.
        .task { await model.store.refreshAccess() }
    }

    private var loginTile: some View {
        let reason: String? = if loginItem.state == .unavailable {
            String(localized: "Open from Applications")
        } else if !loginItem.canChange {
            String(localized: "Locked in test mode")
        } else {
            nil
        }
        let help = loginItem.state == .unavailable
            ? String(localized: "macOS doesn’t recognise this copy of Toolsy. Open Toolsy from the Applications folder to use this.")
            : loginItem.canChange ? "" : String(localized: "Not changed in this test run.")
        return ToggleTile(String(localized: "Open at Login"), symbol: "person.crop.circle.badge.checkmark", help: help, note: reason,
                          isOn: Binding(get: { loginItem.state == .on || loginItem.state == .needsApproval },
                                        set: { loginItem.set($0) }))
            .disabled(reason != nil)
            .debugAnchor("open-at-login")
    }

    @ViewBuilder private var loginNote: some View {
        if loginItem.state == .needsApproval {
            HStack(spacing: 10) {
                Text("Allow Toolsy in System Settings to open it at login.")
                    .font(.caption)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                GlassButton(String(localized: "Open…"), action: loginItem.openSystemSettings)
            }
            .padding(.horizontal, Metrics.gridTilePadding)
        }
        if let error = loginItem.lastError {
            InlineBanner(error, kind: .error)
        }
    }

    private var helper: some View {
        let status = model.store.helperStatus
        return VStack(alignment: .leading, spacing: 8) {
            ValueRow(String(localized: "Administrator helper"), value: Self.text(for: status), icon: "lock.shield",
                     tint: status == .ready ? StatusLevel.ok.color : status == .needsUpdate ? StatusLevel.warn.color : nil)
                .help(String(localized: "Mods that change system settings run their commands through Toolsy’s helper. Toolsy installs it with the first mod that needs it; macOS asks for your password only then, and once more after Toolsy is updated."))
            if status == .needsUpdate {
                Text("Update the helper to run administrator commands.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            // Nothing to press while there is no helper: installing a mod that needs it installs it.
            if status != .notInstalled {
                HStack(spacing: 8) {
                    if status == .needsUpdate {
                        GlassButton(String(localized: "Update…"), isBusy: model.isChangingHelper,
                                    fillsWidth: true, action: { model.installHelper() })
                            .debugAnchor("helper-install")
                    }
                    GlassButton(String(localized: "Remove…"), kind: .destructive, isBusy: model.isChangingHelper,
                                fillsWidth: true, action: { model.uninstallHelper() })
                        .debugAnchor("helper-remove")
                }
            }
        }
    }

    private func action(_ title: String, icon: String, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            HStack {
                ControlLabel(title, icon: icon)
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            .frame(minHeight: GlassSwitch.trackSize.height)
            .contentShape(.rect)
        }
        .buttonStyle(RowButtonStyle())
    }

    private static func text(for status: HelperStatus) -> String {
        switch status {
        case .notInstalled: String(localized: "Not installed")
        case .needsUpdate: String(localized: "Needs an update")
        case .ready: String(localized: "Ready")
        }
    }

    private func showModsFolder() {
        let folder = model.directories.mods
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            Logger(subsystem: ToolsyPaths.bundleIdentifier, category: "settings")
                .error("cannot create the mods folder: \(error.localizedDescription, privacy: .public)")
        }
        NSWorkspace.shared.open(folder)
    }
}

/// The whole row still switches the setting. Only the switch takes keyboard focus and speaks for the row.
struct SettingsSwitch: View {
    let title: String
    let icon: String
    let anchor: String
    @Binding var isOn: Bool

    var body: some View {
        HStack(spacing: 10) {
            Button { isOn.toggle() } label: {
                ControlLabel(title, icon: icon)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, minHeight: GlassSwitch.trackSize.height, alignment: .leading)
                    .contentShape(.rect)
            }
            .buttonStyle(RowButtonStyle())
            .focusable(false)
            .accessibilityHidden(true)
            GlassSwitch(isOn: $isOn, label: title)
                .debugAnchor(anchor)
        }
    }
}

private struct MenuBarSection: View {
    @Environment(PanelState.self) private var panel
    @Environment(AppSettings.self) private var settings
    @Environment(MenuBarMetrics.self) private var metrics
    @Environment(ModsModel.self) private var mods
    @State private var expanded = false

    var body: some View {
        @Bindable var settings = settings
        SectionGroup(String(localized: "Menu bar"), isExpanded: $expanded) {
            let readings = metrics.readings + mods.menuBarReadings
            if !readings.isEmpty {
                Image(nsImage: MenuBarImage.make(readings, hideIcon: settings.hidesMenuIcon))
                    .resizable()
                    .scaledToFit()
                    .frame(maxHeight: 18)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
                    .accessibilityLabel(readings.map { [$0.name, $0.value].compactMap(\.self).joined(separator: " ") }.joined(separator: ", "))
            }
            ForEach(metrics.available, id: \.self) { metric in
                SettingsSwitch(title: metric.title, icon: metric.symbol, anchor: "metric:\(metric.rawValue)",
                               isOn: Binding(get: { settings.menuMetrics.contains(metric) },
                                             set: { settings.set(metric, shown: $0) }))
            }
            SettingsSwitch(title: String(localized: "Hide the Toolsy icon"), icon: MenuBarImage.icon, anchor: "hide-icon",
                           isOn: $settings.hidesMenuIcon)
                .disabled(readings.isEmpty)
                .help(String(localized: "The icon stays when there’s nothing else to show."))
        }
        .debugAnchor("menu-section")
        .onAppear { expanded = panel.isExpanded }
    }
}
