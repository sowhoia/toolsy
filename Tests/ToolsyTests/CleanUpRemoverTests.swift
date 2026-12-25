import Darwin
import Foundation
import Testing
@testable import Toolsy

@MainActor
struct CleanUpRemoverTests {
    private let test: CleanUpTestHome

    init() throws {
        test = try CleanUpTestHome()
    }

    /// An item as a scan has found it.
    private func target(_ path: CleanUpPath, _ contents: CleanUpContents = .everything, removesFolder: Bool = false,
                        isFile: Bool = false, isReadOnlyOnPurpose: Bool = false, locks: [CleanUpPath] = []) throws -> CleanUpTarget {
        var rule = CleanUpRule(id: "test", section: .packages, title: "Test", cost: "", preselection: .always) { _ in [] }
        rule.isReadOnlyOnPurpose = isReadOnlyOnPurpose
        rule.locks = locks
        let candidate = CleanUpCandidate(path: path, title: "Cache", contents: contents, removesFolder: removesFolder, isFile: isFile)
        return CleanUpTarget(rule: rule, candidate: candidate, identity: try test.look(candidate).identity)
    }

    private func remove(
        _ target: CleanUpTarget, progress: (Int64) -> Void = { _ in },
        use: @escaping @Sendable (_ root: String) -> FileUse = { _ in .nobody }
    ) -> CleanUpRemover.Outcome {
        withoutActuallyEscaping(progress) { progress in
            CleanUpRemover(home: test.home, runningApps: [:], fileUse: FileUseMemory(read: use), progress: progress).remove(target)
        }
    }

    // MARK: What goes

    @Test func theContentsGoAndTheFolderStays() throws {
        try test.file("cache/a", bytes: 1 << 20)
        try test.file("cache/b/c/d")
        try test.file("cache/.hidden")
        let size = try test.look(CleanUpCandidate(path: "cache", title: "")).bytes
        #expect(try remove(target("cache")) == CleanUpRemover.Outcome(bytes: size))
        #expect(size > 1 << 20)
        #expect(try test.names(in: "cache") == [])
    }

    @Test func theFolderGoesAsWellWhereNobodyExpectsIt() throws {
        try test.file("projects/one/a")
        try test.file("projects/two/a")
        #expect(try remove(target("projects/one", removesFolder: true)).reason == nil)
        #expect(try test.names(in: "projects") == ["two"])
    }

    @Test func onlyTheNamedPartGoes() throws {
        try test.file("cache/go/a")
        try test.file("cache/go/keep")
        try test.file("cache/keep/a")
        // The program finds it as `settings`, for the disk does not mind.
        try test.file("cache/Settings")
        #expect(try remove(target("cache", .all(except: ["keep", "settings"]))).reason == nil)
        #expect(try test.files() == ["cache/keep/a", "cache/Settings"])
        #expect(try test.names(in: "cache") == ["Settings", "keep"])
    }

    @Test func whatAnInterruptedRemovalLeftBehindGoesToo() throws {
        try test.file("cache/\(CleanUpRemover.workFolderPrefix)1/a", bytes: 1 << 20)
        try test.file("cache/keep")
        let outcome = try remove(target("cache", .only(["other"])))
        #expect(outcome.reason == nil && outcome.bytes == 1 << 20)
        #expect(try test.names(in: "cache") == ["keep"])
    }

    @Test func itCountsWhatTheDiskGetsBack() throws {
        let original = try test.file("cache/a", bytes: 1 << 20)
        try #require(clonefile(original, test.path("cache/clone"), 0) == 0)
        try #require(link(original, test.path("cache/same")) == 0)
        let elsewhere = try test.file(test.outside + "/a", bytes: 1 << 20)
        try #require(link(elsewhere, test.path("cache/elsewhere")) == 0)
        try #require(clonefile(elsewhere, test.path("cache/clone of elsewhere"), 0) == 0)
        let outcome = try remove(target("cache")), left = try test.names(in: "cache")
        #expect(outcome == CleanUpRemover.Outcome(bytes: 1 << 20))
        #expect(left == [])
        #expect(try test.allocated(test.outside + "/a") == 1 << 20)
    }

