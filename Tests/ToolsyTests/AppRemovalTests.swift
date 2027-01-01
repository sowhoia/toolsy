import Foundation
import Testing
@testable import Toolsy

@MainActor
struct AppRemovalTests {
    private let test: CleanUpTestHome
    private let removal: AppRemoval
    private let id = "net.example.Paint"

    init() throws {
        let test = try CleanUpTestHome()
        self.test = test
        let disk = try #require(CleanUpDisk(home: URL(filePath: test.home.path), isSimulated: true))
        removal = AppRemoval(disk: disk)
    }

    @discardableResult private func install(_ name: String = "Paint", identifier: String? = nil,
                                            groups: [String] = [], apple: Bool = false,
                                            signed: Bool = true, signingID: String? = nil) throws -> String {
        let path = "Applications/" + name + ".app"
        var info: [String: Any] = ["CFBundleIdentifier": identifier ?? id, "Groups": groups, "Apple": apple,
                                   "CFBundleShortVersionString": "2.1"]
        if signed { info["SigningIdentifier"] = signingID ?? identifier ?? id }
        let folder = try test.folder(path + "/Contents")
        try PropertyListSerialization.data(fromPropertyList: info, format: .binary, options: 0)
            .write(to: URL(filePath: folder + "/Info.plist"))
        return path
    }

    private func review() throws -> (InstalledApp, AppRemoval.Review) {
        let inventory = removal.inventory { false }
        let app = try #require(inventory.apps.first { $0.name == "Paint" })
        return (app, removal.review(app, in: inventory) { false })
    }

    @Test func launchOptionsMayStandardizeTheStandButHomeCannotBeALink() throws {
        let url = URL(filePath: test.home.path, directoryHint: .isDirectory)
        let root = url.deletingLastPathComponent().standardizedFileURL
        let home = root.appending(path: "Home", directoryHint: .isDirectory)
        #expect(CleanUpDisk(home: home, isSimulated: true)?.home.path == test.home.path)
        try test.link("Alias", to: test.outside)
        #expect(CleanUpDisk(home: home.appending(path: "Alias", directoryHint: .isDirectory), isSimulated: true) == nil)
    }

    @Test func exactNamesAndOnlyThreeNameMatches() throws {
        try install("Graphics/Paint", groups: ["group." + id])
        let places = ["Application Support", "Caches", "Preferences", "Containers", "Group Containers",
                      "Saved Application State", "HTTPStorages", "WebKit", "Logs", "LaunchAgents", "Cookies"]
        for place in places {
            let root = "Library/" + place + "/"
            switch place {
            case "Preferences", "LaunchAgents": try test.file(root + id + ".plist")
            case "Saved Application State": try test.folder(root + id + ".savedState")
            case "Cookies": try test.file(root + id + ".binarycookies")
            case "Group Containers": try test.folder(root + "group." + id)
            default: try test.file(root + id + "/cache")
            }
            try test.folder(root + "Paint")
            try test.folder(root + id + ".other")
            try test.folder(root + "other." + id)
        }
        let (app, review) = try review()
        #expect(app.version == "2.1")
        #expect(!app.unused(since: .now))
        #expect(review.items.filter { !$0.byName }.map(\.folder) == places.filter { $0 != "Group Containers" })
        #expect(Set(review.items.filter(\.byName).map(\.folder)) == ["Application Support", "Caches", "Logs"])
        #expect(review.items.contains { $0.size == 4096 })
        #expect(!review.inaccessible)
    }

    @Test func oddIdentifiersNeverSelectDataOrApps() throws {
        try test.folder("Library/Caches/Paint")
        for (index, id) in ["", ".", "..", "net", ".net.app", "net..app", "net.app.", "net.exe/../a", "x.\0a",
                            "net.*", "net. app", "a.-b", "a.b_", "net.é", "net.a\n"].enumerated() {
            #expect(!InstalledApp.validID(id))
            try install("Bad\(index)/Paint", identifier: id)
        }
        let inventory = removal.inventory { false }
        #expect(!inventory.apps.isEmpty)
        for app in inventory.apps {
            #expect(app.protected)
            #expect(removal.review(app, in: inventory) { false }.items.isEmpty)
            #expect(removal.remove(app, including: []).moves.isEmpty)
        }
    }

    @Test func appleToolsyAndOtherLocationsAreOffLimits() throws {
        try install("Maps", identifier: "CoM.Apple.Maps")
        try install("Signed", apple: true)
        try install("Toolsy", identifier: "net.example.renamed")
        try install("Renamed", identifier: "App.Toolsy")
        try install("Copy", identifier: "app.toolsy.beta")
        try test.folder("Downloads/Another.app")
        try test.folder("System/Applications/System.app")
        try test.folder("Applications/Outer.app/Contents/Helper.app")
        try test.link("Applications/Link.app", to: test.outside)
        try test.link("Applications/Utilities", to: test.path("Downloads"))
        let inventory = removal.inventory { false }
        #expect(Set(inventory.apps.map(\.name)) == ["Maps", "Signed", "Toolsy", "Renamed", "Copy", "Outer"])
        for app in inventory.apps {
            #expect(app.protected)
            #expect(removal.remove(app, including: []).moves.isEmpty)
            #expect(test.exists(app.id))
        }
    }

