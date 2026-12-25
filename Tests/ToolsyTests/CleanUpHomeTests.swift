import Darwin
import Foundation
import System
import Testing
@testable import Toolsy

@MainActor
struct CleanUpHomeTests {
    private let test: CleanUpTestHome

    init() throws {
        test = try CleanUpTestHome()
    }

    private func refusal(of place: CleanUpPath) -> CleanUpRefusal? {
        do throws(CleanUpRefusal) {
            _ = try test.home.open(place)
            return nil
        } catch {
            return error
        }
    }

    // MARK: Which folder it may be

    /// The one thing no test and no debug run may get hold of. Nothing is done in it here: every way to it ends in a refusal.
    @Test func theRealHomeFolderIsRefusedByEveryName() throws {
        let entry = try #require(getpwuid(getuid()))
        let real = String(cString: entry.pointee.pw_dir)
        #expect(CleanUpHome(scratch: URL(filePath: real)) == nil)
        #expect(CleanUpHome(scratch: URL(filePath: real + "/", directoryHint: .isDirectory)) == nil)
        #expect(CleanUpHome(scratch: URL(filePath: real.uppercased())) == nil)
        #expect(CleanUpHome(scratch: URL(filePath: "/System/Volumes/Data" + real)) == nil)
        try test.link("me", to: real)
        #expect(CleanUpHome(scratch: URL(filePath: test.path("me"))) == nil)
    }

    @Test func foldersInTheRealHomeFolderAndThoseThatHoldItAreRefused() throws {
        let entry = try #require(getpwuid(getuid()))
        let real = String(cString: entry.pointee.pw_dir)
        for folder in [real + "/Library", real + "/Library/Caches", "/Users", "/", "/System/Volumes/Data", "/System/Volumes/Data/Users"] {
            #expect(CleanUpHome(scratch: URL(filePath: folder)) == nil, "\(folder.replacing(real, with: "~"))")
        }
        try test.link("caches", to: real + "/Library/Caches")
        #expect(CleanUpHome(scratch: URL(filePath: test.path("caches"))) == nil)
    }

    @Test func aFolderMadeForATestIsTakenUnderItsRealName() throws {
        try test.link("other name", to: test.outside)
        let home = try #require(CleanUpHome(scratch: URL(filePath: test.path("other name"))))
        #expect(home.path == test.outside)
        // The temporary folder is reached through a link itself: `/var`.
        let resolved = try #require(realpath(home.path, nil))
        defer { free(resolved) }
        #expect(home.path == String(cString: resolved))
        #expect(CleanUpHome(scratch: URL(filePath: test.path("missing"))) == nil)
    }

    @Test func aDebugRunCleansUpInItsScratchDataOrNowhere() throws {
        #expect(LaunchOptions(arguments: ["Toolsy", "--open"]).cleanUpHome == nil)
        let options = LaunchOptions(arguments: ["Toolsy", "--data-root", test.outside])
        #expect(options.cleanUpHome?.path == test.outside + "/Home")
    }

    // MARK: Places in it

    @Test func aPlaceIsMadeOfNamesAndNotOfWaysElsewhere() {
        for name in ["", ".", "..", "a/b", "/", "a\0b", "/\u{301}"] {
            #expect(CleanUpPath(names: ["Library", name]) == nil, "\(name.debugDescription)")
        }
        #expect(CleanUpPath(names: [String]()) == nil)
        let caches: CleanUpPath = "Library/Caches"
        #expect(caches.names == ["Library", "Caches"] && caches.name == "Caches" && caches.text == "Library/Caches")
        #expect(caches.appending("..") == nil)
        #expect(caches.appending("pip") == "Library/Caches/pip")
        #expect(caches.parent == "Library")
        #expect(caches.parent?.parent == nil)
    }

    @Test func aPlaceBehindASymbolicLinkIsRefused() throws {
        try test.file(test.outside + "/Caches/app/keep")
        try test.link("Library", to: test.outside)
        #expect(refusal(of: "Library") == .link)
        #expect(refusal(of: "Library/Caches") == .link)
        #expect(refusal(of: "Library/Caches/app") == .link)
    }

    @Test func whatIsNotAFolderIsRefused() throws {
        try test.file("file")
        try test.folder("Library")
        #expect(refusal(of: "file") == .notFolder)
        #expect(refusal(of: "file/below") == .notFolder)
        #expect(refusal(of: "missing") == .missing)
        #expect(refusal(of: "Library") == nil)
    }

    /// `/etc` and the like belong to root; in a home folder such a folder is what a careless `sudo` leaves behind.
    @Test func aFolderOfSomebodyElseIsRefused() throws {
        let root = try #require(CleanUpHome(scratch: URL(filePath: "/private/var")))
        #expect(throws: CleanUpRefusal.notOwned) { try root.open("db") }
    }

    @Test func aFileIsFoundUnderTheSameConditions() throws {
        try test.file("Library/Logs/old.log")
        try test.file(test.outside + "/keep")
        try test.link("Library/Logs/link.log", to: test.outside + "/keep")
        try test.link("Library/Linked", to: test.outside)
        #expect(try test.home.openParent(ofFile: "Library/Logs/old.log").info.st_size == 4096)
        #expect(throws: CleanUpRefusal.link) { try test.home.openParent(ofFile: "Library/Logs/link.log") }
        #expect(throws: CleanUpRefusal.link) { try test.home.openParent(ofFile: "Library/Linked/keep") }
        #expect(throws: CleanUpRefusal.changed) { try test.home.openParent(ofFile: "Library/Logs") }
        #expect(throws: CleanUpRefusal.missing) { try test.home.openParent(ofFile: "Library/Logs/missing") }
    }

    // MARK: Open folders

    @Test func anOpenFolderStaysTheSameWhenAnotherTakesItsPlace() throws {
        try test.file("cache/mine")
        let folder = try test.home.open("cache")
        #expect(folder.currentPath == test.path("cache"))
        try FileManager.default.moveItem(atPath: test.path("cache"), toPath: test.path("moved"))
        try test.file("cache/new")
        #expect(folder.currentPath == test.path("moved"))
        #expect(try folder.info(of: "mine").st_size == 4096)
        #expect(throws: Errno.noSuchFileOrDirectory) { try folder.info(of: "new") }
        #expect(try test.home.open("cache").identity != folder.identity)
    }

    @Test func movingNeverReplacesAnything() throws {
        try test.file("from/a", bytes: 1)
        try test.file("to/a", bytes: 2)
        let from = try test.home.open("from"), to = try test.home.open("to")
        #expect(throws: Errno.fileExists) { try from.move("a", to: to) }
        #expect(try from.info(of: "a").st_size == 1)
        #expect(try to.info(of: "a").st_size == 2)
    }
}