    @Test func itTellsHowFarItIs() throws {
        for number in 0..<300 { try test.file("cache/\(number % 7)/\(number)") }
        var told: [Int64] = []
        let outcome = try remove(target("cache")) { told.append($0) }
        #expect(told.count > 3)
        #expect(told == told.sorted())
        #expect(told.last == outcome.bytes)
    }

    // MARK: What it must never reach

    @Test func linksGoAndWhatTheyPointToStays() throws {
        try test.file(test.outside + "/folder/keep")
        try test.file(test.outside + "/keep")
        try test.file("Documents/keep")
        try test.file("cache/deep/a")
        try test.link("cache/folder", to: test.outside + "/folder")
        try test.link("cache/file", to: test.outside + "/keep")
        try test.link("cache/deep/documents", to: "../../Documents")
        try test.link("cache/nowhere", to: "/nonexistent")
        #expect(try remove(target("cache")).reason == nil)
        #expect(try test.names(in: "cache") == [])
        #expect(test.exists(test.outside + "/folder/keep") && test.exists(test.outside + "/keep") && test.exists("Documents/keep"))
    }

    @Test func aFolderThatHasBecomeALinkIsLeftAlone() throws {
        try test.file("cache/a")
        let target = try target("cache", removesFolder: true)
        try test.file(test.outside + "/keep")
        try FileManager.default.removeItem(atPath: test.path("cache"))
        try test.link("cache", to: test.outside)
        #expect(remove(target) == CleanUpRemover.Outcome(reason: .changed))
        #expect(test.exists("cache") && test.exists(test.outside + "/keep"))
    }

    @Test func aWayThatHasBecomeALinkIsLeftAlone() throws {
        try test.file("Library/Caches/app/a")
        let target = try target("Library/Caches/app")
        try FileManager.default.moveItem(atPath: test.path("Library/Caches"), toPath: test.outside + "/Caches")
        try test.link("Library/Caches", to: test.outside + "/Caches")
        // Even the very same folder, now reached through a link.
        #expect(remove(target) == CleanUpRemover.Outcome(reason: .changed))
        #expect(test.exists(test.outside + "/Caches/app/a"))
    }

    @Test func anotherFolderOfTheSameNameIsLeftAlone() throws {
        try test.file("cache/a")
        let target = try target("cache")
        try FileManager.default.moveItem(atPath: test.path("cache"), toPath: test.path("moved"))
        #expect(remove(target) == CleanUpRemover.Outcome(reason: .changed))
        try test.file("cache/mine")
        #expect(remove(target) == CleanUpRemover.Outcome(reason: .changed))
        #expect(test.exists("cache/mine") && test.exists("moved/a"))
    }

    // MARK: What cannot be deleted

    @Test func whatCannotBeDeletedIsCountedAndStaysWhereItWas() throws {
        try test.file("cache/a")
        try test.file("cache/closed/one")
        try test.file("cache/closed/two")
        try test.file("cache/deep/closed/three")
        try test.file("cache/deep/four")
        let fixed = try test.file("cache/deep/fixed")
        chmod(test.path("cache/closed"), 0o555)
        chmod(test.path("cache/deep/closed"), 0o555)
        chflags(fixed, UInt32(UF_IMMUTABLE))
        let outcome = try remove(target("cache"))
        #expect(outcome.reason == .filesLeft(4))
        #expect(outcome.bytes == 2 * 4096)
        #expect(try test.files() == ["cache/closed/one", "cache/closed/two", "cache/deep/closed/three", "cache/deep/fixed"])
        #expect(try test.names(in: "cache") == ["closed", "deep"])
    }

