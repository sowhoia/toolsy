import CryptoKit
import Foundation
import ToolsyShared

/// The three package forms of MOD_FORMAT.md ("Packaging"): a `.toolsymod` zip, a folder, a lone `.json` manifest.
/// Installation and `toolsy-mod` run exactly the same checks through `read`.
public enum ModPackage {
    /// Runs every check installation runs and returns the manifest.
    public static func validate(_ package: URL) async throws -> ModManifest {
        let scratch = try temporaryDirectory(appropriateFor: nil)
        defer { remove(scratch) }
        return try await read(package, scratch: scratch).manifest
    }

    /// Validates `folder`, then writes it to `archive` as a zip with `mod.json` at the root, without
    /// `.DS_Store` files, with executable bits preserved, and the same bytes for the same files. An existing
    /// `archive` is replaced; it must be a `.toolsymod` file, so a mistyped `-o` never replaces a folder or
    /// some other file of the author's.
    /// With `signingKey` the archive also holds `.toolsy-signature`, the key's signature of the files.
    public static func pack(_ folder: URL, to archive: URL, signingKey: Curve25519.Signing.PrivateKey? = nil) async throws -> ModManifest {
        guard isDirectory(folder) else {
            throw EngineError("\(folder.lastPathComponent) is not a folder")
        }
        guard archive.pathExtension.lowercased() == ToolsyPaths.modFileExtension else {
            throw EngineError("\(archive.lastPathComponent) is not a .\(ToolsyPaths.modFileExtension) file name")
        }
        var info = stat()
        if lstat(archive.path(percentEncoded: false), &info) == 0, info.st_mode & S_IFMT != S_IFREG {
            throw EngineError("\(archive.lastPathComponent) exists and is not a file")
        }
        // Next to the archive, so the finished zip can be moved into place atomically.
        let scratch = try temporaryDirectory(appropriateFor: archive.deletingLastPathComponent())
        defer { remove(scratch) }
        let (manifest, payload, _) = try await read(folder, scratch: scratch)
        let contents = scratch.appending(path: "contents", directoryHint: .isDirectory)
        try write(payload, to: contents)
        var paths = payload.files.keys.sorted()
        if let signingKey {
            let signatureURL = contents.appending(path: ModSignature.fileName)
            try ModSignature.file(signing: payload.digest, with: signingKey).write(to: signatureURL)
            try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: signatureURL.path(percentEncoded: false))
            paths.append(ModSignature.fileName)
        }
        let zip = scratch.appending(path: "mod.zip")
        try await writeArchive(paths, from: contents, to: zip, failure: "\(archive.lastPathComponent) could not be written")
        try place(zip, at: archive)
        return manifest
    }

    /// Writes `payload`, already materialised in `contents`, so that the same files always give the same
    /// archive and anyone can check a published one against its sources: entries in path order, no folder
    /// entries, no owners or extra timestamps (`-X`), and one fixed date. Zip keeps that date as local time,
    /// so zip is told it is in UTC.
    private static func writeArchive(_ paths: [String], from contents: URL, to archive: URL, failure: String) async throws {
        let fixedDate = Date(timeIntervalSinceReferenceDate: 0)
        for path in paths {
            try FileManager.default.setAttributes([.modificationDate: fixedDate], ofItemAtPath: contents.appending(path: path).path(percentEncoded: false))
        }
        let result = try await ProcessRunner.run(ProcessRunner.Request(
            executable: URL(filePath: "/usr/bin/zip"),
            arguments: ["-X", "-D", "-q", "-@", archive.path(percentEncoded: false)],
            environment: ["TZ": "UTC0"],
            currentDirectory: contents,
            stdin: Data(paths.map { $0 + "\n" }.joined().utf8),
            timeout: 60
        ))
        guard result.succeeded else {
            throw EngineError("\(failure): \(lastNonEmptyLine(result.stderr) ?? "zip exited with status \(result.exitCode)")")
        }
    }

    /// What lies around in an author's working folder but is never part of the mod: version control
    /// metadata, and packed mods, such as the previous `toolsy-mod pack` written into that folder.
    static func isAuthoringLeftover(_ relativePath: String) -> Bool {
        let components = relativePath.split(separator: "/")
        guard let name = components.last else { return false }
        return (components.count == 1 && [".git", ".hg", ".svn"].contains(name))
            || name.lowercased().hasSuffix(".\(ToolsyPaths.modFileExtension)")
    }

    /// Reads a package and checks it completely: manifest, templates and expressions, file rules, programs.
    /// `scratch` is an empty directory the package may be unpacked into.
    static func read(_ package: URL, scratch: URL) async throws -> (manifest: ModManifest, payload: ModPayload, signature: ModSignature?) {
        let payload: ModPayload
        var signature: ModSignature?
        if isDirectory(package) {
            // A folder is never signed; a signature left in one (an archive unpacked by hand) vouches for nothing.
            payload = try ModPayload(directory: package, skipping: { isAuthoringLeftover($0) || $0 == ModSignature.fileName })
        } else {
            switch package.pathExtension.lowercased() {
            case ToolsyPaths.modFileExtension:
                (payload, signature) = try await unpack(package, into: scratch.appending(path: "unpacked", directoryHint: .isDirectory))
            case "json":
                payload = try ModPayload(files: [ModManifest.fileName: Data(contentsOf: package)], executables: [])
            default:
                throw EngineError("\(package.lastPathComponent) is not a mod: expected a .\(ToolsyPaths.modFileExtension) file, a folder or a .json manifest")
            }
        }
        let manifest = try ModManifest.load(from: payload.manifestData)
        try manifest.validateTemplatesAndExpressions()
        try manifest.validatePrograms(in: payload)
        return (manifest, payload, signature)
    }

    /// Unpacks and checks `package` into a new staging directory next to `modsDirectory`; the checked copy
    /// is at `<staging>/mod/`, and `payload` holds the same bytes. Nothing is left behind when a check fails.
    static func stage(_ package: URL, nextTo modsDirectory: URL) async throws -> (manifest: ModManifest, payload: ModPayload, signature: ModSignature?, staging: URL) {
        let staging = try temporaryDirectory(appropriateFor: modsDirectory)
        do {
            let (manifest, payload, signature) = try await read(package, scratch: staging)
            remove(staging.appending(path: "unpacked", directoryHint: .isDirectory))
            try write(payload, to: PreparedInstall.modDirectory(in: staging))
            return (manifest, payload, signature, staging)
        } catch {
            remove(staging)
            throw error
        }
    }

    /// Materialises a payload in a new directory. Writing the checked bytes, rather than copying the source,
    /// guarantees that what is installed is exactly what was validated.
    static func write(_ payload: ModPayload, to directory: URL) throws {
        let files = FileManager.default
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        var createdDirectories: Set<String> = [directory.path(percentEncoded: false)]
        for (path, data) in payload.files {
            let file = directory.appending(path: path)
            let location = file.path(percentEncoded: false)
            let parent = file.deletingLastPathComponent()
            let parentPath = parent.path(percentEncoded: false)
            if createdDirectories.insert(parentPath).inserted {
                try files.createDirectory(at: parent, withIntermediateDirectories: true)
            }
            try data.write(to: file)
            try files.setAttributes([.posixPermissions: payload.executables.contains(path) ? 0o755 : 0o644], ofItemAtPath: location)
            // The user chose to install this code; with the flag macOS refuses to run downloaded programs.
            guard removexattr(location, "com.apple.quarantine", XATTR_NOFOLLOW) == 0 || errno == ENOATTR else {
                throw EngineError("cannot clear the quarantine flag of \(path): \(String(cString: strerror(errno)))")
            }
        }
    }

    /// A new empty directory on the volume of `target` (the temporary directory when nil), so that what is
    /// built in it can be renamed into place.
    static func temporaryDirectory(appropriateFor target: URL?) throws -> URL {
        let files = FileManager.default
        guard let target else {
            let directory = files.temporaryDirectory.appending(path: "toolsy-\(UUID().uuidString)", directoryHint: .isDirectory)
            try files.createDirectory(at: directory, withIntermediateDirectories: true)
            return directory
        }
        try files.createDirectory(at: target, withIntermediateDirectories: true)
        return try files.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: target, create: true)
    }

    /// Removes a temporary directory, if it is still there. A failure only leaves clutter in a temporary
    /// location, so it is logged, not thrown.
    static func remove(_ temporary: URL) {
        do {
            try FileManager.default.removeItem(at: temporary)
        } catch let error as CocoaError where error.code == .fileNoSuchFile {
            return
        } catch {
            logger.error("could not remove temporary folder: \(error.localizedDescription)")
        }
    }

    /// Moves `item` to `destination`, atomically replacing what is there.
    static func place(_ item: URL, at destination: URL) throws {
        let files = FileManager.default
        if files.fileExists(atPath: destination.path(percentEncoded: false)) {
            _ = try files.replaceItemAt(destination, withItemAt: item, options: .usingNewMetadataOnly)
        } else {
            try files.moveItem(at: item, to: destination)
        }
    }

    private static func unpack(_ archive: URL, into directory: URL) async throws -> (payload: ModPayload, signature: ModSignature?) {
        let name = archive.lastPathComponent
        try await checkDeclaredSize(of: archive)
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask {
                try await ditto(["-x", "-k", archive.path(percentEncoded: false), directory.path(percentEncoded: false)],
                                failure: "\(name) could not be unpacked")
            }
            // What an archive declares is its author's word, and `ditto` writes whatever the data really holds.
            // Unpacking is therefore watched and stopped as soon as it outgrows a mod, long before the disk fills.
            group.addTask {
                while true {
                    try await Task.sleep(for: .milliseconds(50))
                    guard holdsNoMoreThanAMod(directory) else {
                        throw EngineError("\(name) unpacks to more than a mod may hold")
                    }
                }
            }
            // Whichever ends first decides: `ditto` finishing, or the watch refusing. Leaving the group stops the other.
            defer { group.cancelAll() }
            try await group.next()
        }
        let root = try modRoot(in: directory)
        let payload = try ModPayload(directory: root, skipping: { $0 == ModSignature.fileName })
        let signatureFile = root.appending(path: ModSignature.fileName)
        var info = stat()
        guard lstat(signatureFile.path(percentEncoded: false), &info) == 0 else { return (payload, nil) }
        guard info.st_mode & S_IFMT == S_IFREG, info.st_size <= ModSignature.maxFileSize else {
            throw EngineError("\(ModSignature.fileName) in \(name) is not a signature")
        }
        return (payload, try ModSignature.verify(Data(contentsOf: signatureFile), digest: payload.digest))
    }

    /// Whether what has been unpacked into `directory` so far stays within the limits of a mod.
    private static func holdsNoMoreThanAMod(_ directory: URL) -> Bool {
        // A directory that is not there yet holds nothing.
        guard let entries = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: [.fileSizeKey, .isDirectoryKey]) else { return true }
        let maxEntries = ModPayload.maxFileCount * 2
        var totalEntries = 0, fileCount = 0, byteCount = 0
        for case let entry as URL in entries {
            totalEntries += 1
            guard totalEntries <= maxEntries else { return false }
            // An entry that vanished or cannot be read counts as empty here; `ModPayload` reads everything strictly afterwards.
            let values = try? entry.resourceValues(forKeys: [.fileSizeKey, .isDirectoryKey])
            // The limit is on files, as `ModPayload` counts them; folders hold nothing of their own.
            guard values?.isDirectory != true else { continue }
            fileCount += 1
            byteCount += values?.fileSize ?? 0
            guard fileCount <= ModPayload.maxFileCount, byteCount <= ModPayload.maxTotalBytes else { return false }
        }
        return true
    }

    /// Turns away an archive whose own directory declares more than a mod may hold, unsafe paths, or
    /// symlinks/special files, before anything is written. The declaration can be false, so `unpack` also
    /// watches what is really written.
    private static func checkDeclaredSize(of archive: URL) async throws {
        let name = archive.lastPathComponent
        let path = archive.path(percentEncoded: false)
        guard FileManager.default.isReadableFile(atPath: path) else {
            throw EngineError("\(name) cannot be read")
        }
        // zipinfo treats `*`, `?`, `[...]`, and `\` in its archive argument as glob wildcards; inspect
        // through a wildcard-free symlink in a private directory so sibling files cannot fool it.
        let linkDirectory = try temporaryDirectory(appropriateFor: nil)
        defer { remove(linkDirectory) }
        let safeArchive = linkDirectory.appending(path: "archive.zip")
        try FileManager.default.createSymbolicLink(at: safeArchive, withDestinationURL: archive.standardizedFileURL)
        let inspectPath = safeArchive.path(percentEncoded: false)

        let totalsRequest = ProcessRunner.Request(
            executable: URL(filePath: "/usr/bin/zipinfo"), arguments: ["-t", inspectPath]
        )
        // zipinfo counts every entry. The limit is on files, as `ModPayload` counts them, so folder entries and
        // the resource forks Finder's Compress adds under `__MACOSX/` are not counted against it.
        let listingRequest = ProcessRunner.Request(
            executable: URL(filePath: "/usr/bin/zipinfo"), arguments: ["-s", "-T", inspectPath], outputLimit: 4 * 1024 * 1024
        )
        async let totalsRun = ProcessRunner.run(totalsRequest)
        async let listingRun = ProcessRunner.run(listingRequest)
        let (result, listing) = try await (totalsRun, listingRun)
        guard result.succeeded, listing.succeeded else {
            throw EngineError("\(name) is not a zip archive")
        }
        guard result.stdout.count < totalsRequest.outputLimit, listing.stdout.count < listingRequest.outputLimit else {
            throw EngineError("\(name) declares more entries than a mod may hold")
        }
        // "3 files, 377708 bytes uncompressed, 105668 bytes compressed:  72.0%"
        guard let totals = String(decoding: result.stdout, as: UTF8.self).firstMatch(of: /(\d+) files?, (\d+) bytes uncompressed/),
              let declaredEntryCount = Int(totals.1),
              let byteCount = Int(totals.2) else {
            throw EngineError("\(name) is not a zip archive")
        }
        let maxEntries = ModPayload.maxFileCount * 2
        guard declaredEntryCount <= maxEntries, byteCount <= ModPayload.maxTotalBytes else {
            throw EngineError("\(name) declares \(declaredEntryCount) entries and \(byteCount) bytes, more than a mod may hold")
        }
        var lines = String(decoding: listing.stdout, as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: false)
        if lines.last?.isEmpty == true {
            lines.removeLast()
        }
        let entryEnd = lines.count - 1
        let entryStart = entryEnd - declaredEntryCount
        guard entryStart >= 1,
              let headerMatch = lines[entryStart - 1].firstMatch(of: /Zip file size: \d+ bytes, number of entries: (\d+)$/),
              Int(headerMatch.1) == declaredEntryCount else {
            throw EngineError("\(name) is not a zip archive")
        }
        var fileCount = 0
        for line in lines[entryStart..<entryEnd] {
            guard let (mode, entryPath) = parseZipInfoLine(line) else {
                throw EngineError("\(name) is not a zip archive")
            }
            guard isAllowedZipMode(mode) else {
                throw EngineError("\(name): archive may contain only regular files and folders")
            }
            guard isSafeArchivePath(entryPath) else {
                throw EngineError("\(name): unsafe path in archive: \(entryPath)")
            }
            if !entryPath.hasPrefix("__MACOSX/"), !entryPath.hasSuffix("/"), mode.first != "d" {
                fileCount += 1
            }
        }
        guard fileCount <= ModPayload.maxFileCount else {
            throw EngineError("\(name) declares \(fileCount) files and \(byteCount) bytes, more than a mod may hold")
        }
    }

    private static func parseZipInfoLine(_ line: Substring) -> (mode: Substring, path: String)? {
        guard let match = line.firstMatch(of: /^(\S+)\s+\S+\s+\S+\s+\d+\s+\S+\s+\S+\s+\d{8}\.\d{6} (.+)$/) else {
            return nil
        }
        return (match.1, String(match.2))
    }

    private static func isAllowedZipMode(_ mode: Substring) -> Bool {
        guard let type = mode.first else { return false }
        return type == "-" || type == "d" || type == "?"
    }

    private static func isSafeArchivePath(_ entryPath: String) -> Bool {
        guard !entryPath.isEmpty, !entryPath.hasPrefix("/"), !entryPath.contains("\\") else {
            return false
        }
        let trimmed = entryPath.hasSuffix("/") ? entryPath.dropLast() : entryPath[...]
        guard !trimmed.isEmpty else { return false }
        return trimmed.split(separator: "/", omittingEmptySubsequences: false).allSatisfy { component in
            !component.isEmpty && component != ".."
        }
    }

    /// `mod.json` at the root of the archive, or inside its single top-level folder.
    private static func modRoot(in directory: URL) throws -> URL {
        let entries = try FileManager.default.contentsOfDirectory(atPath: directory.path(percentEncoded: false))
            .filter { $0 != ".DS_Store" && $0 != "__MACOSX" }
        if entries.contains(ModManifest.fileName) {
            return directory
        }
        // A link would make the payload read files from outside the archive.
        if entries.count == 1, case let folder = directory.appending(path: entries[0], directoryHint: .isDirectory),
           isDirectory(folder),
           FileManager.default.fileExists(atPath: folder.appending(path: ModManifest.fileName).path(percentEncoded: false)) {
            return folder
        }
        throw EngineError("the archive has no \(ModManifest.fileName) at its root or inside a single top-level folder")
    }

    private static func ditto(_ arguments: [String], failure: String) async throws {
        let result = try await ProcessRunner.run(ProcessRunner.Request(
            executable: URL(filePath: "/usr/bin/ditto"), arguments: arguments, timeout: 60
        ))
        guard result.succeeded else {
            throw EngineError("\(failure): \(lastNonEmptyLine(result.stderr) ?? "ditto exited with status \(result.exitCode)")")
        }
    }

    /// A real directory; symbolic links are not followed.
    static func isDirectory(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path(percentEncoded: false), &info) == 0 && info.st_mode & S_IFMT == S_IFDIR
    }
}

