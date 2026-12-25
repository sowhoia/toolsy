import Darwin
import Foundation
import Testing
@testable import Toolsy

@MainActor
struct CleanUpSizeTests {
    private let test: CleanUpTestHome
    private static let megabyte = 1 << 20

    init() throws {
        test = try CleanUpTestHome()
    }

    private func look(_ contents: CleanUpContents = .everything, now: Date = .now) throws -> CleanUpFinding {
        try test.look(CleanUpCandidate(path: "cache", title: "", contents: contents), now: now)
    }

    private func clone(_ source: String, as copy: String) throws {
        try #require(clonefile(source, copy.hasPrefix("/") ? copy : test.path(copy), 0) == 0)
    }

    /// Writes over the beginning of a file.
    private func overwrite(_ place: String, bytes: Int) throws {
        let file = try #require(FileHandle(forUpdatingAtPath: test.path(place)))
        try file.write(contentsOf: Data(repeating: 2, count: bytes))
        try file.close()
    }

    // MARK: What deleting frees

    @Test func countsTheBlocksOfFilesAtAnyDepth() throws {
        try test.file("cache/a", bytes: Self.megabyte)
        try test.file("cache/b/c/d", bytes: 100)
        let found = try look()
        #expect(try found.bytes == test.allocated("cache/a") + test.allocated("cache/b/c/d"))
        #expect(found.bytes >= Int64(Self.megabyte))
        #expect(!found.isAtLeast)
        #expect(found.path == test.path("cache"))
    }

    @Test func aSparseFileCountsWithTheBlocksItHas() throws {
        let path = try test.file("cache/sparse", bytes: 0)
        let file = try #require(FileHandle(forWritingAtPath: path))
        try file.truncate(atOffset: 4 << 30)
        try file.write(contentsOf: Data(repeating: 1, count: 4096))
        try file.close()
        let bytes = try look().bytes
        #expect(bytes > 0 && bytes < Int64(Self.megabyte))
    }

    @Test func aFileWithTwoNamesCountsOnce() throws {
        let path = try test.file("cache/a", bytes: Self.megabyte)
        try test.folder("cache/b")
        try #require(link(path, test.path("cache/b/same")) == 0)
        #expect(try look().bytes == test.allocated("cache/a"))
    }

    @Test func aFileWithANameElsewhereFreesNothing() throws {
        let path = try test.file("cache/a", bytes: Self.megabyte)
        try #require(link(path, test.outside + "/same") == 0)
        try test.file("cache/b")
        #expect(try look().bytes == test.allocated("cache/b"))
    }

    @Test func clonesThatAllGoCountOnce() throws {
        let path = try test.file("cache/a", bytes: Self.megabyte)
        try clone(path, as: "cache/b")
        try clone(path, as: "cache/c")
        #expect(try look().bytes == test.allocated("cache/a"))
    }

    @Test func aCloneWhoseOriginalStaysFreesNothing() throws {
        let path = try test.file(test.outside + "/original", bytes: Self.megabyte)
        try test.file("cache/b")
        try clone(path, as: "cache/copy")
        #expect(try look().bytes == test.allocated("cache/b"))
    }

    /// Package managers clone out of their cache, so it is the original that lies in it.
    @Test func anOriginalWhoseCloneStaysFreesNothing() throws {
        let path = try test.file("cache/original", bytes: Self.megabyte)
        try clone(path, as: test.outside + "/copy")
        #expect(try look().bytes == 0)
    }

    @Test func aCloneThatWasChangedFreesItsOwnBlocks() throws {
        let path = try test.file(test.outside + "/original", bytes: Self.megabyte)
        try test.folder("cache")
        try clone(path, as: "cache/copy")
        try overwrite("cache/copy", bytes: 256 << 10)
        let bytes = try look().bytes
        #expect(bytes >= 256 << 10 && bytes < 512 << 10)
    }

    // MARK: Where it does not go

    @Test func whatALinkPointsToIsNotCounted() throws {
        try test.file(test.outside + "/big", bytes: Self.megabyte)
        try test.file("cache/a")
        try test.link("cache/file", to: test.outside + "/big")
        try test.link("cache/folder", to: test.outside)
        let found = try look()
        #expect(found.bytes < Int64(Self.megabyte / 2))
        #expect(!found.isAtLeast)
    }

    @Test func onlyThePartThatGoesIsCounted() throws {
        try test.file("cache/go/a", bytes: Self.megabyte)
        try test.file("cache/keep/a", bytes: Self.megabyte)
        #expect(try look(.only(["go"])).bytes == test.allocated("cache/go/a"))
        #expect(try look(.all(except: ["keep"])).bytes == test.allocated("cache/go/a"))
        // Deeper down the names mean nothing.
        try test.file("cache/go/keep", bytes: Self.megabyte)
        #expect(try look(.all(except: ["keep"])).bytes == 2 * test.allocated("cache/go/a"))
    }