    @Test func aFolderItMayNotReadOrChangeIsLeftAsItIs() throws {
        try test.file("cache/a")
        let target = try target("cache")
        for mode: mode_t in [0o300, 0o555] {
            chmod(test.path("cache"), mode)
            #expect(remove(target) == CleanUpRemover.Outcome(reason: .refused))
        }
        #expect(try test.names(in: "cache") == ["a"])
    }

    /// Go makes the folders of its modules read-only to keep people from editing them.
    @Test func foldersThatAreReadOnlyOnPurposeAreEmptied() throws {
        let folders = ["gotest.tools@v2.2.0", "github.com/some/module@v1.0.0/internal", "github.com/some/module@v1.0.0"]
        for folder in folders { try test.file("go/pkg/mod/\(folder)/a") }
        for folder in folders { chmod(test.path("go/pkg/mod/" + folder), 0o555) }
        #expect(try remove(target("go/pkg/mod", isReadOnlyOnPurpose: true)) == CleanUpRemover.Outcome(bytes: 3 * 4096))
        #expect(try test.names(in: "go/pkg/mod") == [])
    }

    @Test func aBottomlessFolderIsEmptiedAsFarAsAnyProgramCanReach() throws {
        let deep = "cache/" + Array(repeating: "d", count: CleanUpSurvey.deepest + 20).joined(separator: "/")
        try test.file(deep + "/b")
        try test.file("cache/d/a")
        let outcome = try remove(target("cache"))
        #expect(outcome == CleanUpRemover.Outcome(bytes: 4096, reason: .filesLeft(1)))
        #expect(test.exists(deep + "/b") && !test.exists("cache/d/a"))
    }

    // MARK: What is in use

    @Test func whatAProgramUsesIsNotTouched() throws {
        let path = try test.file("cache/a")
        #expect(try remove(target("cache"), use: { _ in FileUse(of: path) }) == CleanUpRemover.Outcome(reason: .inUse(["node"])))
        #expect(try test.names(in: "cache") == ["a"])
    }

    @Test func whatAProgramOpensAtTheLastMomentIsPutBack() throws {
        try test.file("cache/a")
        try test.file("cache/b/c")
        let cache = test.path("cache")
        // Nobody uses anything until the files are put aside, and then somebody has opened one of them.
        let outcome = try remove(target("cache"), use: { _ in
            let names = (try? FileManager.default.contentsOfDirectory(atPath: cache)) ?? []
            let aside = names.first { $0.hasPrefix(CleanUpRemover.workFolderPrefix) }
            return aside.map { FileUse(of: cache + "/" + $0 + "/b/c") } ?? .nobody
        })
        #expect(outcome == CleanUpRemover.Outcome(reason: .inUse(["node"])))
        #expect(try test.files() == ["cache/a", "cache/b/c"])
        #expect(try test.names(in: "cache") == ["a", "b"])
    }

