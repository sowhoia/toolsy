import Foundation
import Testing
@testable import Toolsy

struct SlowRecordTests {
    private let root = FileManager.default.temporaryDirectory.appending(path: "ToolsySlow-\(UUID().uuidString)", directoryHint: .isDirectory)
    private var file: SlowRecordFile { SlowRecordFile(dataRoot: root) }
    private var isThere: Bool { FileManager.default.fileExists(atPath: file.url.path(percentEncoded: false)) }

    private let record = SlowRecord(bootSession: "today", began: 1_234_567_890_123, programs: [
        SlowRecord.Program(id: "program:node/vite", name: "vite", reason: .overload, since: Date(timeIntervalSinceReferenceDate: 800_000_000),
                           sinceTime: 1_234_567_890_456, processes: [ProcessKey(pid: 100, start: .max), ProcessKey(pid: 101, start: 0)]),
        SlowRecord.Program(id: "/Applications/Notes.app", name: "Notes “2”", reason: .user, since: .distantPast, sinceTime: 7, processes: []),
    ])

    @Test func whatIsSavedIsReadBack() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(file.load(bootSession: "today") == nil && !isThere, "nothing was ever slowed down")
        #expect(file.save(record), "the folder is made when it is not there")
        #expect(file.load(bootSession: "today") == record)
        #expect(isThere, "reading it does not remove it: Toolsy can die again before all is undone")
        file.remove()
        #expect(!isThere)
        file.remove()
    }

    @Test func aRecordFromBeforeARestartNamesNobody() {
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(file.save(record))
        #expect(file.load(bootSession: "tomorrow") == nil)
        #expect(!isThere)
    }

    @Test func aDamagedRecordIsDropped() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(file.save(record))
        let whole = try Data(contentsOf: file.url)
        var newer = record
        newer.version = 2
        for damaged in [Data(), whole.prefix(whole.count / 2), Data("{}".utf8), Data("null".utf8), Data([0xFF, 0xFE]), try JSONEncoder().encode(newer)] {
            try damaged.write(to: file.url)
            #expect(file.load(bootSession: "today") == nil)
            #expect(!isThere)
        }
    }

    @Test func aRecordThatCannotBeWrittenIsReported() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        // A file stands where the folder should be.
        try Data().write(to: root)
        #expect(!file.save(record))
        #expect(file.load(bootSession: "today") == nil)
    }
}
