import Darwin
import Foundation
import Testing
@testable import Toolsy

@MainActor
struct LargeFilesTests {
    private let test: CleanUpTestHome
    private let scan: LargeFileScan

    init() throws {
        let test = try CleanUpTestHome()
        self.test = test
        scan = LargeFileScan(disk: try #require(CleanUpDisk(home: URL(filePath: test.home.path), isSimulated: true)))
    }

    /// Sparse scratch files also exercise the path the debug stand takes, without allocating gigabytes per test.
    @discardableResult private func large(_ path: String, mb: UInt64 = 125) throws -> String {
        let file = try test.file(path, bytes: 0)
        let handle = try FileHandle(forWritingTo: URL(filePath: file))
        try handle.truncate(atOffset: mb * 1_000_000)
        try handle.close()
        return file
    }

    @Test func spotlightCandidatesHaveToBeLocalUserFiles() throws {
        for path in ["Library/Projects/x.mp4", "library/audio.wav", "Some.photoslibrary/x.mp4", "Pack.bundle/font.otf",
                     "Temp.app/Contents/MacOS/x", "Stuff.pages/preview.png", "Toolsy/Data/x", "Mods/any/x", "Project/lib/x",
                     "Downloads/Sample.toolsymod/payload", ".Trash/Old.mp4", ".hidden/file.mov"] {
            let path = try large(path)
            try test.file("Project/mod.json")
            #expect(try scan.file(path) == nil)
        }
        let outside = try large(test.outside + "/private.zip")
        #expect(try scan.file(outside) == nil)
        #expect(try scan.file(test.path("../Outside/private.zip")) == nil)
        #expect(try scan.file(test.path("a/../../Outside/private.zip")) == nil)
        let limit = try large("Downloads/limit.zip", mb: 50)
        #expect(try scan.file(limit) == nil)
        let normal = try large("Downloads/new.zip", mb: 51)
        #expect(try scan.file(normal)?.kind == .archives)
        try FileManager.default.linkItem(atPath: normal, toPath: test.path("Downloads/link.zip"))
        #expect(try scan.file(normal) == nil)
    }

    @Test func spotlightWaitEndsOnCompletionCancellationOrTimeout() throws {
        try LargeFileScan.waitForSpotlight(until: .now, isCancelled: { false }) { true }
        #expect(throws: CancellationError.self) {
            try LargeFileScan.waitForSpotlight(until: .now + .seconds(1), isCancelled: { true }) { false }
        }
        #expect(throws: LargeFileScan.SearchError.timedOut) {
            try LargeFileScan.waitForSpotlight(until: .now, isCancelled: { false }) { false }
        }
    }

    @Test func linksAreNeverCandidatesOrFollowedDuringTheMove() throws {
        let outside = try large(test.outside + "/x.mov")
        let original = try large("Movies/x.mov")
        let file = try #require(try scan.file(original))
        try FileManager.default.moveItem(atPath: test.path("Movies"), toPath: test.path("Original"))
        try test.link("Movies", to: test.outside)
        try test.link("symlink.mov", to: outside)
        let found = try scan.scan { false }
        #expect(found.files.map(\.id) == [test.path("Original/x.mov")])
        let report = scan.remove([file])
        #expect(report.moves.isEmpty && report.failures == [file.path])
        #expect(test.exists(outside))
    }

    @Test func selectionCannotOutliveItsFilterAndOnlyConfirmedFilesMove() async throws {
        let old = try large("Movies/Old.mov", mb: 600)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1)], ofItemAtPath: old)
        try large("Movies/New.mp4", mb: 1350)
        try large("Downloads/Small.zip", mb: 100)
        try large("Documents/Notes.pdf")
        try large("Downloads/Audio.pkg")
        try large("Downloads/Interview.wav")
        let panel = PanelState(announce: { _ in })
        panel.show(.largeFiles)
        panel.setVisible(true)
        let model = LargeFilesModel(home: URL(filePath: test.home.path), panel: panel, isSimulated: true)
        #expect(model.estimate == nil)
        model.start()
        try await test.waitUntil("files") { !model.scanning }
        #expect(model.groups.map(\.kind) == [.video, .installers, .documents, .other])
        #expect(model.visible.first?.name == "New.mp4")
        model.order = .age
        #expect(model.visible.first?.id == old)
        model.limit = .fifty
        #expect(model.visible.count == 6)
        model.chooseAll(true)
        model.limit = .fiveHundred
        #expect(model.selection.count == 2)
        model.kind = .video
        model.query = "old"
        #expect(model.selection == [old])
        model.query = ""
        model.limit = .billion
        #expect(model.selection.isEmpty && model.visible.count == 1)
        model.kind = nil
        model.limit = .hundred
        model.chooseAll(true)
        model.kind = .video
        #expect(model.selection.count == 2)
        model.ask()
        #expect(panel.dialog?.details.count == 2)
        panel.dismissDialog(confirmed: false)
        #expect(test.exists(old))
        model.ask()
        panel.dismissDialog(confirmed: true)
        try await test.waitUntil("trash") { !model.trash.busy }
        #expect(!test.exists(old) && !test.exists("Movies/New.mp4"))
        #expect(test.exists("Downloads/Audio.pkg") && model.visible.isEmpty)
        model.undo()
        try await test.waitUntil("restore") { !model.trash.busy && !model.scanning }
        #expect(test.exists(old) && test.exists("Movies/New.mp4"))
    }

    @Test func undoNeverReplacesExistingFilesOrUsesAReplacementFromTrash() throws {
        let path = try large("Documents/One.pdf")
        let file = try #require(try scan.file(path))
        let batch = scan.remove([file])
        let destination = try #require(batch.moves.first?.destination)
        try test.file(path)
        let collision = scan.disk.undo(batch.moves)
        #expect(collision.failures.count == 1 && collision.moves.count == 1)
        #expect(test.exists(destination.path))
        try FileManager.default.moveItem(atPath: destination.path, toPath: test.path("Moved.pdf"))
        try test.file(destination.path)
        try FileManager.default.moveItem(atPath: path, toPath: test.path("Existing.pdf"))
        let result = scan.disk.undo(collision.moves)
        #expect(result.failures.count == 1 && result.restored == 0)
        #expect(!test.exists(path))
    }

    @Test func trashDetectsASwappedItemAndReturnsItWithoutOverwriting() throws {
        let path = try test.file("Documents/One.pdf")
        let original = try CleanUpDisk.Item(path)
        try FileManager.default.moveItem(atPath: path, toPath: test.path("Original.pdf"))
        let destination = URL(filePath: try test.file(".Trash/One.pdf"))
        let replacement = try CleanUpDisk.Item(destination.path)
        #expect(throws: CleanUpRefusal.changed) {
            try CleanUpDisk.Move(original: original, destination: destination)
        }
        #expect(try CleanUpDisk.Item(path).identity == replacement.identity)
        #expect(!test.exists(destination.path))
        try test.file(destination.path)
        #expect(throws: CleanUpDisk.MoveError.replacementInTrash) {
            try CleanUpDisk.Move(original: original, destination: destination)
        }
        #expect(try CleanUpDisk.Item(path).identity == replacement.identity)
        #expect(test.exists(destination.path))
    }

    @Test func trashReturnsASwappedLinkWithoutFollowingIt() throws {
        let path = try test.file("Documents/Two.pdf")
        let original = try CleanUpDisk.Item(path)
        try FileManager.default.moveItem(atPath: path, toPath: test.path("Original.pdf"))
        try test.folder(".Trash")
        try test.link(".Trash/Two.pdf", to: test.outside)
        let destination = URL(filePath: test.path(".Trash/Two.pdf"), directoryHint: .notDirectory)
        #expect(throws: CleanUpRefusal.changed) {
            try CleanUpDisk.Move(original: original, destination: destination)
        }
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: path) == test.outside)
        #expect(!test.exists(destination.path))
    }

    @Test func anAncestorBecomingAModAndAReplacementFileAreProtected() throws {
        let paths = try ["Downloads/Mod/Data.zip", "Movies/clip.mov", "Movies/keep.mov"].map { try large($0) }
        let files = try paths.map { path in try #require(try scan.file(path)) }
        try test.file("Downloads/Mod/mod.json")
        try FileManager.default.moveItem(atPath: paths[1], toPath: test.path("Old.mov"))
        try large(paths[1])
        let report = scan.remove(files)
        #expect(report.failures.count == 2 && report.moves.count == 1)
        #expect(test.exists(paths[0]) && test.exists(paths[1]) && !test.exists(paths[2]))
        #expect(scan.disk.undo(report.moves).restored == 1)
    }
}