/// A mod unpacked and checked, waiting for the user's confirmation.
/// Finish it with `ModStore.commitInstall` or throw it away with `ModStore.discardInstall`.
public struct PreparedInstall: Sendable {
    public let manifest: ModManifest
    /// A mod with the same id is installed; it will be replaced and keep its settings.
    public let replacesInstalledMod: Bool
    /// The manifest of the installed mod being replaced, when it is loaded.
    public let installedManifest: ModManifest?
    /// The key that signed this package; nil when it is not signed.
    public let signature: ModSignature?
    /// The key that signed the copy installed under this id, when that copy came signed.
    public let installedSignature: ModSignature?
    /// Temporary directory on the volume of the mods folder; holds the checked copy under `mod/`.
    let staging: URL
    /// For a mod with privileged commands: the checked bytes themselves, which is what the helper is asked
    /// to approve. `manifest` was read from them, so the user confirms exactly what will run as root,
    /// whatever happens to the files on disk in between.
    let approval: ModPayload?

    /// Version of the installed mod being replaced, when it is loaded.
    public var installedVersion: String? {
        installedManifest?.version
    }

    /// The installed copy was signed, and this package is signed by another key or not at all: it may not come
    /// from the same author, and the confirmation says so.
    public var signerChanged: Bool {
        installedSignature != nil && signature != installedSignature
    }

    /// Commands that will run as root, sorted; the confirmation lists them.
    public var privilegedCommands: [String] {
        manifest.commands.filter(\.value.privileged).keys.sorted()
    }

    var modDirectory: URL {
        Self.modDirectory(in: staging)
    }

    static func modDirectory(in staging: URL) -> URL {
        staging.appending(path: "mod", directoryHint: .isDirectory)
    }
}
