import Darwin
import Foundation
import MachO
import ToolsyShared

/// Only the installed tools, never a program from PATH, a mod or the chosen folder.
nonisolated struct ProtectionTools: Sendable {
    let scanner: URL
    let updater: URL?

    static func installed() -> Self? {
        guard geteuid() != 0 else { return nil }
        for prefix in ["/usr/local/clamav", "/opt/homebrew", "/usr/local"] {
            guard let scanner = binary("clamscan", prefix: prefix) else { continue }
            let updater = binary("freshclam", prefix: prefix)
            return Self(scanner: scanner, updater: updater?.deletingLastPathComponent() == scanner.deletingLastPathComponent() ? updater : nil)
        }
        return nil
    }

    /// Homebrew links bin into its versioned Cellar. Resolve the link before checking the owner
    /// and mode, and run the resolved binary so a later relink can't redirect the command.
    private static func binary(_ name: String, prefix: String) -> URL? {
        let path = prefix + "/bin/" + name
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        let file = String(cString: resolved)
        let cellar = prefix + "/Cellar/clamav/"
        let isBrew = file.hasPrefix(cellar) && file.hasSuffix("/bin/" + name)
            && file.dropFirst(cellar.count).split(separator: "/").count == 3
        guard file == path || isBrew, access(file, X_OK) == 0 else { return nil }
        var url = URL(filePath: file, directoryHint: .notDirectory)
        var info = stat()
        while url.path != "/" {
            guard lstat(url.path, &info) == 0, info.st_uid == 0 || info.st_uid == geteuid(),
                  info.st_mode & S_IWOTH == 0,
                  info.st_mode & S_IWGRP == 0 || info.st_gid == 0 || info.st_gid == 80 else { return nil }
            if url.path == file {
                guard info.st_mode & S_IFMT == S_IFREG, info.st_mode & (S_ISUID | S_ISGID | S_IWGRP) == 0 else { return nil }
            }
            url.deleteLastPathComponent()
        }
        let fd = open(file, O_RDONLY | O_CLOEXEC | O_NOFOLLOW_ANY | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var magic: UInt32 = 0
        guard read(fd, &magic, 4) == 4,
              [MH_MAGIC_64, FAT_CIGAM, FAT_CIGAM_64].contains(magic) else { return nil }
        return URL(filePath: file, directoryHint: .notDirectory)
    }

    static let environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LC_ALL": "C", "TZ": "UTC"]

    static func run(_ url: URL, _ arguments: [String], timeout: TimeInterval = 10) async throws -> CommandResult {
        try await ProcessRunner.run(.init(executable: url, arguments: arguments, environment: environment,
                                          currentDirectory: URL(filePath: "/"), timeout: timeout, outputLimit: 16 * 1024))
    }

    func version() async throws -> ClamVersion? {
        let result = try await Self.run(scanner, ["--version"])
        guard result.succeeded, result.stderr.isEmpty, let line = String(data: result.stdout, encoding: .utf8) else { return nil }
        return ClamVersion(line)
    }
}

nonisolated struct ClamVersion: Sendable, Equatable {
    let engine: String
    let database: String?
    let published: Date?

    /// clamscan prints the daily database's serial and ctime, when readable. TZ is set above.
    init?(_ output: String) {
        let line = output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard line.hasPrefix("ClamAV "), line.utf8.count <= 160 else { return nil }
        let parts = line.dropFirst(7).split(separator: "/", omittingEmptySubsequences: false)
        guard let version = parts.first, version.wholeMatch(of: /[0-9]+\.[0-9]+[a-zA-Z0-9.+_-]*/) != nil else { return nil }
        engine = String(version)
        if parts.count == 3, let serial = UInt32(parts[1]), serial > 0 {
            database = String(serial)
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            formatter.dateFormat = "EEE MMM d HH:mm:ss yyyy"
            published = formatter.date(from: parts[2].split(separator: " ").joined(separator: " "))
        } else {
            database = nil
            published = nil
        }
    }

    /// A local age limit, not a claim that no newer definitions exist.
    static let days = 7

    func usable(at now: Date) -> Bool {
        guard let published else { return false }
        return (0...Double(Self.days * 86_400)).contains(now.timeIntervalSince(published))
    }
}

nonisolated enum MacProtection: String, CaseIterable, Sendable {
    case gatekeeper, integrity, fileVault

    enum State: Sendable {
        case on, off, unknown
    }

    func check() async throws -> State {
        let command: (String, String) = switch self {
        case .gatekeeper: ("/usr/sbin/spctl", "--status")
        case .integrity: ("/usr/bin/csrutil", "status")
        case .fileVault: ("/usr/bin/fdesetup", "isactive")
        }
        do {
            let result = try await ProtectionTools.run(URL(filePath: command.0), [command.1])
            return state(from: result)
        } catch is ProcessRunnerError {
            return .unknown
        }
    }

    func state(from result: CommandResult) -> State {
        guard !result.timedOut, result.stderr.isEmpty || result.stdout.isEmpty,
              let line = String(data: result.stdout.isEmpty ? result.stderr : result.stdout, encoding: .utf8) else { return .unknown }
        switch (self, result.exitCode, line.trimmingCharacters(in: .whitespacesAndNewlines)) {
        case (.gatekeeper, 0, "assessments enabled"), (.integrity, 0, "System Integrity Protection status: enabled."),
             (.fileVault, 0, "true"): return .on
        case (.gatekeeper, 0, "assessments disabled"), (.integrity, 0, "System Integrity Protection status: disabled."),
             (.fileVault, 1, "false"): return .off
        default: return .unknown
        }
    }
}
