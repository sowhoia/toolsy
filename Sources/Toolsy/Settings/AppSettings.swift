import Foundation
import Observation
import os
import ToolsyShared

private let logger = Logger(subsystem: ToolsyPaths.bundleIdentifier, category: "settings")

/// A program that overload protection leaves at full speed, because the user said so.
struct ProtectedProgram: Codable, Hashable, Identifiable {
    /// The id of its `ProcessGroup`.
    let id: String
    /// What it was called when it was added: it need not be running when the list is shown.
    var name: String
}

/// Toolsy's own choices beyond the dashboard and developer mode: the alerts about the Mac, overload protection and updates.
/// Saved in `Settings.json` in the data root after every change, so a debug run on scratch data neither sees nor
/// changes the user's. One instance lives for the life of the app.
///
/// Loading never fails: without a file, or with one that cannot be read or comes from a newer Toolsy, the defaults
/// apply and the file is left alone until something changes.
@Observable
final class AppSettings {
    static let version = 1

    private(set) var menuMetrics: [MenuMetric] {
        didSet { if menuMetrics != oldValue { save() } }
    }
    var hidesMenuIcon: Bool {
        didSet { if hidesMenuIcon != oldValue { save() } }
    }
    private(set) var recentCommands: [String]
    private(set) var saveError: String?

    func set(_ metric: MenuMetric, shown: Bool) {
        guard shown != menuMetrics.contains(metric) else { return }
        if shown { menuMetrics.append(metric) } else { menuMetrics.removeAll { $0 == metric } }
    }

    /// A launch or a search must never overwrite settings we could not read.
    func remember(_ command: String) {
        guard !keepsUnusableFile, recentCommands.first != command else { return }
        recentCommands = [command] + recentCommands.filter { $0 != command }.prefix(7)
        save()
    }

    /// The alerts that are on; none until the user switches one on.
    var alerts: Set<MacAlert> {
        didSet { if alerts != oldValue { save() } }
    }

    /// Whether Toolsy slows down heavy programs in the background while the Mac is overloaded (`OverloadGuard`); off until
    /// the user switches it on.
    var overloadProtection: Bool {
        didSet { if overloadProtection != oldValue { save() } }
    }

    /// The programs it never slows down, in the order the user added them.
    var neverSlowDown: [ProtectedProgram] {
        didSet { if neverSlowDown != oldValue { save() } }
    }

    /// Whether Toolsy looks for a new version by itself; on until the user switches it off.
    var checksForUpdates: Bool {
        didSet { if checksForUpdates != oldValue { save() } }
    }

    /// The newest version the user has been told about, so that each one is announced once.
    var announcedVersion: String? {
        didSet { if announcedVersion != oldValue { save() } }
    }

    /// The version whose offer the user put away on the dashboard; Settings still offers it, and a newer one is offered
    /// everywhere again.
    var dismissedUpdate: String? {
        didSet { if dismissedUpdate != oldValue { save() } }
    }

    /// The version of Toolsy that ran last, so that a newer one can say it was updated. Toolsy notes it by itself, so
    /// noting it never replaces a file this version cannot use; a change the user makes does.
    var lastRunVersion: String? {
        didSet { if lastRunVersion != oldValue, !keepsUnusableFile { save() } }
    }

    @ObservationIgnored let file: URL
    /// A file is there that could not be used: damaged, or from a newer Toolsy.
    @ObservationIgnored private var keepsUnusableFile: Bool

    init(file: URL) {
        self.file = file
        let saved = Self.load(file)
        keepsUnusableFile = saved == nil && FileManager.default.fileExists(atPath: file.path(percentEncoded: false))
        alerts = saved?.alerts ?? []
        overloadProtection = saved?.overloadProtection ?? false
        neverSlowDown = saved?.neverSlowDown ?? []
        checksForUpdates = saved?.checksForUpdates ?? true
        announcedVersion = saved?.announcedVersion
        dismissedUpdate = saved?.dismissedUpdate
        lastRunVersion = saved?.lastRunVersion
        var seen: Set<MenuMetric> = []
        menuMetrics = (saved?.menuMetrics ?? []).compactMap(MenuMetric.init(rawValue:)).filter { seen.insert($0).inserted }
        hidesMenuIcon = saved?.hidesMenuIcon ?? false
        recentCommands = Array((saved?.recentCommands ?? []).prefix(8))
    }

    // MARK: File

    /// `Settings.json`. Every field but the version may be missing, and alerts this version does not know are
    /// skipped, so a file of an older or newer Toolsy of the same format version still loads.
    private struct SavedSettings: Codable {
        var version: Int
        var alerts: Set<MacAlert>
        var overloadProtection: Bool
        var neverSlowDown: [ProtectedProgram]
        var checksForUpdates: Bool
        var announcedVersion: String?
        var dismissedUpdate: String?
        var lastRunVersion: String?
        var menuMetrics: [String]?
        var hidesMenuIcon: Bool?
        var recentCommands: [String]?