    /// The way it is in life: a program of this test's own has a file open, and the kernel is asked who does.
    @Test func aFileThatIsReallyOpenKeepsItsCache() throws {
        let path = try test.file("cache/a")
        try test.file("cache/b")
        let process = try CleanUpTestHome.program(reading: path)
        defer { process.terminate() }
        #expect(try remove(target("cache"), use: { FileUse.read(below: $0) }) == CleanUpRemover.Outcome(reason: .inUse(["sleep"])))
        #expect(try test.names(in: "cache") == ["a", "b"])
        // Were that answer wrong, the kernel would still refuse to delete the file itself.
        if #available(macOS 26, *) {
            #expect(try remove(target("cache")) == CleanUpRemover.Outcome(bytes: 4096, reason: .filesLeft(1)))
            #expect(try test.names(in: "cache") == ["a"])
        }
    }

    @Test func aLockHeldByAProgramKeepsItsCache() throws {
        try test.file("cache/a")
        let lock = try test.file("cache/.lock", bytes: 0)
        let target = try target("cache", .all(except: [".lock"]), locks: ["cache/.lock"])
        let held = open(lock, O_RDONLY | O_CLOEXEC)
        try #require(held >= 0 && flock(held, LOCK_SH) == 0)
        #expect(remove(target) == CleanUpRemover.Outcome(reason: .inUse(["Test"])))
        close(held)
        #expect(remove(target) == CleanUpRemover.Outcome(bytes: 4096))
        #expect(try test.names(in: "cache") == [".lock"])
        // Let go of afterwards.
        let after = open(lock, O_RDONLY | O_CLOEXEC)
        defer { close(after) }
        #expect(flock(after, LOCK_EX | LOCK_NB) == 0)
    }

    // MARK: Logs

    @Test func ofLogsOnlyTheOldFilesGo() throws {
        let limit = Date(timeIntervalSince1970: 1_700_000_000), old = limit.addingTimeInterval(-1)
        try test.file("Library/Logs/app/old.log", changed: old)
        try test.file("Library/Logs/app/deeper/old.log", changed: old)
        try test.file("Library/Logs/app/new.log", changed: limit)
        try test.file(test.outside + "/keep", changed: old)
        try test.link("Library/Logs/app/current", to: test.outside)
        #expect(try remove(target("Library/Logs/app", .files(unchangedSince: limit))) == CleanUpRemover.Outcome(bytes: 2 * 4096))
        #expect(try test.files() == ["Library/Logs/app/new.log", "Library/Logs/app/current"])
        #expect(test.exists("Library/Logs/app/deeper") && test.exists(test.outside + "/keep"))
    }

    @Test func aSingleLogGoesUnlessItWasWrittenToSince() throws {
        let limit = Date(timeIntervalSince1970: 1_700_000_000), old = limit.addingTimeInterval(-1)
        try test.file("Library/Logs/one.log", changed: old)
        let two = try test.file("Library/Logs/two.log", changed: old)
        let first = try target("Library/Logs/one.log", .files(unchangedSince: limit), isFile: true)
        let second = try target("Library/Logs/two.log", .files(unchangedSince: limit), isFile: true)
        let file = try #require(FileHandle(forWritingAtPath: two))
        try file.seekToEnd()
        try file.write(contentsOf: Data("again".utf8))
        try file.close()
        #expect(remove(first) == CleanUpRemover.Outcome(bytes: 4096))
        #expect(remove(second) == CleanUpRemover.Outcome(reason: .changed))
        #expect(try test.names(in: "Library/Logs") == ["two.log"])
    }

    /// Programs begin a new log under the old name, after the old one was looked at too.
    @Test func aLogThatWasBegunAnewAtTheLastMomentStays() throws {
        let limit = Date(timeIntervalSince1970: 1_700_000_000), old = limit.addingTimeInterval(-1)
        let path = try test.file("Library/Logs/one.log", changed: old)
        let outcome = try remove(target("Library/Logs/one.log", .files(unchangedSince: limit), isFile: true), use: { _ in
            rename(path, path + ".1")
            FileManager.default.createFile(atPath: path, contents: Data("new".utf8))
            return .nobody
        })
        #expect(outcome == CleanUpRemover.Outcome(reason: .changed))
        #expect(try test.names(in: "Library/Logs") == ["one.log", "one.log.1"])
    }

    @Test func aLogThatHasBecomeALinkIsLeftAlone() throws {
        let limit = Date(timeIntervalSince1970: 1_700_000_000), old = limit.addingTimeInterval(-1)
        let path = try test.file("Library/Logs/one.log", changed: old)
        let target = try target("Library/Logs/one.log", .files(unchangedSince: limit), isFile: true)
        try test.file(test.outside + "/keep", changed: old)
        try FileManager.default.removeItem(atPath: path)
        try test.link("Library/Logs/one.log", to: test.outside + "/keep")
        #expect(remove(target) == CleanUpRemover.Outcome(reason: .changed))
        #expect(test.exists("Library/Logs/one.log") && test.exists(test.outside + "/keep"))
    }
}
