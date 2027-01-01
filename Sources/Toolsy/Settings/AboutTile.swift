import SwiftUI

/// The same update on Home and in Settings. Settings always identifies the installed build, even during an update.
struct AboutTile: View {
    var onDashboard = false
    @Environment(UpdateChecker.self) private var updates
    @Environment(UpdateInstaller.self) private var installer
    @State private var copied = CopyFeedback()

    var body: some View {
        Tile(padding: Metrics.gridTilePadding) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    Image(nsImage: NSApp.applicationIconImage)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 46, height: 46)
                        .padding(.leading, -4)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(title)
                            .font(.system(size: hasUpdate ? 16 : 21, weight: .bold))
                            .tracking(-0.3)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityAddTraits(.isHeader)
                        HStack(spacing: 8) {
                            if onDashboard, let previous = updates.updatedFrom, installer.installation == nil {
                                Text("from version \(previous.description)")
                            } else if case .failed(.notRestarted) = installer.installation?.phase {
                                Text("from version \(updates.running.description)")
                            } else {
                                version
                                if let release, let package = release.package {
                                    Label(Format.storage(package.size), systemImage: "arrow.down")
                                }
                            }
                        }
                        .font(.system(size: 12).monospacedDigit())
                        .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    accessory
                }
                if let installation = installer.installation {
                    InstallationStatus(installation: installation)
                } else if let release {
                    UpdateOffer(release: release)
                } else if !onDashboard {
                    switch updates.status {
                    case .upToDate:
                        ControlLabel(String(localized: "Toolsy is up to date"), icon: "checkmark.circle.fill", tint: .green)
                    case .failed(let message):
                        HStack(alignment: .firstTextBaseline, spacing: 7) {
                            Image(systemName: "exclamationmark.triangle")
                                .foregroundStyle(.orange)
                                .accessibilityHidden(true)
                            Text(message)
                                .font(.rowLabel)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    default:
                        EmptyView()
                    }
                }
            }
        }
        .onDisappear { if !onDashboard { updates.dismissResult() } }
    }

    /// What the check sends and what an update does.
    static var explanation: String {
        String(localized: "Toolsy asks GitHub for its latest release and sends nothing but its own version. An update is downloaded only when you click Update and Restart, and installed only if Toolsy’s developer signed it.")
    }

    private var release: LatestRelease? {
        guard installer.installation == nil, !onDashboard || updates.updatedFrom == nil,
              case .available(let release) = updates.status else { return nil }
        return release
    }

    private var hasUpdate: Bool { installer.installation != nil || release != nil || onDashboard }

    private var title: String {
        if let installation = installer.installation { return UpdateBanner.title(of: installation) }
        if let release { return String(localized: "Toolsy \(release.version.description) is available") }
        if onDashboard { return String(localized: "Toolsy was updated to \(updates.running.description)") }
        return "Toolsy"
    }

    @ViewBuilder private var accessory: some View {
        if let installation = installer.installation {
            if case .failed = installation.phase, onDashboard {
                PutAwayButton(help: String(localized: "Dismiss")) { installer.dismissFailure() }
            }
        } else if let release {
            if onDashboard {
                PutAwayButton(help: String(localized: "Hide until the next version. Settings still offers this one.")) {
                    updates.putAwayOffer(of: release)
                }
            }
        } else if onDashboard {
            GlassButton(String(localized: "What’s New")) { updates.openRunningVersionPage() }
                .debugAnchor("update-whats-new")
        } else {
            GlassButton(String(localized: "Check for updates"), isBusy: updates.status == .checking) {
                Task { await updates.checkNow() }
            }
            .help(Self.explanation)
            .debugAnchor("update-check")
        }
    }

    @ViewBuilder private var version: some View {
        let version = Self.version
        if onDashboard {
            Text("You have \(updates.running.description)")
        } else {
            Button { copied.copy(version) } label: {
                Text(copied.isShowing ? String(localized: "Copied") : String(localized: "Version \(version)"))
                    .lineLimit(1)
                    .fixedSize()
                    .contentShape(.rect)
            }
            .buttonStyle(RowButtonStyle())
            .help(String(localized: "Click to copy"))
            .accessibilityHint(String(localized: "Copies the value"))
        }
    }

    private static var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "—"
        let build = info?["CFBundleVersion"] as? String
        return build.map { "\(short) (\($0))" } ?? short
    }
}
