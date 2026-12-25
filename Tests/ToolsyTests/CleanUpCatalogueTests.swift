import AppKit
import Testing
import ToolsyShared
@testable import Toolsy

@MainActor
struct CleanUpCatalogueTests {
    private let test: CleanUpTestHome
    private static let project = "Example-ciwyhzsbctjdpwfqxnkragumoelv"
    private static let tested = "Tested-ciwyhzsbctjdpwfqxnkragumoelv"

    init() throws {
        test = try CleanUpTestHome()
    }

    private nonisolated static let apps = [
        "com.example.editor": "/Applications/Example Editor.app", "com.google.Chrome": "/Applications/Google Chrome.app",
    ]

    private func context(now: Date = .now) -> CleanUpContext {
        CleanUpContext(home: test.home, now: now) { Self.apps[$0] }
    }

    private func scanned() async throws -> CleanUpModel {
        let model = test.model { $0.appPath = { Self.apps[$0] } }
        model.scan()
        try await test.waitUntil("the scan") { model.phase == .ready }
        return model
    }

    // MARK: All of it at once

    /// One file in each part of each place that is offered.
    private static let offered = [
        ".bun/install/cache/a@1.0.0/a", ".cache/huggingface/hub/models--org--name/a", ".cache/pre-commit/db.db",
        ".cache/pre-commit/repo1a/a", ".cache/puppeteer/chrome/a", ".cache/selenium/chromedriver/a", ".cache/torch/hub/checkpoints/a",
        ".cache/uv/archive-v0/a", ".cache/whisper/a", ".cargo/git/checkouts/a", ".cargo/git/db/a", ".cargo/registry/cache/a",
        ".cargo/registry/index/a", ".cargo/registry/src/a", ".gradle/caches/a", ".gradle/wrapper/dists/a",
        ".local/share/NuGet/v3-cache/a", ".npm/_cacache/content-v2/a", ".nuget/packages/a", ".yarn/berry/cache/a",
        "Library/Caches/CocoaPods/Pods/a", "Library/Caches/Cypress/13.6.0/a", "Library/Caches/Google/Chrome/a",
        "Library/Caches/Homebrew/downloads/a", "Library/Caches/Mozilla.sccache/0/a", "Library/Caches/Yarn/v6/a",
        "Library/Caches/ccache/0/a", "Library/Caches/com.example.editor.ShipIt/a", "Library/Caches/com.example.editor/a",
        "Library/Caches/com.example.gone/a", "Library/Caches/composer/files/a", "Library/Caches/deno/dep_analysis_cache_v2",
        "Library/Caches/deno/npm/a", "Library/Caches/electron-builder/a", "Library/Caches/electron/a", "Library/Caches/go-build/0a/a",
        "Library/Caches/ms-playwright/chromium_headless_shell-1200/a", "Library/Caches/node-gyp/22.0.0/a",
        "Library/Caches/org.carthage.CarthageKit/dependencies/a", "Library/Caches/org.swift.swiftpm/repositories/a",
        "Library/Caches/pip/http-v2/a", "Library/Caches/pnpm/metadata/a", "Library/Caches/pnpm/v3/metadata-ff/a",
        "Library/Caches/pypoetry/artifacts/a", "Library/Caches/pypoetry/cache/a", "Library/Caches/some tool/a",
        "Library/Developer/CoreSimulator/Caches/dyld/a", "Library/Developer/Xcode/DerivedData/\(project)/Build/a",
        "Library/Developer/Xcode/DerivedData/ModuleCache.noindex/a",
        "Library/Developer/Xcode/iOS DeviceSupport/iPhone17,1 26.2 (23C55)/a", "Library/Developer/XcodeBuildMCP/DerivedData/a",
        "go/pkg/mod/cache/a",
    ]

