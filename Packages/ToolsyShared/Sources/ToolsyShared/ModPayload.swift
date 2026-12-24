import CryptoKit
import Darwin
import Foundation

public struct ModPayloadError: LocalizedError, Equatable, Sendable {
    public let message: String

    public init(_ message: String) {
        self.message = message
    }

    public var errorDescription: String? { message }
}

/// The complete contents of a mod directory.
///
/// For a privileged mod this is what the user approves and what the helper snapshots into its
/// root-owned store, so the app and the helper must compute the same digest for the same files.
public struct ModPayload: Sendable, Equatable {
    public static let maxFileCount = 2_000
    public static let maxTotalBytes = 64 * 1024 * 1024

    /// Relative path → file contents.
    public let files: [String: Data]
    /// Relative paths that carry the executable bit.
    public let executables: Set<String>

    public init(files: [String: Data], executables: Set<String>) throws {
        guard files[ModManifest.fileName] != nil else {
            throw ModPayloadError("\(ModManifest.fileName) is missing")
        }
        guard files.count <= Self.maxFileCount else {
            throw ModPayloadError("a mod may contain at most \(Self.maxFileCount) files")
        }
        guard files.values.reduce(0, { $0 + $1.count }) <= Self.maxTotalBytes else {
            throw ModPayloadError("a mod may be at most \(Self.maxTotalBytes / 1024 / 1024) MB")
        }
        guard executables.isSubset(of: files.keys) else {
            throw ModPayloadError("an executable flag refers to a file that is not part of the mod")
        }
        try Self.validatePaths(files.keys)
        self.files = files
        self.executables = executables
    }

    /// Reads a mod directory. Symbolic links and special files are refused rather than followed. Entries for
    /// which `skipped` holds (relative paths, folders with everything in them) are left out.
    public init(directory: URL, skipping skipped: (String) -> Bool = { _ in false }) throws {
        var files: [String: Data] = [:]
        var executables: Set<String> = []
        try Self.walkDirectory(directory, skipping: skipped) { relative, isExecutable, expectedSize, readChunks in
            var data = Data()
            data.reserveCapacity(min(expectedSize, 1024 * 1024))
            try readChunks { chunk in
                data.append(chunk.bindMemory(to: UInt8.self))
            }
            files[relative] = data
            if isExecutable {
                executables.insert(relative)
            }
        }
        try self.init(files: files, executables: executables)
    }

    /// Computes the same SHA-256 digest as `ModPayload(directory:skipping:).digest` by streaming files
    /// from disk in 64 KB chunks instead of loading the entire mod into memory.
    public static func digest(ofDirectory directory: URL, skipping skipped: (String) -> Bool = { _ in false }) throws -> String {
        var entries: [(path: String, isExecutable: Bool, digest: SHA256.Digest)] = []
        var hasManifest = false
        try walkDirectory(directory, skipping: skipped) { relative, isExecutable, _, readChunks in
            var fileHasher = SHA256()
            try readChunks { chunk in
                fileHasher.update(bufferPointer: chunk)
            }
            if relative == ModManifest.fileName { hasManifest = true }
            entries.append((relative, isExecutable, fileHasher.finalize()))
        }
        guard hasManifest else {
            throw ModPayloadError("\(ModManifest.fileName) is missing")
        }
        try validatePaths(entries.map(\.path))
        entries.sort { $0.path < $1.path }

        var hasher = SHA256()
        for entry in entries {
            var key = entry.path
            key.withUTF8 { hasher.update(bufferPointer: UnsafeRawBufferPointer($0)) }
            var separator: (UInt8, UInt8) = (0, entry.isExecutable ? 1 : 0)
            withUnsafeBytes(of: &separator) { hasher.update(bufferPointer: $0) }
            entry.digest.withUnsafeBytes { hasher.update(bufferPointer: $0) }
        }
        return Hex.encode(hasher.finalize())
    }

