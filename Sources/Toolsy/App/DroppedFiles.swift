import Foundation

/// What files dropped on Toolsy are for: mods are installed, everything else is put on the shelf.
struct DroppedFiles {
    private(set) var mods: [URL] = []
    private(set) var others: [URL] = []

    init(_ urls: [URL]) {
        for url in urls where url.isFileURL {
            if Self.isMod(url) { mods.append(url) } else { others.append(url) }
        }
    }

    /// A packed mod, or a folder or manifest an author works on.
    private static func isMod(_ url: URL) -> Bool {
        if url.pathExtension.lowercased() == "toolsymod" || url.lastPathComponent == "mod.json" { return true }
        return FileManager.default.fileExists(atPath: url.appending(path: "mod.json").path(percentEncoded: false))
    }
}