    /// What lies next to it: the user's own files, settings and logins, what programs run from, what nothing makes again.
    private static let kept = [
        ".Trash/a", ".bun/bin/a", ".bun/install/cache/links/a", ".cache/huggingface/hub/.locks/a", ".cache/huggingface/token",
        ".cache/huggingface/xet/a", ".cache/pre-commit/patch1", ".cache/selenium/se-config.toml", ".cache/uv/.lock", ".cache/zig/a",
        ".cargo/bin/a", ".cargo/credentials.toml", ".cocoapods/repos/a", ".docker/a", ".gradle/gradle.properties", ".gradle/jdks/a",
        ".lmstudio/models/a", ".local/share/uv/tools/a", ".m2/repository/a", ".npm/_npx/a", ".nuget/a", ".ollama/models/a",
        ".yarn/berry/a", "Desktop/a", "Documents/a", "Downloads/a", "Library/Application Support/com.example.editor/a",
        "Library/Caches/Adobe InDesign/Version 20.0/InDesign Recovery/a", "Library/Caches/CloudKit/a", "Library/Caches/GeoServices/a",
        "Library/Caches/Google/AndroidStudio2025.1/LocalHistory/a", "Library/Caches/Homebrew/api/a",
        "Library/Caches/JetBrains/IntelliJIdea2025.1/LocalHistory/a", "Library/Caches/\(ToolsyPaths.bundleIdentifier)/a",
        "Library/Caches/ccache/ccache.conf", "Library/Caches/com.apple.dt.Xcode/a", "Library/Caches/com.docker.docker/a",
        "Library/Caches/deno/deno_history.txt", "Library/Caches/deno/location_data/a", "Library/Caches/go-build/fuzz/a",
        "Library/Caches/loose file", "Library/Caches/ms-playwright-mcp/a", "Library/Caches/ms-playwright/mcp-chrome/a",
        "Library/Caches/pnpm/dlx/a", "Library/Caches/pypoetry/virtualenvs/a", "Library/Caches/rclone/vfs/a",
        "Library/Caches/org.R-project.R/R/renv/cache/a", "Library/Developer/Xcode/DerivedData/\(tested)/Logs/Test/a",
        "Library/Containers/com.example.editor/Data/Library/Caches/a", "Library/Developer/CoreSimulator/Caches/Personalization/a",
        "Library/Developer/CoreSimulator/Devices/1/a", "Library/Developer/Xcode/Archives/a",
        "Library/Developer/Xcode/DerivedData/something/a", "Library/Developer/Xcode/UserData/a",
        "Library/Group Containers/group.com.example/a", "Library/Logs/DiagnosticReports/old.ips", "Library/Logs/Example/new.log",
        "Library/Mail/a", "Library/Messages/a", "Library/MobileDevice/Provisioning Profiles/a", "Library/Preferences/a",
        "Library/Safari/a", "Library/pnpm/store/v10/a", "Movies/a", "Music/a", "Pictures/a", "go/bin/a", "go/src/a",
    ]

    private func fillHome() throws {
        let old = Date.now.addingTimeInterval(-40 * 86_400)
        for file in Self.offered + Self.kept { try test.file(file) }
        try test.file("Library/Logs/DiagnosticReports/old.ips", changed: old)
        for log in ["Library/Logs/Example/old.log", "Library/Logs/old.log"] { try test.file(log, changed: old) }
    }

    /// The heart of the matter: with everything chosen that can be, all of that goes, and not one file beside it.
    @Test func withEverythingChosenOnlyWhatIsOfferedGoes() async throws {
        try fillHome()
        try test.file(test.outside + "/a")
        let links = ["Library/Caches/com.example.linked": test.outside, "Library/Caches/com.example.documents": "../../Documents"]
        for (link, target) in links { try test.link(link, to: target) }
        let model = try await scanned()
        for place in model.sections.flatMap(\.places) { model.setSelected(true, place) }
        #expect(model.selectedCount == model.sections.flatMap(\.places).flatMap(\.items).count)
        model.removeSelected()
        try await test.waitUntil("the removal") { !model.isBusy }
        guard case .finished(let result) = model.phase else {
            Issue.record("expected a result, got \(model.phase)")
            return
        }
        #expect(result.skipped.isEmpty)
        #expect(result.removedBytes == Int64(Self.offered.count + 2) * 4096)
        #expect(model.sections.isEmpty)
        #expect(try test.files().symmetricDifference(Self.kept + links.keys) == [])
        #expect(test.exists(test.outside + "/a"))
        // The folders stay where a program expects them, and go where nobody does.
        for folder in [".npm/_cacache", "Library/Caches/pip", "Library/Caches/com.example.editor",
                       "Library/Developer/Xcode/DerivedData", "Library/Logs/Example"] {
            #expect(test.exists(folder), "\(folder)")
        }
        #expect(!test.exists("Library/Developer/Xcode/DerivedData/\(Self.project)"))
        #expect(!test.exists("Library/Caches/Cypress/13.6.0"))
    }

