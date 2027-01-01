import Foundation
import ToolsyShared

/// What apps keep in `Library/Caches`, one folder each. The system calls it a place for what can be made again, and most
/// programs keep to that; those known not to are left out.
nonisolated enum AppCaches {
    private static let caches: CleanUpPath = "Library/Caches"

    /// Folders that belong to an installed app. Chosen beforehand when the folder has the app's own bundle id for a name,
    /// so that there is no doubt whose it is.
    static var apps: CleanUpRule {
        CleanUpRule(id: "apps", section: .apps, title: String(localized: "Caches of apps"),
                    cost: String(localized: "The app fills its cache again, and may start slower the first time."),
                    preselection: .always) { context in
            candidates(in: context).filter { $0.app?.path != nil }
        }
    }

    /// Folders nobody can be named for. The user has to decide, and gets them under their own names.
    static var others: CleanUpRule {
        CleanUpRule(id: "other-caches", section: .apps, title: String(localized: "Other caches"),
                    cost: String(localized: "Toolsy doesn’t know which program made these files. Have a look inside before you remove them."),
                    preselection: .never) { context in
            candidates(in: context).filter { $0.app?.path == nil }
        }
    }

    private static func candidates(in context: CleanUpContext) -> [CleanUpCandidate] {
        let browsers = browserCaches.map { path, id in
            let app = CleanUpApp(bundleID: id, path: context.appPath(id))
            return CleanUpCandidate(path: path, title: path.name, preselection: .never, app: app)
        }
        return browsers + context.names(in: caches).compactMap { folder in
            guard let path = caches.appending(folder),
                  let owner = owner(of: folder, simulated: context.simulated, appPath: context.appPath) else { return nil }
            var candidate = CleanUpCandidate(path: path, title: folder, app: owner.app)
            if owner.app?.path != nil {
                candidate.detail = folder
                if owner.isUpdate {
                    candidate.cost = String(localized: "An update the app has downloaded. If it isn’t installed yet, it is downloaded again.")
                    candidate.preselection = .never
                }
            }
            return candidate
        }
    }

    struct Owner: Equatable {
        /// Nil when the folder's name says nothing about an app.
        var app: CleanUpApp?
        /// Holds a downloaded update of the app instead of its cache.
        var isUpdate = false
    }

    /// Whose a folder of `Library/Caches` is. Nil when it is not offered here: Apple's, one the catalogue deals with, one
    /// with more in it than caches.
    static func owner(of folder: String, simulated: Bool = false, appPath: (String) -> String?) -> Owner? {
        guard !isLeftOut(folder), !AppleNames.contains(folder, simulated: simulated) else { return nil }
        // Squirrel, the updater of most Electron apps, adds this to the app's bundle id.
        let update = ".ShipIt"
        let id = folder.hasSuffix(update) ? String(folder.dropLast(update.count)) : folder
        guard id.contains("."), !id.hasPrefix(".") else { return Owner() }
        return Owner(app: CleanUpApp(bundleID: id, path: appPath(id)), isUpdate: folder.hasSuffix(update))
    }

    /// Letter case does not matter: to most disks `Zen` and `zen` are the same folder.
    static func isLeftOut(_ folder: String) -> Bool {
        let name = folder.lowercased()
        return leftOut.contains(name) || name.contains("docker") || name.hasPrefix(ToolsyPaths.bundleIdentifier.lowercased())
            || browserCaches.contains { $0.path.names[2].lowercased() == name }
            || oldIDEs.contains(where: name.hasPrefix)
    }

    /// Before 2020, each JetBrains IDE (Android Studio is one) had a folder of its own, with its Local History. In small
    /// letters, as are the names below.
    private static let oldIDEs = [
        "androidstudio", "appcode", "clion", "datagrip", "goland", "ideai", "intellijidea", "phpstorm", "pycharm", "rider",
        "rubymine", "webstorm",
    ]

    private static let leftOut: Set<String> = [
        // Places of the catalogue with rules of their own.
        "ccache", "cocoapods", "composer", "cypress", "deno", "electron", "electron-builder", "go-build", "homebrew",
        "mozilla.sccache", "ms-playwright", "node-gyp", "org.carthage.carthagekit", "org.swift.swiftpm", "pip", "pnpm", "yarn",
        // What projects run from: virtual environments, and the packages that renv links into the projects of R.
        "org.r-project.r", "pypoetry",
        // Local History: every change to a file, the only way back to a version that was never committed.
        "jetbrains",
        // Profiles of browsers that somebody is signed in with.
        "ms-playwright-mcp",
        // Documents that were not saved when InDesign quit.
        "adobe incopy", "adobe indesign",
        // Files still to be uploaded.
        "rclone",
        // Crash reports still to be sent: small, and nothing makes them again.
        "chrome_crashpad_handler", "com.breakpad.crash_report_sender", "com.crashlytics.data",
        "com.plausiblelabs.crashreporter.data", "io.sentry", "kscrash", "kscrashreports", "sentrycrash",
    ]

    /// Browsers name the folder after themselves or their maker. Of `Google` only these are looked at: Android Studio's
    /// Local History is in there too.
    private static let browserCaches: [(path: CleanUpPath, bundleID: String)] = [
        ("Library/Caches/BraveSoftware/Brave-Browser", "com.brave.Browser"),
        ("Library/Caches/Chromium", "org.chromium.Chromium"),
        ("Library/Caches/Firefox", "org.mozilla.firefox"),
        ("Library/Caches/Google/Chrome", "com.google.Chrome"),
        ("Library/Caches/Google/Chrome Beta", "com.google.Chrome.beta"),
        ("Library/Caches/Google/Chrome Canary", "com.google.Chrome.canary"),
        ("Library/Caches/Microsoft Edge", "com.microsoft.edgemac"),
        ("Library/Caches/Thunderbird", "org.mozilla.thunderbird"),
        ("Library/Caches/Vivaldi", "com.vivaldi.Vivaldi"),
        ("Library/Caches/zen", "app.zen-browser.zen"),
    ]
}

