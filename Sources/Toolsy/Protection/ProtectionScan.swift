import Darwin
import Foundation

nonisolated enum ScanScope: Sendable {
    case quick, selection, home

    func roots(in home: URL, selection: [URL]) -> [URL] {
        switch self {
        case .quick: ["Downloads", "Desktop", "Library/LaunchAgents"].map { home.appending(path: $0, directoryHint: .isDirectory) }
        case .home: [home]
        case .selection: selection
        }
    }
}

/// Only the current run is kept in memory. A flood of skipped items can't hide later findings.
nonisolated struct ProtectionReport: Sendable {
    struct Entry: Sendable, Identifiable {
        let id = UUID()
        let url: URL?
        let reason: String
    }

    struct Entries: Sendable {
        private(set) var count = 0
        private(set) var items: [Entry] = []
        // Only skipped entries come from a fixed set of local reasons. Never aggregate
        // arbitrary strings from a scanner into an unbounded dictionary.
        private(set) var reasons: [String: Int]?

        init(countReasons: Bool = false) {
            reasons = countReasons ? [:] : nil
        }

        mutating func add(_ reason: String, at url: URL? = nil) {
            count += 1
            reasons?[reason, default: 0] += 1
            if items.count < 100 {
                items.append(Entry(url: url, reason: reason))
            }
        }
    }

    let scope: ScanScope
    private(set) var selection: [URL] = []
    let started = Date()
    var ended: Date?
    var stopped = false
    var scanned = 0
    var findings = Entries()
    var skipped = Entries(countReasons: true)
    var errors = Entries()

    var complete: Bool {
        ended != nil && !stopped && scanned > 0 && skipped.count == 0 && errors.count == 0
    }
}

/// Walk the selected folders ourselves. This keeps line breaks out of clamscan's input and output
/// and lets us account for files it might silently ignore. Never send a directory for recursion.
private nonisolated final class ProtectionFiles {
    private var roots: ArraySlice<URL>
    private var enumerator: FileManager.DirectoryEnumerator?
    private var device: dev_t?
    private let boundary: String?
    private var unreadable: URL?

    init(roots: [URL], boundary: String?) {
        self.roots = roots[...]
        self.boundary = boundary
    }

    /// Examines one entry so the caller can stop even in a directory full of skipped items.
    func next(_ report: inout ProtectionReport) -> String? {
        let url: URL
        if let enumerator {
            let entry = enumerator.nextObject() as? URL
            if let unreadable {
                report.skipped.add(String(localized: "Couldn’t read the folder."), at: unreadable)
                self.unreadable = nil
            }
            guard let entry else {
                self.enumerator = nil
                device = nil
                return nil
            }
            url = entry
        } else {
            guard let root = roots.popFirst() else { return nil }
            url = root
        }

        func skip(_ reason: String) -> String? {
            enumerator?.skipDescendants()
            report.skipped.add(reason, at: url)
            return nil
        }

        // filelist() reads at most 1,023 bytes, including the newline. Splitting a long
        // path into two commands could make clamscan look outside the selection.
        // A trailing slash would make lstat follow a symbolic link to a folder.
        let path = url.path
        guard url.isFileURL, path.hasPrefix("/"), path.utf8.count <= 1022,
              !path.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) || $0.properties.isBidiControl }),
              !path.contains(where: \.isNewline) else {
            return skip(String(localized: "ClamAV can’t safely read this path."))
        }
        if let boundary {
            // Foundation can shorten a physical /private/var path back to /var.
            // Use the kernel spelling throughout, just as CleanUpHome does.
            guard path == boundary || path.hasPrefix(boundary + "/"),
                  let resolved = realpath(path, nil) else {
                return skip(String(localized: "Outside the test folder or a symbolic link."))
            }
            defer { free(resolved) }
            guard strcmp(resolved, path) == 0 else {
                return skip(String(localized: "Outside the test folder or a symbolic link."))
            }
        }
        var info = stat()
        guard lstat(path, &info) == 0 else { return skip(String(localized: "Missing or inaccessible.")) }
        guard info.st_flags & UInt32(SF_DATALESS) == 0 else { return skip(String(localized: "Not stored locally.")) }
        guard device == nil || device == info.st_dev else { return skip(String(localized: "On another volume.")) }
        switch info.st_mode & S_IFMT {
        case S_IFDIR:
            if enumerator == nil {
                device = info.st_dev
                enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [], options: []) { [weak self] url, _ in
                    self?.unreadable = url
                    return true
                }
                if enumerator == nil { return skip(String(localized: "Couldn’t read the folder.")) }
            }
            return nil
        case S_IFREG:
            guard info.st_size > 0 else { return skip(String(localized: "Empty file.")) }
            guard info.st_size <= ProtectionScan.maxFileSize else { return skip(String(localized: "Larger than 100 MiB.")) }
            return path
        default:
            return skip(String(localized: "Symbolic link or special file."))
        }
    }

    var exhausted: Bool { roots.isEmpty && enumerator == nil }
}

