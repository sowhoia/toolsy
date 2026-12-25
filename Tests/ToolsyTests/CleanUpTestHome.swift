import Darwin
import Foundation
import Testing
@testable import Toolsy

/// A home folder made for one test, in a temporary folder that goes away with it. Beside it lies `outside`: what a clean-up
/// must never reach.
final class CleanUpTestHome {
    let home: CleanUpHome
    /// The full path of a folder next to the home folder.
    let outside: String
    private let root: URL

    init(in parent: URL = FileManager.default.temporaryDirectory, named name: String = "ToolsyTests-\(UUID().uuidString)") throws {
        root = parent.appending(path: name, directoryHint: .isDirectory)
        let folder = root.appending(path: "Home", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        home = try #require(CleanUpHome(scratch: folder))
        outside = String(home.path.dropLast("Home".count)) + "Outside"
        try FileManager.default.createDirectory(atPath: outside, withIntermediateDirectories: true)
    }

    deinit {
        Self.unlock(root.path(percentEncoded: false))
        try? FileManager.default.removeItem(at: root)  // best effort: a temporary folder
    }

    /// The full path of a place below the home folder.
    func path(_ place: String) -> String { home.path + "/" + place }

    /// Makes a file, and the folders on the way to it. A full path makes one outside of the home folder.
    @discardableResult
    func file(_ place: String, bytes: Int = 4096, changed: Date? = nil) throws -> String {
        let path = place.hasPrefix("/") ? place : path(place)
        try FileManager.default.createDirectory(atPath: String(path[..<path.lastIndex(of: "/")!]), withIntermediateDirectories: true)
        try Data(repeating: 1, count: bytes).write(to: URL(filePath: path))
        if let changed { try FileManager.default.setAttributes([.modificationDate: changed], ofItemAtPath: path) }
        return path
    }

    @discardableResult
    func folder(_ place: String) throws -> String {
        try FileManager.default.createDirectory(atPath: path(place), withIntermediateDirectories: true)
        return path(place)
    }

    /// Makes a symbolic link, in a folder that exists.
    func link(_ place: String, to target: String) throws {
        try FileManager.default.createSymbolicLink(atPath: path(place), withDestinationPath: target)
    }

    /// Whether something has this name, a link that leads nowhere included.
    func exists(_ place: String) -> Bool {
        var info = stat()
        return lstat(place.hasPrefix("/") ? place : path(place), &info) == 0
    }

    func names(in place: String) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: path(place)).sorted()
    }

    /// Everything below the home folder that is not a folder.
    func files() throws -> Set<String> {
        func files(in folder: String) throws -> [String] {
            try FileManager.default.contentsOfDirectory(atPath: path(folder)).flatMap { name in
                let place = folder.isEmpty ? name : folder + "/" + name
                var info = stat()
                guard lstat(path(place), &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { return [place] }
                return try files(in: place)
            }
        }
        return Set(try files(in: ""))
    }

    /// The space a file takes up on the disk.
    func allocated(_ place: String) throws -> Int64 {
        var info = stat()
        try #require(lstat(place.hasPrefix("/") ? place : path(place), &info) == 0)
        return info.st_blocks * 512
    }

    /// Looks into a place as a scan does.
    func look(_ candidate: CleanUpCandidate, now: Date = .now) throws -> CleanUpFinding {
        try #require(try CleanUpSurvey.look(at: candidate, in: home, now: now) { false })
    }

    /// A model that works in this home folder and sees nothing of the Mac it runs on: no app, no program. Small things count.
    func model(panel: PanelState = PanelState(), _ change: (inout CleanUpModel.Environment) -> Void = { _ in }) -> CleanUpModel {
        var environment = CleanUpModel.Environment()
        environment.runningApps = { [:] }
        environment.appPath = { _ in nil }
        environment.readUse = { _ in .nobody }
        environment.readSpace = { _ in nil }
        environment.smallestItem = 1
        environment.clock = ImmediateClock()
        change(&environment)
        return CleanUpModel(home: home, panel: panel, environment: environment)
    }

    /// Starts a program that does nothing for a minute but to have a file open, or to stand in a folder.
    static func program(reading file: String? = nil, _ mode: Int32 = O_RDONLY, in folder: String? = nil) throws -> Process {
        let process = Process()
        process.executableURL = URL(filePath: "/bin/sleep")
        process.arguments = ["60"]
        // Only the program is to have the file open, not the tests that started it.
        var input: FileHandle?
        defer { try? input?.close() }
        if let file {
            let opened = open(file, mode | O_CLOEXEC)
            try #require(opened >= 0)
            input = FileHandle(fileDescriptor: opened, closeOnDealloc: true)
            process.standardInput = input
        }
        if let folder { process.currentDirectoryURL = URL(filePath: folder) }
        try process.run()
        return process
    }

    /// Waits for something that happens by itself, without blocking the main actor.
    func waitUntil(_ what: String, _ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(20)
        while !condition() {
            guard ContinuousClock.now < deadline else {
                Issue.record("timed out waiting for \(what)")
                throw CancellationError()
            }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    /// Lets go of what a test has locked, or it could not be deleted. Never follows a link.
    private nonisolated static func unlock(_ path: String) {
        var info = stat()
        guard lstat(path, &info) == 0 else { return }
        if info.st_flags != 0 { lchflags(path, 0) }
        guard info.st_mode & S_IFMT == S_IFDIR else { return }
        if info.st_mode & S_IRWXU != S_IRWXU { chmod(path, 0o755) }
        for name in (try? FileManager.default.contentsOfDirectory(atPath: path)) ?? [] { unlock(path + "/" + name) }
    }
}

nonisolated extension FileUse {
    /// Nobody uses anything.
    static let nobody = FileUse(programs: [], uses: [])

    /// One program works in one file.
    init(of path: String, by executable: String = "/usr/local/bin/node") {
        self.init(programs: [], uses: [Use(path: path, program: RunningProgram(executable: executable))])
    }
}

/// A clock on which every sleep is over at once.
nonisolated struct ImmediateClock: Clock {
    struct Instant: InstantProtocol {
        var offset: Duration = .zero
        func advanced(by duration: Duration) -> Instant { Instant(offset: offset + duration) }
        func duration(to other: Instant) -> Duration { other.offset - offset }
        static func < (left: Instant, right: Instant) -> Bool { left.offset < right.offset }
    }

    var now: Instant { Instant() }
    var minimumResolution: Duration { .zero }
    func sleep(until deadline: Instant, tolerance: Duration?) async throws {}
}