    /// Only what comes back by itself in ordinary work. The build products and Xcode's caches are fresh here.
    @Test func whatIsChosenBeforehand() async throws {
        try fillHome()
        let model = try await scanned()
        let chosen = Set(model.selection.map(\.path.text))
        #expect(chosen == [
            ".bun/install/cache", ".cache/uv", ".cargo/git", ".cargo/registry", ".gradle/caches", ".gradle/wrapper/dists",
            ".local/share/NuGet/v3-cache", ".npm/_cacache", "Library/Caches/CocoaPods", "Library/Caches/Homebrew/downloads",
            "Library/Caches/Yarn", "Library/Caches/com.example.editor", "Library/Caches/composer", "Library/Caches/deno",
            "Library/Caches/electron", "Library/Caches/electron-builder", "Library/Caches/go-build", "Library/Caches/node-gyp",
            "Library/Caches/org.carthage.CarthageKit", "Library/Caches/org.swift.swiftpm", "Library/Caches/pip",
            "Library/Caches/pnpm", "Library/Caches/pnpm/v3", "Library/Caches/pypoetry", "go/pkg/mod",
        ])
    }

    @Test func noPlaceIsOfferedTwice() async throws {
        try fillHome()
        let places = try await scanned().sections.flatMap(\.places)
        #expect(Set(places.map(\.id)).count == places.count)
        let ofApps = places.filter { ["apps", "other-caches"].contains($0.id) }.flatMap(\.items).map(\.id.path)
        let ofOthers = places.filter { !["apps", "other-caches"].contains($0.id) }.flatMap(\.items).map(\.id.path)
        #expect(Set(ofApps).count == ofApps.count)
        for path in ofApps {
            #expect(!ofOthers.contains { $0.names.starts(with: path.names) || path.names.starts(with: $0.names) }, "\(path.text)")
        }
    }

    @Test func everyPlaceSaysWhatItCosts() {
        let rules = CleanUpCatalogue.rules()
        #expect(Set(rules.map(\.id)).count == rules.count)
        for rule in rules {
            #expect(!rule.title.isEmpty && rule.cost.hasSuffix("."), "\(rule.id)")
        }
        // Hours of downloads, what the user has to fetch, and what nobody makes again.
        for rule in rules where [.models, .logs].contains(rule.section) {
            #expect(rule.preselection == .never, "\(rule.id)")
        }
    }

    // MARK: Links

    @Test func aPlaceBehindALinkIsNotOffered() async throws {
        for file in ["Projects/\(Self.project)/Build/a", "Projects/ModuleCache.noindex/a", "npm/_cacache/a", "pip/a"] {
            try test.file(test.outside + "/" + file)
        }
        try test.folder("Library/Developer/Xcode")
        try test.folder("Library/Caches")
        try test.link("Library/Developer/Xcode/DerivedData", to: test.outside + "/Projects")
        try test.link(".npm", to: test.outside + "/npm")
        try test.link("Library/Caches/pip", to: test.outside + "/pip")
        let model = try await scanned()
        #expect(model.sections.isEmpty)
        #expect(!model.isIncomplete)
    }

    @Test func aCachesFolderThatIsALinkIsNotLookedInto() async throws {
        try test.file(test.outside + "/some tool/a")
        try test.file(test.outside + "/pip/a")
        try test.folder("Library")
        try test.link("Library/Caches", to: test.outside)
        #expect(try await scanned().sections.isEmpty)
    }

    // MARK: Caches of apps

    @Test func aFolderBelongsToTheAppWhoseIdItHas() {
        func owner(_ folder: String) -> AppCaches.Owner? {
            AppCaches.owner(of: folder) { Self.apps[$0] }
        }
        let editor = CleanUpApp(bundleID: "com.example.editor", path: "/Applications/Example Editor.app")
        #expect(owner("com.example.editor") == AppCaches.Owner(app: editor))
        #expect(owner("com.example.editor.ShipIt") == AppCaches.Owner(app: editor, isUpdate: true))
        #expect(owner("com.example.gone") == AppCaches.Owner(app: CleanUpApp(bundleID: "com.example.gone")))
        #expect(owner("some tool") == AppCaches.Owner())
        // Apple's, whatever they are called; those of the catalogue; those that hold more than caches. In any letter case.
        for folder in ["com.apple.Safari", "com.apple", "COM.APPLE.dt.Xcode", "CloudKit", "PassKit", "FamilyCircle", "familycircled",
                       "askpermissiond", "pip", "Homebrew", "pypoetry", "JetBrains", "IntelliJIdea2019.3", "AndroidStudio4.0",
                       "Google", "BraveSoftware", "Zen", "zen", "jetbrains", "Yarn", "yarn", "org.carthage.CarthageKit",
                       "ms-playwright-mcp", "rclone", "com.docker.docker", "Docker Desktop",
                       ToolsyPaths.bundleIdentifier, ToolsyPaths.bundleIdentifier + ".helper"] {
            #expect(owner(folder) == nil, "\(folder)")
        }
    }

    /// The way the installed app looks for them, off the main actor as well.
    @Test func whereAnAppIsInstalledIsAskedOfTheSystem() async {
        let appPath = CleanUpModel.Environment().appPath
        let paths = await CleanUpWorker().run { _ in ["com.apple.finder", "com.example.no-such-app"].map(appPath) }
        #expect(paths == ["/System/Library/CoreServices/Finder.app", nil])
        let running = CleanUpModel.Environment().runningApps()
        for app in NSWorkspace.shared.runningApplications where app.bundleIdentifier == "com.apple.finder" {
            #expect(running["com.apple.finder"] == app.localizedName)
        }
    }

    @Test func anAppGoesByItsNameAndAnUnknownFolderByItsOwn() async throws {
        for folder in ["com.example.editor", "com.example.gone", "some tool", "Google/Chrome"] {
            try test.file("Library/Caches/\(folder)/a")
        }
        let places = try await scanned().sections.flatMap(\.places)
        let apps = try #require(places.first { $0.id == "apps" }).items
        let others = try #require(places.first { $0.id == "other-caches" }).items
        #expect(Set(apps.map(\.title)) == ["Example Editor", "Google Chrome"])
        #expect(apps.first { $0.isPreselected }?.detail == "com.example.editor")
        #expect(apps.allSatisfy { $0.appPath != nil })
        #expect(Set(others.map(\.title)) == ["com.example.gone", "some tool"])
        #expect(others.allSatisfy { !$0.isPreselected && $0.appPath == nil })
    }

    @Test func theLogsOfAppleStay() {
        for name in ["DiagnosticReports", "CoreSimulator", "DiskUtility.log", "fsck_hfs.log", "com.apple.example"] {
            #expect(AppleNames.contains(name), "\(name)")
        }
        for name in ["Homebrew", "Example", "example.log", "comapple"] {
            #expect(!AppleNames.contains(name), "\(name)")
        }
    }

    // MARK: Projects

    /// Notes about a project as Xcode leaves them in its build products.
    private func info(_ workspace: String, lastUsed: Date? = nil) throws -> XcodeCaches.ProjectInfo {
        var list: [String: Any] = ["WorkspacePath": workspace]
        list["LastAccessedDate"] = lastUsed
        return try #require(XcodeCaches.ProjectInfo(PropertyListSerialization.data(fromPropertyList: list, format: .xml, options: 0)))
    }

    private func project(_ folder: String, _ info: XcodeCaches.ProjectInfo? = nil, exists: Bool? = true) -> CleanUpCandidate? {
        XcodeCaches.project(folder, info: info, at: "Library/Developer/Xcode/DerivedData/folder", in: context()) { _ in exists }
    }

    @Test func theNameOfAProjectIsTakenFromItsFolder() {
        #expect(XcodeCaches.projectName(of: Self.project) == "Example")
        #expect(XcodeCaches.projectName(of: "My-App 2-ciwyhzsbctjdpwfqxnkragumoelv") == "My-App 2")
        for folder in ["ModuleCache.noindex", "Example", "Example-ciwyhzsbctjdpwfqxnkragumoel",
                       "Example-CIWYHZSBCTJDPWFQXNKRAGUMOELV", "-ciwyhzsbctjdpwfqxnkragumoelv"] {
            #expect(XcodeCaches.projectName(of: folder) == nil, "\(folder)")
            #expect(project(folder) == nil, "\(folder)")
        }
    }

    @Test func aProjectThatIsGoneCostsNothing() throws {
        let here = try #require(project(Self.project, info(test.path("Projects/Example.xcodeproj"))))
        #expect(here.title == "Example" && here.detail == "~/Projects/Example.xcodeproj")
        #expect(here.preselection == nil && here.cost == nil && here.removesFolder)
        let gone = try #require(project(Self.project, info("/Volumes/Work/Example"), exists: false))
        #expect(gone.detail == "/Volumes/Work/Example")
        #expect(gone.preselection == .always && gone.cost != nil)
        // The results of its tests are no use without it, but nothing makes those of the other again.
        #expect(gone.contents.includes("Logs") && !here.contents.includes("Logs") && here.contents.includes("Build"))
        // On a disk that is not connected: nobody knows.
        #expect(try project(Self.project, info("/Volumes/Work/Example"), exists: nil)?.preselection == nil)
        // A name of the user's choice is a project's when Xcode has left word in it.
        #expect(try project("build", info("/Example"))?.title == "build")
    }

    @Test func buildProductsAreChosenWhenNobodyHasUsedThemForTwoWeeks() throws {
        let now = Date.now
        func isChosen(used: Double?, changed: Double?) -> Bool {
            func date(_ daysAgo: Double) -> Date { now.addingTimeInterval(-daysAgo * 86_400) }
            let activity = CleanUpActivity(used: used.map(date), changed: changed.map(date))
            return XcodeCaches.projects.preselection.applies(lastActive: activity?.date, now: now)
        }
        #expect(isChosen(used: 14, changed: 20))
        #expect(!isChosen(used: 13, changed: 20))
        // Builds from the command line leave no word with Xcode.
        #expect(!isChosen(used: 20, changed: 1))
        #expect(isChosen(used: nil, changed: 15))
        #expect(!isChosen(used: nil, changed: nil))
    }

    @Test func notesAboutAProjectAreReadFromARealFileOnly() async throws {
        let folder = "Library/Developer/Xcode/DerivedData/\(Self.project)"
        try test.file(folder + "/a")
        try PropertyListSerialization.data(fromPropertyList: ["WorkspacePath": test.path("Gone")], format: .xml, options: 0)
            .write(to: URL(filePath: test.path(folder + "/info.plist")))
        #expect(XcodeCaches.projects.find(context()).map(\.detail) == ["~/Gone"])
        try FileManager.default.moveItem(atPath: test.path(folder + "/info.plist"), toPath: test.outside + "/info.plist")
        try test.link(folder + "/info.plist", to: test.outside + "/info.plist")
        #expect(XcodeCaches.projects.find(context()).map(\.detail) == [nil])
        #expect(XcodeCaches.ProjectInfo(Data("no list".utf8)) == nil)
    }

    @Test func aProjectOnADiskThatIsNotConnectedMayStillExist() throws {
        let volumes = MountedVolumes(volumes: [
            .init(path: "/", isLocal: true), .init(path: "/Volumes/Work", isLocal: true),
            .init(path: "/Volumes/Server", isLocal: false),
        ])
        #expect(volumes.isReachable("/Users/somebody/Project"))
        #expect(volumes.isReachable("/Volumes/Work/Project"))
        #expect(!volumes.isReachable("/Volumes/Workshop/Project"))
        #expect(!volumes.isReachable("/Volumes/Server/Project"))
        #expect(volumes.hasFile(at: "/Volumes/Workshop/Project") == nil)
        let file = try test.file("Project")
        let mounted = MountedVolumes.read()
        #expect(mounted.hasFile(at: file) == true)
        #expect(mounted.hasFile(at: test.path("Gone")) == false)
        #expect(mounted.hasFile(at: file + "/below") == false)
    }
}
