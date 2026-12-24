import Darwin
import Foundation
import ToolsyEngine
import ToolsyShared

func absolute(_ argument: String) -> URL {
    URL(filePath: argument, relativeTo: .currentDirectory()).absoluteURL.standardizedFileURL
}

func printError(_ message: String) {
    FileHandle.standardError.write(Data((message + "\n").utf8))
}

/// Pretty-printed with sorted keys, so the output is stable from run to run.
func printJSON(_ value: some Encodable) throws {
    print(try value.encodeJSON(pretty: true))
}

/// Determines the default `<id>.toolsymod` output path from `mod.json` without reading or validating the
/// whole folder twice before `ModPackage.pack`.
private func defaultArchiveURL(for folder: URL) throws -> URL {
    var folderInfo = stat()
    guard lstat(folder.path(percentEncoded: false), &folderInfo) == 0,
          folderInfo.st_mode & S_IFMT == S_IFDIR else {
        throw EngineError("\(folder.lastPathComponent) is not a folder")
    }
    let manifestPath = folder.appending(path: ModManifest.fileName).path(percentEncoded: false)
    let descriptor = open(manifestPath, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
    guard descriptor >= 0 else {
        if errno == ELOOP {
            throw ModPayloadError("\(ModManifest.fileName): mods may contain only regular files and folders")
        }
        if errno == ENOENT {
            throw ModPayloadError("\(ModManifest.fileName) is missing")
        }
        throw ModPayloadError("cannot read \(ModManifest.fileName): \(String(cString: strerror(errno)))")
    }
    defer { close(descriptor) }
    var fileInfo = stat()
    guard fstat(descriptor, &fileInfo) == 0 else {
        throw ModPayloadError("cannot read \(ModManifest.fileName): \(String(cString: strerror(errno)))")
    }
    guard fileInfo.st_mode & S_IFMT == S_IFREG else {
        throw ModPayloadError("\(ModManifest.fileName): mods may contain only regular files and folders")
    }
    let flags = fcntl(descriptor, F_GETFL)
    if flags >= 0, (flags & O_NONBLOCK) != 0 {
        _ = fcntl(descriptor, F_SETFL, flags & ~O_NONBLOCK)
    }
    guard fileInfo.st_size >= 0, fileInfo.st_size <= ModPayload.maxTotalBytes else {
        throw ModPayloadError("the mod is too large")
    }
    var data = Data()
    data.reserveCapacity(min(Int(fileInfo.st_size), 1024 * 1024))
    try withUnsafeTemporaryAllocation(of: UInt8.self, capacity: 64 * 1024) { buffer in
        guard let base = buffer.baseAddress else { return }
        while true {
            let count = Darwin.read(descriptor, base, buffer.count)
            if count > 0 {
                guard data.count + count <= ModPayload.maxTotalBytes else {
                    throw ModPayloadError("the mod is too large")
                }
                data.append(base, count: count)
            } else if count == 0 {
                break
            } else if errno != EINTR {
                throw ModPayloadError("cannot read \(ModManifest.fileName): \(String(cString: strerror(errno)))")
            }
        }
    }
    struct ManifestID: Decodable { let id: String }
    if let decoded = try? JSONValue.decode(ManifestID.self, from: data), ModManifest.isValidID(decoded.id) {
        return absolute("\(decoded.id).\(ToolsyPaths.modFileExtension)")
    }
    let manifest = try ModManifest.load(from: data)
    return absolute("\(manifest.id).\(ToolsyPaths.modFileExtension)")
}

/// Runs the command named by the first argument and returns the exit status.
func perform(_ arguments: [String]) async throws -> Int32 {
    guard let command = arguments.first else {
        printError(Usage.overview)
        return 2
    }
    let rest = arguments.dropFirst()
    switch command {
    case "new":
        return try NewCommand(Arguments(rest, command: command, options: ["--template", "--name", "-o"])).run()
    case "validate":
        let arguments = try Arguments(rest, command: command, switches: ["--json"])
        let package = try arguments.positionals(1...1, "a mod: a folder, a .toolsymod file or a manifest.json")[0]
        return try await validate(absolute(package), json: arguments.has("--json"))
    case "run":
        let arguments = try Arguments(rest, command: command, options: RunCommand.options, switches: ["--as-user", "--json"])
        return try await RunCommand(arguments).run()
    case "preview":
        let arguments = try Arguments(rest, command: command, options: ["--state", "--language"])
        return try await PreviewCommand(arguments).run()
    case "keygen":
        let file = absolute(try Arguments(rest, command: command).positionals(1...1, "a file to write the key to")[0])
        print("OK \(try ModSigningKey.generate(at: file).fingerprint)")
        return 0
    case "pack":
        let arguments = try Arguments(rest, command: command, options: ["-o", "--sign"])
        let folder = absolute(try arguments.positionals(1...1, "a mod folder")[0])
        let archive = if let output = arguments.value("-o") {
            absolute(output)
        } else {
            try defaultArchiveURL(for: folder)
        }
        let key = try arguments.value("--sign").map { try ModSigningKey.load(from: absolute($0)) }
        let manifest = try await ModPackage.pack(folder, to: archive, signingKey: key)
        print("OK \(manifest.id) \(manifest.version) \(archive.path(percentEncoded: false))")
        if let key {
            print("signed with key \(ModSignature(publicKey: key.publicKey.rawRepresentation).fingerprint)")
        }
        return 0
    case "--version":
        _ = try Arguments(rest, command: command).positionals(0...0, "")
        print("toolsy-mod \(ToolsyVersion.current)")
        return 0
    case "help", "--help", "-h":
        let topic = try Arguments(rest, command: "help").positionals(0...1, "")
        guard let name = topic.first else {
            print(Usage.overview)
            return 0
        }
        guard Usage.commands.contains(name) else {
            throw UsageError(message: "there is no command \"\(name)\"", command: nil)
        }
        print(Usage.text(of: name))
        return 0
    default:
        throw UsageError(message: "unknown command \"\(command)\"", command: nil)
    }
}

/// `validate`: "OK <id> <version>" and warnings on standard error, or one JSON object.
func validate(_ package: URL, json: Bool) async throws -> Int32 {
    struct Valid: Encodable {
        let ok = true
        let id, version, name: String
        let commands, privilegedCommands, widgets, languages, warnings: [String]
        let signer: String?
    }
    struct Invalid: Encodable {
        let ok = false
        let error: String
    }
    let manifest: ModManifest, warnings: [String], signature: ModSignature?
    do {
        (manifest, warnings, signature) = try await ModPackage.inspect(package)
    } catch where json {
        try printJSON(Invalid(error: error.localizedDescription))
        return 1
    }
    if json {
        try printJSON(Valid(
            id: manifest.id, version: manifest.version, name: manifest.name,
            commands: manifest.commands.keys.sorted(),
            privilegedCommands: manifest.commands.filter(\.value.privileged).keys.sorted(),
            widgets: manifest.widgets.map(\.id),
            languages: manifest.localizations.keys.sorted(),
            warnings: warnings,
            signer: signature?.fingerprint
        ))
    } else {
        print("OK \(manifest.id) \(manifest.version)")
        if let signature {
            print("signed with key \(signature.fingerprint)")
        }
        warnings.forEach { printError("warning: \($0)") }
    }
    return 0
}

do {
    exit(try await perform(Array(CommandLine.arguments.dropFirst())))
} catch let error as UsageError {
    printError("toolsy-mod: \(error.message)")
    printError(error.command.map { "\(Usage.synopsis(of: $0))\nRun \"toolsy-mod help \($0)\" for details." } ?? Usage.overview)
    exit(2)
} catch {
    printError(error.localizedDescription)
    exit(1)
}