nonisolated enum ProtectionScan {
    static let maxFileSize: Int64 = 100 * 1024 * 1024

    /// ProcessRunner collects a command's output at exit. A scan needs a live duplex pipe:
    /// one engine load, backpressure in both directions and findings even when cancelled.
    static func run(_ tools: ProtectionTools, initial: ProtectionReport, roots: [URL], boundary: String?,
                    progress: @escaping @Sendable (ProtectionReport) -> Void) async -> ProtectionReport {
        let process = Process()
        return await withTaskCancellationHandler {
            await CleanUpWorker().run { isCancelled in
                let session = Session(initial: initial, roots: roots, boundary: boundary)
                do {
                    try session.scan(tools, process, isCancelled, progress)
                } catch {
                    if !isCancelled() {
                        session.report.errors.add((error as? Failure)?.message ?? String(localized: "Couldn’t start clamscan."))
                    }
                }
                if process.isRunning, process.processIdentifier > 1 { kill(-process.processIdentifier, SIGKILL) }
                session.report.stopped = isCancelled()
                session.report.ended = .now
                return session.report
            }
        } onCancel: {
            if process.isRunning { process.terminate() }
        }
    }

    private struct Failure: Error {
        let message: String
        init(_ message: String) { self.message = message }
    }

    private final class Session {
        var report: ProtectionReport
        let files: ProtectionFiles
        let input = Pipe(), output = Pipe()
        var pending: Set<String> = []
        var fragment = Data()
        var alerts = 0

        init(initial: ProtectionReport, roots: [URL], boundary: String?) {
            report = initial
            files = ProtectionFiles(roots: roots, boundary: boundary)
        }

        func scan(_ tools: ProtectionTools, _ process: Process, _ isCancelled: () -> Bool,
                  _ progress: (ProtectionReport) -> Void) throws {
            guard !isCancelled() else { return }
            process.executableURL = tools.scanner
            process.environment = ProtectionTools.environment
            process.currentDirectoryURL = URL(filePath: "/")
            process.arguments = [
                "--file-list=/dev/stdin", "--no-summary", "--stdout", "--official-db-only=yes",
                "--follow-dir-symlinks=0", "--follow-file-symlinks=0", "--alert-exceeds-max=yes",
                "--alert-encrypted=yes", "--max-filesize=\(maxFileSize)", "--fail-if-cvd-older-than=\(ClamVersion.days)",
            ]
            process.standardInput = input
            process.standardOutput = output
            process.standardError = output
            try process.run()

            let writer = input.fileHandleForWriting.fileDescriptor, reader = output.fileHandleForReading.fileDescriptor
            let pipeFailure = Failure(String(localized: "Lost contact with clamscan."))
            guard fcntl(writer, F_SETNOSIGPIPE, 1) == 0 else { throw pipeFailure }
            for fd in [writer, reader] {
                let flags = fcntl(fd, F_GETFL)
                guard flags >= 0, fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0 else { throw pipeFailure }
            }

            let pace = Pacemaker()
            var buffer = [UInt8](repeating: 0, count: 16 * 1024)
            var sending = Data()
            var closed = false, eof = false
            var deadline = ContinuousClock.now + .seconds(300)
            while !eof || process.isRunning {
                if isCancelled() { return }
                if pace.isDue() { progress(report) }
                guard ContinuousClock.now < deadline else { throw Failure(String(localized: "ClamAV stopped responding.")) }

                // Keep at most a few thousand paths outstanding, even for a whole home folder.
                while !files.exhausted, sending.count < 16 * 1024, pending.count < 4096 {
                    if isCancelled() { return }
                    if pace.isDue() { progress(report) }
                    let next = autoreleasepool { files.next(&report) }
                    if let path = next, pending.insert(path).inserted {
                        sending.append(contentsOf: path.utf8)
                        sending.append(10)
                    }
                }
                if sending.isEmpty && files.exhausted && !closed {
                    try input.fileHandleForWriting.close()
                    closed = true
                }

                var descriptors = [
                    pollfd(fd: eof ? -1 : reader, events: Int16(POLLIN), revents: 0),
                    pollfd(fd: sending.isEmpty ? -1 : writer, events: Int16(POLLOUT), revents: 0),
                ]
                let ready = poll(&descriptors, 2, 100)
                if ready < 0 && errno == EINTR { continue }
                guard ready >= 0 else { throw pipeFailure }
                if descriptors[0].revents != 0 {
                    let count = read(reader, &buffer, buffer.count)
                    if count == 0 {
                        eof = true
                    } else if count > 0 {
                        let waiting = pending.count
                        try consume(buffer.prefix(count))
                        if pending.count < waiting { deadline = .now + .seconds(300) }
                    } else if errno != EAGAIN && errno != EINTR {
                        throw pipeFailure
                    }
                }
                if descriptors[1].revents != 0 {
                    let count = sending.withUnsafeBytes { write(writer, $0.baseAddress!, $0.count) }
                    if count > 0 {
                        sending.removeFirst(count)
                        deadline = .now + .seconds(300)
                    } else if errno != EAGAIN && errno != EINTR {
                        throw pipeFailure
                    }
                }
            }

            let code = Int(process.terminationStatus)
            if process.terminationReason != .exit || code != (alerts > 0 ? 1 : 0) {
                report.errors.add(String(localized: "clamscan stopped with code \(code). Check the engine and databases."))
            }
            if !closed || !fragment.isEmpty || !pending.isEmpty {
                report.errors.add(String(localized: "ClamAV didn’t report every result."))
            }
        }

        func consume(_ bytes: ArraySlice<UInt8>) throws {
            for byte in bytes {
                if byte != 10 {
                    guard fragment.count < 4096 else { throw Failure(String(localized: "ClamAV output exceeded the limit.")) }
                    fragment.append(byte)
                } else {
                    if !fragment.isEmpty { try record(String(decoding: fragment, as: UTF8.self)) }
                    fragment.removeAll(keepingCapacity: true)
                }
            }
        }

        func record(_ line: String) throws {
            // Only a path we actually sent can become a result or a Finder target.
            guard let split = line.range(of: ": ", options: .backwards),
                  let path = pending.remove(String(line[..<split.lowerBound])) else {
                if report.errors.count >= 100 { throw Failure(String(localized: "ClamAV output exceeded the limit.")) }
                report.errors.add(String(localized: "Unexpected ClamAV output. Check the engine and databases."))
                return
            }
            let verdict = line[split.upperBound...]
            if verdict == "OK" {
                report.scanned += 1
                return
            }
            let url = URL(filePath: path, directoryHint: .notDirectory)
            guard verdict.hasSuffix(" FOUND"), verdict.count > 6 else {
                report.errors.add(String(localized: "ClamAV couldn’t scan this file."), at: url)
                return
            }
            alerts += 1
            let name = String(verdict.dropLast(6))
            if name.hasPrefix("Heuristics.Limits.Exceeded") {
                report.skipped.add(String(localized: "ClamAV reached a scan limit."), at: url)
            } else if name.hasPrefix("Heuristics.Encrypted.") {
                report.skipped.add(String(localized: "Encrypted contents."), at: url)
            } else {
                report.scanned += 1
                report.findings.add(name, at: url)
            }
        }
    }
}
