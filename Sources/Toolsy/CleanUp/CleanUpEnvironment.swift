import AppKit
import Synchronization

extension CleanUpModel {
    /// What the model learns from the Mac around it; tests make it up.
    struct Environment {
        var now: () -> Date = { .now }
        /// The names of the running apps by bundle id.
        var runningApps: @MainActor () -> [String: String] = readRunningApps
        /// Where the app with a bundle id is installed.
        var appPath: @Sendable (_ bundleID: String) -> String? = findApp
        /// Which programs use which files below a folder.
        var readUse: @Sendable (_ root: String) -> FileUse = { FileUse.read(below: $0) }
        var readSpace: @Sendable (CleanUpHome) -> VolumeSpace? = { VolumeSpace.read($0) }
        var rules: @Sendable () -> [CleanUpRule] = { CleanUpCatalogue.rules() }
        /// Smaller things are not worth a row.
        var smallestItem: Int64 = 1_000_000
        var clock: any Clock<Duration> = ContinuousClock()
        var simulated = false

        static var app: Environment {
            #if DEBUG
            Environment(runningApps: { [:] }, appPath: { _ in nil }, readUse: { _ in FileUse(programs: [], uses: []) },
                        readSpace: { _ in nil }, simulated: true)
            #else
            Environment()
            #endif
        }

        private static func readRunningApps() -> [String: String] {
            Dictionary(NSWorkspace.shared.runningApplications.compactMap { app in
                app.bundleIdentifier.map { ($0, app.localizedName ?? $0) }
            }, uniquingKeysWith: { first, _ in first })
        }

        /// The app itself, also when the id is that of a helper inside it.
        private nonisolated static func findApp(_ bundleID: String) -> String? {
            guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return nil }
            return ProcessGrouping.outermostBundle(of: app.path(percentEncoded: false) + "/Contents")
        }
    }
}

/// Says when it is time to let the page see how far something is. The page is drawn again for every change, and four times a
/// second is enough.
nonisolated final class Pacemaker: Sendable {
    private static let interval: Duration = .milliseconds(250)
    private let last = Mutex(ContinuousClock.now)

    /// At most once per interval, whoever asks.
    func isDue() -> Bool {
        last.withLock { last in
            let now = ContinuousClock.now
            guard now - last >= Self.interval else { return false }
            last = now
            return true
        }
    }
}
