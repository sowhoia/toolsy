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
    var isDirectory: ObjCBool = false
    guard FileManager.default.fileExists(atPath: folder.path(percentEncoded: false), isDirectory: &isDirectory),
          isDirectory.boolValue else {
        throw EngineError("\(folder.lastPathComponent) is not a folder")
    }
    let manifestURL = folder.appending(path: ModManifest.fileName)
    guard let data = try? Data(contentsOf: manifestURL) else {
        throw ModPayloadError("\(ModManifest.fileName) is missing")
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