    @Test func evenAnApparentlyExclusiveGroupContainerIsNeverOfferedOrMoved() throws {
        let group = "ABCDE12345." + id
        try install(groups: [group])
        let shared = "Library/Group Containers/" + group
        try test.folder(shared)
        try test.folder("Library/Group Containers/group." + id)
        let (app, first) = try review()
        #expect(first.items.isEmpty)
        try install("Photo", identifier: "net.example.Photo", groups: [group])
        let (_, second) = try review()
        #expect(second.items.isEmpty)
        let stale = AppRemoval.Leftover(item: try CleanUpDisk.Item(test.path(shared)), folder: "Group Containers",
                                        byName: false, size: 0)
        let result = removal.remove(app, including: [stale])
        #expect(result.moves.count == 1)
        #expect(result.failures.count == 1)
        #expect(test.exists(shared))
    }

    @Test func missingOrMismatchedSignatureAllowsOnlyTheAppItself() throws {
        let cache = try test.file("Library/Caches/" + id)
        let prefs = try test.file("Library/Application Support/Paint/settings")
        try install(signed: false)
        let (unsigned, first) = try review()
        #expect(!unsigned.protected && first.unverified && first.items.isEmpty)
        try install(signingID: id.lowercased())
        let (different, second) = try review()
        #expect(!different.protected && second.unverified && second.items.isEmpty)
        let result = removal.remove(different, including: [])
        #expect(result.moves.map(\.original) == [different.item])
        #expect(test.exists(cache) && test.exists(prefs))
    }

    @Test func losingTheSignatureAfterReviewProtectsTheData() throws {
        try install()
        let cache = try test.file("Library/Caches/" + id)
        let (app, first) = try review()
        #expect(first.items.count == 1)
        try install(signed: false)
        let result = removal.remove(app, including: first.items)
        #expect(result.moves.map(\.original) == [app.item])
        #expect(result.failures.count == 1 && test.exists(cache))
    }

    @Test func anotherCopyKeepsBothAppsData() throws {
        try install()
        try install("Paint Beta")
        try test.folder("Library/Caches/" + id)
        let (_, result) = try review()
        #expect(result.shared && result.items.isEmpty)
    }

    @Test func aRegisteredOrRunningCopyOutsideApplicationsProtectsDataEvenAfterReview() throws {
        try install()
        let cache = try test.file("Library/Caches/" + id)
        let (app, first) = try review()
        #expect(first.items.count == 1)
        let inventory = removal.inventory { false }
        let other = URL(filePath: test.path("Downloads/Paint.app"), directoryHint: .isDirectory)
        var check = removal
        check.simulatedCopies.registered = [app.item.url, other]
        #expect(check.review(app, in: inventory) { false }.items.count == 1)
        try test.folder("Downloads/Paint.app")
        let registered = check.review(app, in: inventory) { false }
        #expect(registered.shared && registered.items.isEmpty)
        let moved = check.remove(app, including: first.items)
        #expect(moved.moves.map(\.original) == [app.item])
        #expect(moved.failures.count == 1 && test.exists(cache))
        #expect(check.disk.undo(moved.moves).restored == 1)
        check.simulatedCopies = .init(running: [app.item.url])
        #expect(check.review(app, in: inventory) { false }.items.count == 1)
        #expect(check.remove(app, including: first.items).moves.isEmpty)
        check.simulatedCopies = .init(running: [nil])
        #expect(check.review(app, in: inventory) { false }.shared)
        check.simulatedCopies = .init(running: [other])
        let running = check.review(app, in: inventory) { false }
        #expect(running.shared && running.items.isEmpty)
        let result = check.remove(app, including: first.items)
        #expect(result.moves.map(\.original) == [app.item])
        #expect(result.failures.count == 1 && test.exists(cache) && test.exists(other.path))
    }