    /// Walks `directory` strictly through file descriptors (`open`/`openat` with `O_NOFOLLOW`) so symbolic
    /// links and special files are refused without TOCTOU races, streaming each regular file in 64 KB chunks
    /// while enforcing `maxFileCount` and `maxTotalBytes`.
    private static func walkDirectory(
        _ directory: URL,
        skipping skipped: (String) -> Bool,
        onFile: (
            _ relativePath: String,
            _ isExecutable: Bool,
            _ expectedSize: Int,
            _ readChunks: ((UnsafeRawBufferPointer) -> Void) throws -> Void
        ) throws -> Void
    ) throws {
        var rootPath = directory.path(percentEncoded: false)
        while rootPath.count > 1 && rootPath.hasSuffix("/") {
            rootPath.removeLast()
        }
        let rootFD = open(rootPath, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard rootFD >= 0 else {
            let err = errno
            if err == ELOOP || err == ENOTDIR {
                throw ModPayloadError("\(rootPath): mods may contain only regular files and folders")
            }
            throw ModPayloadError("cannot read \(rootPath): \(String(cString: strerror(err)))")
        }

        var fileCount = 0
        var totalBytes = 0

        try withUnsafeTemporaryAllocation(of: UInt8.self, capacity: 64 * 1024) { buffer in
            guard let base = buffer.baseAddress else {
                close(rootFD)
                return
            }

            func visitDirectory(fd dirFD: Int32, prefix: String) throws {
                guard let dir = fdopendir(dirFD) else {
                    let err = errno
                    close(dirFD)
                    let location = prefix.isEmpty ? rootPath : prefix
                    throw ModPayloadError("cannot read \(location): \(String(cString: strerror(err)))")
                }
                defer { closedir(dir) }

                while true {
                    errno = 0
                    guard let entry = readdir(dir) else {
                        let err = errno
                        if err != 0 {
                            let location = prefix.isEmpty ? rootPath : prefix
                            throw ModPayloadError("cannot read \(location): \(String(cString: strerror(err)))")
                        }
                        break
                    }
                    let nameLength = Int(entry.pointee.d_namlen)
                    guard let name = withUnsafeBytes(of: entry.pointee.d_name, { raw in
                        String(bytes: raw.prefix(nameLength), encoding: .utf8)
                    }) else {
                        let location = prefix.isEmpty ? rootPath : prefix
                        throw ModPayloadError("cannot read \(location): filename is not valid UTF-8")
                    }
                    if name == "." || name == ".." { continue }

                    let relative = prefix.isEmpty ? name : "\(prefix)/\(name)"
                    if skipped(relative) { continue }

                    var entryInfo = stat()
                    guard fstatat(dirFD, name, &entryInfo, AT_SYMLINK_NOFOLLOW) == 0 else {
                        throw ModPayloadError("cannot read \(relative): \(String(cString: strerror(errno)))")
                    }

                    switch entryInfo.st_mode & S_IFMT {
                    case S_IFDIR:
                        let subFD = openat(dirFD, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                        guard subFD >= 0 else {
                            let err = errno
                            if err == ELOOP || err == ENOTDIR {
                                throw ModPayloadError("\(relative): mods may contain only regular files and folders")
                            }
                            throw ModPayloadError("cannot read \(relative): \(String(cString: strerror(err)))")
                        }
                        try visitDirectory(fd: subFD, prefix: relative)
                    case S_IFREG:
                        if name == ".DS_Store" { continue }
                        let fileFD = openat(dirFD, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
                        guard fileFD >= 0 else {
                            let err = errno
                            if err == ELOOP {
                                throw ModPayloadError("\(relative): mods may contain only regular files and folders")
                            }
                            throw ModPayloadError("cannot read \(relative): \(String(cString: strerror(err)))")
                        }
                        defer { close(fileFD) }

                        var fileInfo = stat()
                        guard fstat(fileFD, &fileInfo) == 0 else {
                            throw ModPayloadError("cannot read \(relative): \(String(cString: strerror(errno)))")
                        }
                        guard fileInfo.st_mode & S_IFMT == S_IFREG else {
                            throw ModPayloadError("\(relative): mods may contain only regular files and folders")
                        }
                        let fileFlags = fcntl(fileFD, F_GETFL)
                        if fileFlags >= 0, (fileFlags & O_NONBLOCK) != 0 {
                            _ = fcntl(fileFD, F_SETFL, fileFlags & ~O_NONBLOCK)
                        }
                        guard fileCount < Self.maxFileCount else {
                            throw ModPayloadError("a mod may contain at most \(Self.maxFileCount) files")
                        }
                        guard fileInfo.st_size >= 0, let expectedSize = Int(exactly: fileInfo.st_size) else {
                            throw ModPayloadError("the mod is too large")
                        }
                        let (projectedTotal, projectedOverflow) = totalBytes.addingReportingOverflow(expectedSize)
                        guard !projectedOverflow, projectedTotal <= Self.maxTotalBytes else {
                            throw ModPayloadError("the mod is too large")
                        }
                        fileCount += 1
                        let isExecutable = (fileInfo.st_mode & 0o111) != 0

                        try onFile(relative, isExecutable, expectedSize) { consume in
                            while true {
                                let count = Darwin.read(fileFD, base, buffer.count)
                                if count > 0 {
                                    let (nextTotal, overflow) = totalBytes.addingReportingOverflow(count)
                                    guard !overflow, nextTotal <= Self.maxTotalBytes else {
                                        throw ModPayloadError("the mod is too large")
                                    }
                                    totalBytes = nextTotal
                                    consume(UnsafeRawBufferPointer(start: base, count: count))
                                } else if count == 0 {
                                    break
                                } else if errno != EINTR {
                                    throw ModPayloadError("cannot read \(relative): \(String(cString: strerror(errno)))")
                                }
                            }
                        }
                    default:
                        throw ModPayloadError("\(relative): mods may contain only regular files and folders")
                    }
                }
            }

            try visitDirectory(fd: rootFD, prefix: "")
        }
    }

    private static func validatePaths(_ paths: some Collection<String>) throws {
        // The default macOS file system is case-insensitive: two such paths would silently become one file.
        var seen: Set<String> = []
        seen.reserveCapacity(paths.count)
        for path in paths {
            guard isSafeRelativePath(path) else {
                throw ModPayloadError("unsafe path in mod: \(path)")
            }
            guard seen.insert(path.lowercased()).inserted else {
                throw ModPayloadError("paths differ only by case: \(path)")
            }
        }
        for path in paths {
            var parent = path
            while let slash = parent.lastIndex(of: "/") {
                parent = String(parent[..<slash])
                guard !seen.contains(parent.lowercased()) else {
                    throw ModPayloadError("\(parent) is both a file and a directory")
                }
            }
        }
    }

    public var manifestData: Data {
        files[ModManifest.fileName] ?? Data()
    }

    /// SHA-256 over every path, its executable flag and its contents, as lowercase hex.
    public var digest: String {
        var hasher = SHA256()
        for path in files.keys.sorted() {
            // Paths cannot contain NUL, so the separator keeps the encoding unambiguous.
            var key = path
            key.withUTF8 { hasher.update(bufferPointer: UnsafeRawBufferPointer($0)) }
            var separator: (UInt8, UInt8) = (0, executables.contains(path) ? 1 : 0)
            withUnsafeBytes(of: &separator) { hasher.update(bufferPointer: $0) }
            SHA256.hash(data: files[path] ?? Data()).withUnsafeBytes { hasher.update(bufferPointer: $0) }
        }
        return Hex.encode(hasher.finalize())
    }

    /// A relative path that stays inside the mod: no absolute paths, no `.`/`..`, no control characters.
    public static func isSafeRelativePath(_ path: String) -> Bool {
        guard !path.isEmpty, path.utf8.count <= 512, !path.hasPrefix("/") else { return false }
        return path.split(separator: "/", omittingEmptySubsequences: false).allSatisfy { component in
            !component.isEmpty && component != "." && component != ".." && component.utf8.count <= 255
                && !component.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7F || $0 == "\\" }
        }
    }
}