/// Log files that nobody has written to for a month.
nonisolated enum OldLogs {
    static let age = 30

    static var rule: CleanUpRule {
        CleanUpRule(id: "logs", section: .logs, title: String(localized: "Logs older than 30 days"),
                    cost: String(localized: "Gone for good. They only help to look into past problems."),
                    preselection: .never) { context in
            let logs: CleanUpPath = "Library/Logs"
            let contents = CleanUpContents.files(unchangedSince: context.now.addingTimeInterval(-Double(age) * 86_400))
            func candidate(_ name: String, isFile: Bool) -> CleanUpCandidate? {
                guard !AppleNames.contains(name, simulated: context.simulated), let path = logs.appending(name) else { return nil }
                return CleanUpCandidate(path: path, title: name, contents: contents, isFile: isFile)
            }
            return context.names(in: logs).compactMap { candidate($0, isFile: false) }
                + context.names(in: logs, of: .file).compactMap { candidate($0, isFile: true) }
        }
    }
}

/// What macOS and Apple's programs call their folders in `Library/Caches` and `Library/Logs`. By no means all of them begin
/// with `com.apple`.
nonisolated enum AppleNames {
    static func contains(_ name: String, simulated: Bool = false) -> Bool {
        // `DiscRecording.log` is DiscRecording's.
        let stem = stem(of: name), lowercased = name.lowercased()
        return lowercased == "com.apple" || lowercased.hasPrefix("com.apple.") || known.contains(stem.lowercased())
            || !simulated && isPartOfMacOS(stem)
    }

    /// Those that `isPartOfMacOS` does not find, in small letters.
    private static let known: Set<String> = [
        "amsdatamigratortool", "animoji", "assistant", "baseband", "bionic", "coresimulator", "crashreporter", "diagnosticreports",
        "diskutility", "metadata", "photossearch", "privacypreservingmeasurement", "swift-frontend", "sync", "temporaryitems",
        "ubiquity",
    ]

    /// Many are called after the framework or the background program that fills them: CloudKit, GeoServices, familycircled.
    /// One of somebody else's that happens to have such a name is not offered either.
    private static func isPartOfMacOS(_ name: String) -> Bool {
        guard !name.isEmpty, !name.contains("/") else { return false }
        let places = [
            "/System/Library/Frameworks/\(name).framework", "/System/Library/PrivateFrameworks/\(name).framework",
            "/System/Library/LaunchAgents/com.apple.\(name).plist", "/System/Library/LaunchDaemons/com.apple.\(name).plist",
            "/System/Library/CoreServices/\(name).app", "/System/Applications/\(name).app",
            "/usr/libexec/\(name)", "/usr/sbin/\(name)", "/sbin/\(name)",
        ]
        return places.contains { access($0, F_OK) == 0 }
    }

    /// The name without its extension.
    private static func stem(of name: String) -> String {
        name.lastIndex(of: ".").map { $0 == name.startIndex ? name : String(name[..<$0]) } ?? name
    }
}