    @Test func itSaysWhenThereMayBeMore() throws {
        try test.file("cache/open/a")
        try test.file("cache/closed/b", bytes: Self.megabyte)
        chmod(test.path("cache/closed"), 0)
        let found = try look()
        #expect(found.isAtLeast)
        #expect(try found.bytes == test.allocated("cache/open/a"))
    }

    /// A folder that a buggy program has nested into itself again and again. It costs neither the stack nor all of the
    /// files an app may have open.
    @Test func aBottomlessFolderEnds() throws {
        let deep = "cache/" + Array(repeating: "d", count: CleanUpSurvey.deepest + 20).joined(separator: "/")
        try test.file("cache/a")
        try test.file(deep + "/b")
        let found = try look()
        #expect(found.isAtLeast)
        #expect(try found.bytes == test.allocated("cache/a"))
    }

    @Test func aLookNobodyWaitsForHasNoAnswer() throws {
        try test.file("cache/a")
        #expect(try CleanUpSurvey.look(at: CleanUpCandidate(path: "cache", title: ""), in: test.home, now: .now) { true } == nil)
    }

    // MARK: When it was changed

    @Test func theNewestChangeCountsUnlessItIsInTheFuture() throws {
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let newest = now.addingTimeInterval(-86_400)
        try test.file("cache/old", changed: now.addingTimeInterval(-9 * 86_400))
        try test.file("cache/new", changed: newest)
        try test.file("cache/odd", changed: now.addingTimeInterval(86_400))
        #expect(try look(now: now).changed == newest)
        // Folders count too: a file that is gone has changed its folder.
        try test.file("cache/folder/old", changed: now.addingTimeInterval(-9 * 86_400))
        let change = now.addingTimeInterval(-3600)
        try FileManager.default.setAttributes([.modificationDate: change], ofItemAtPath: test.path("cache/folder"))
        #expect(try look(now: now).changed == change)
    }

    @Test func ofLogsOnlyTheOldFilesCount() throws {
        let limit = Date(timeIntervalSince1970: 1_700_000_000)
        try test.file("cache/old.log", changed: limit.addingTimeInterval(-1))
        try test.file("cache/deeper/older.log", changed: limit.addingTimeInterval(-86_400))
        try test.file("cache/new.log", bytes: Self.megabyte, changed: limit)
        let found = try look(.files(unchangedSince: limit))
        #expect(try found.bytes == test.allocated("cache/old.log") + test.allocated("cache/deeper/older.log"))
        #expect(found.changed == limit.addingTimeInterval(-1))
    }

    @Test func aSingleFileIsLookedAtWithoutItsFolder() throws {
        let limit = Date(timeIntervalSince1970: 1_700_000_000)
        try test.file("logs/old.log", bytes: Self.megabyte, changed: limit.addingTimeInterval(-1))
        try test.file("logs/new.log", changed: limit)
        func candidate(_ path: CleanUpPath) -> CleanUpCandidate {
            CleanUpCandidate(path: path, title: "", contents: .files(unchangedSince: limit), isFile: true)
        }
        let found = try test.look(candidate("logs/old.log"))
        #expect(try found.bytes == test.allocated("logs/old.log"))
        #expect(found.path == test.path("logs/old.log"))
        #expect(throws: CleanUpRefusal.changed) { try test.look(candidate("logs/new.log")) }
    }

    // MARK: The sum

    @Test func hardLinksCountWhenTheLastOneIsSeen() {
        var freed = FreedSpace()
        let file = FileBlocks(links: 3, allocated: 100)
        freed.add(file, inode: 7)
        freed.add(file, inode: 7)
        #expect(freed.bytes == 0)
        freed.add(FileBlocks(allocated: 5), inode: 8)
        #expect(freed.bytes == 5)
        freed.add(file, inode: 7)
        #expect(freed.bytes == 105)
    }

    @Test func clonesCountWhenTheWholeFamilyIsSeen() {
        var freed = FreedSpace()
        let clone = FileBlocks(allocated: 100, mayShare: true, unshared: 0, family: 1, familySize: 2)
        freed.add(clone, inode: 1)
        #expect(freed.bytes == 0)
        // Of another family, and one that shares only a part.
        freed.add(FileBlocks(allocated: 100, mayShare: true, unshared: 0, family: 2, familySize: 2), inode: 2)
        freed.add(FileBlocks(allocated: 100, mayShare: true, unshared: 30), inode: 3)
        #expect(freed.bytes == 30)
        freed.add(clone, inode: 4)
        #expect(freed.bytes == 130)
    }

    /// Other file systems than APFS say nothing about sharing.
    @Test func withoutWordOfSharingAllBlocksCount() {
        var freed = FreedSpace()
        freed.add(FileBlocks(allocated: 100, mayShare: true), inode: 1)
        freed.add(FileBlocks(allocated: 10), inode: 2)
        #expect(freed.bytes == 110)
    }
}