        private enum CodingKeys: String, CodingKey {
            case version, alerts, overloadProtection, neverSlowDown, checksForUpdates, announcedVersion, dismissedUpdate, lastRunVersion
            case menuMetrics, hidesMenuIcon, recentCommands
        }

        init(version: Int, alerts: Set<MacAlert>, overloadProtection: Bool, neverSlowDown: [ProtectedProgram],
             checksForUpdates: Bool, announcedVersion: String?, dismissedUpdate: String?, lastRunVersion: String?) {
            self.version = version
            self.alerts = alerts
            self.overloadProtection = overloadProtection
            self.neverSlowDown = neverSlowDown
            self.checksForUpdates = checksForUpdates
            self.announcedVersion = announcedVersion
            self.dismissedUpdate = dismissedUpdate
            self.lastRunVersion = lastRunVersion
        }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            version = try container.decode(Int.self, forKey: .version)
            alerts = Set(try container.decodeIfPresent([String].self, forKey: .alerts)?.compactMap(MacAlert.init(rawValue:)) ?? [])
            overloadProtection = try container.decodeIfPresent(Bool.self, forKey: .overloadProtection) ?? false
            neverSlowDown = try container.decodeIfPresent([ProtectedProgram].self, forKey: .neverSlowDown) ?? []
            checksForUpdates = try container.decodeIfPresent(Bool.self, forKey: .checksForUpdates) ?? true
            announcedVersion = try container.decodeIfPresent(String.self, forKey: .announcedVersion)
            dismissedUpdate = try container.decodeIfPresent(String.self, forKey: .dismissedUpdate)
            lastRunVersion = try container.decodeIfPresent(String.self, forKey: .lastRunVersion)
            menuMetrics = try container.decodeIfPresent([String].self, forKey: .menuMetrics)
            hidesMenuIcon = try container.decodeIfPresent(Bool.self, forKey: .hidesMenuIcon)
            recentCommands = try container.decodeIfPresent([String].self, forKey: .recentCommands)
        }

        func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(version, forKey: .version)
            try container.encode(alerts.map(\.rawValue).sorted(), forKey: .alerts)
            try container.encode(overloadProtection, forKey: .overloadProtection)
            try container.encode(neverSlowDown, forKey: .neverSlowDown)
            try container.encode(checksForUpdates, forKey: .checksForUpdates)
            try container.encodeIfPresent(announcedVersion, forKey: .announcedVersion)
            try container.encodeIfPresent(dismissedUpdate, forKey: .dismissedUpdate)
            try container.encodeIfPresent(lastRunVersion, forKey: .lastRunVersion)
            try container.encodeIfPresent(menuMetrics, forKey: .menuMetrics)
            try container.encodeIfPresent(hidesMenuIcon, forKey: .hidesMenuIcon)
            try container.encodeIfPresent(recentCommands, forKey: .recentCommands)
        }
    }

    private struct SavedVersion: Decodable {
        var version: Int
    }

    private func save() {
        var saved = SavedSettings(version: Self.version, alerts: alerts, overloadProtection: overloadProtection,
                                  neverSlowDown: neverSlowDown, checksForUpdates: checksForUpdates, announcedVersion: announcedVersion,
                                  dismissedUpdate: dismissedUpdate, lastRunVersion: lastRunVersion)
        saved.menuMetrics = menuMetrics.map(\.rawValue)
        saved.hidesMenuIcon = hidesMenuIcon
        saved.recentCommands = recentCommands
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            try ToolFile.write(encoder.encode(saved), to: file, replacing: true)
            keepsUnusableFile = false
            saveError = nil
        } catch {
            saveError = String(localized: "Couldn’t save settings. Check the permissions on the Toolsy folder.")
            // The choice holds for this run; only the next launch would not know it.
            logger.error("settings could not be saved to \(self.file.path(percentEncoded: false)): \(error.localizedDescription, privacy: .public)")
        }
    }

    /// The saved settings, or nil when the defaults apply.
    private static func load(_ file: URL) -> SavedSettings? {
        let data: Data
        do {
            data = try Data(contentsOf: file)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return nil  // never changed
        } catch {
            logger.error("settings \(file.path(percentEncoded: false)) cannot be read: \(error.localizedDescription, privacy: .public)")
            return nil
        }
        let decoder = JSONDecoder()
        do {
            let version = try decoder.decode(SavedVersion.self, from: data).version
            guard version <= Self.version else {
                logger.notice("settings are of a newer version (\(version)); using the defaults")
                return nil
            }
            return try decoder.decode(SavedSettings.self, from: data)
        } catch {
            logger.error("settings \(file.path(percentEncoded: false)) are damaged: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }
}