    @Test func aMountedSearchRootCannotAuthoriseItsChildren() throws {
        let homeDevice = try test.home.open().identity.device
        for place in ["Applications", "Applications/Utilities", "Library/Caches", "Library/Application Support"] {
            let root = try test.folder(place)
            try removal.disk.checkVolume(homeDevice, at: root)
            #expect(throws: CleanUpRefusal.otherVolume) {
                try removal.disk.checkVolume(homeDevice &+ 1, at: root)
            }
        }
        #expect(throws: CleanUpRefusal.changed) {
            try removal.disk.checkVolume(homeDevice, at: "/Applications")
        }
    }

    @Test func unreviewedPathsAndLinksInsideTheAppAreRejected() throws {
        let appPath = try install()
        let other = try test.folder("Applications/Other.app/Contents")
        try test.link("Applications/Other.app/Contents/Info.plist", to: test.path(appPath + "/Contents/Info.plist"))
        let inventory = removal.inventory { false }
        let linked = try #require(inventory.apps.first { $0.name == "Other" })
        #expect(linked.protected && linked.bundleID.isEmpty)
        let unexpected = try test.file("Documents/" + id)
        let outside = try test.file(test.outside + "/" + id)
        let unrelated = try [unexpected, outside].map {
            AppRemoval.Leftover(item: try CleanUpDisk.Item($0), folder: "Caches", byName: false, size: 4096)
        }
        let (app, _) = try review()
        let result = removal.remove(app, including: unrelated)
        #expect(result.moves.count == 1 && result.failures.count == 2)
        #expect(test.exists(other) && test.exists(unexpected) && test.exists(outside))
    }

    @Test func failureToTrashTheAppLeavesAllItsDataInPlace() throws {
        let path = try install()
        let cache = try test.file("Library/Caches/" + id)
        try test.link(".Trash", to: test.outside)
        let (app, review) = try review()
        #expect(review.items.count == 1)
        let result = removal.remove(app, including: review.items)
        #expect(result.moves.isEmpty && !result.failures.isEmpty)
        #expect(test.exists(path) && test.exists(cache))
        #expect(try FileManager.default.contentsOfDirectory(atPath: test.outside).isEmpty)
    }

    @Test func linksAndSubstitutionsNeverReachTheirTargets() throws {
        try install()
        try test.folder("Library/Caches")
        try test.link("Library/Caches/" + id, to: test.outside)
        try test.link("Library/Logs", to: test.outside)
        try test.file(test.outside + "/" + id)
        try test.folder("Library/Application Support/" + id)
        let (app, result) = try review()
        #expect(result.items.map(\.folder) == ["Application Support"])
        try FileManager.default.moveItem(atPath: app.id, toPath: test.path("Elsewhere.app"))
        try install()
        #expect(removal.remove(app, including: result.items).moves.isEmpty)
        #expect(test.exists("Library/Application Support/" + id))
        #expect(test.exists(test.outside + "/" + id))
    }

    @Test func confirmationQuitRefusalAndUndo() async throws {
        let path = try install()
        try test.file("Library/Caches/" + id + "/file")
        try test.file("Library/Logs/Paint/log")
        let panel = PanelState(announce: { _ in })
        panel.show(.apps)
        panel.setVisible(true)
        var canQuit = false
        var requests = 0
        let model = AppsModel(home: URL(filePath: test.home.path), panel: panel, isSimulated: true,
                              exit: .init { _ in requests += 1; return canQuit })
        model.start()
        try await test.waitUntil("apps") { model.scanned }
        model.drop(URL(filePath: test.path(path)))
        try await test.waitUntil("related files") { model.review != nil }
        #expect(model.chosen.map(\.folder) == ["Caches"])
        model.ask()
        #expect(panel.dialog?.isDestructive == true)
        panel.dismissDialog(confirmed: false)
        #expect(requests == 0)
        model.ask()
        panel.dismissDialog(confirmed: true)
        try await test.waitUntil("refusal") { !model.trash.busy }
        #expect(requests == 1 && test.exists(path) && !model.trash.failures.isEmpty)
        canQuit = true
        model.ask()
        panel.dismissDialog(confirmed: true)
        try await test.waitUntil("trash") { !model.trash.busy && model.scanned }
        #expect(!test.exists(path) && !test.exists("Library/Caches/" + id))
        #expect(test.exists("Library/Logs/Paint/log"))
        #expect(model.trash.canUndo)
        model.undo()
        try await test.waitUntil("undo") { !model.trash.busy && model.scanned }
        #expect(test.exists(path) && test.exists("Library/Caches/" + id + "/file"))
        #expect(!model.trash.canUndo)
    }

    #if DEBUG
    @Test func theThreePartsUseOnlyTheStandInDebugBuilds() throws {
        let panel = PanelState(announce: { _ in })
        let caches = CleanUpModel(home: test.home, panel: panel)
        #expect(caches.isSimulated && !caches.isOnStartupDisk)
        let home = URL(filePath: test.home.path)
        #expect(AppsModel(home: home, panel: panel, isSimulated: false).disk == nil)
        #expect(LargeFilesModel(home: home, panel: panel, isSimulated: false).disk == nil)
    }

    @Test func simulatedInventorySortsFiltersAndRejectsOutsideDrops() async throws {
        let panel = PanelState(announce: { _ in })
        panel.show(.apps)
        panel.setVisible(true)
        let model = AppsModel(home: URL(filePath: test.home.path), panel: panel, isSimulated: true)
        #expect(model.estimate == nil)
        model.start()
        try await test.waitUntil("inventory") { !model.scanning }
        #expect(model.visible.first?.name == "Pixelmator Pro")
        #expect(model.estimate ?? 0 > 1_000_000_000)
        model.order = .name
        #expect(model.visible.first?.name == "Arc")
        model.order = .lastUse
        #expect(model.visible.first?.name == "Sketch")
        model.onlyUnused = true
        #expect(model.visible.map(\.name) == ["Sketch", "Pixelmator Pro", "Bear"])
        model.query = "sketch"
        #expect(model.visible.map(\.name) == ["Sketch"])
        model.drop(URL(filePath: test.outside + "/Sketch.app", directoryHint: .isDirectory))
        try await test.waitUntil("drop") { !model.scanning }
        #expect(model.current == nil && model.issue != nil)
    }
    #endif
}
