import Foundation
import System
import UniformTypeIdentifiers

nonisolated struct ShelfItem: Codable, Identifiable, Equatable, Sendable {
    var id = UUID()
    var url: URL
    var bookmark: Data?
    var bytes: Int64?
    var modified: Date?
    var folder = false
    var missing = false

    var name: String { url.lastPathComponent }
    var type: UTType? { folder ? .folder : UTType(filenameExtension: url.pathExtension) }
    var picture: Bool { type?.conforms(to: .image) == true }
    var canMerge: Bool { type == .pdf || picture }
    var symbol: String {
        if missing { return "exclamationmark.triangle" }
        if folder { return "folder.fill" }
        if picture { return "photo" }
        if type == .pdf { return "doc.richtext" }
        if url.pathExtension == "webloc" { return "link" }
        if type?.conforms(to: .archive) == true { return "doc.zipper" }
        return "doc.text"
    }
}

nonisolated struct ShelfFiles: Sendable {
    struct Bookmarks: Sendable {
        var create: @Sendable (URL) throws -> Data
        var resolve: @Sendable (Data, inout Bool) throws -> URL

        static let live = Self(create: { try $0.bookmarkData() }, resolve: { data, stale in
            try URL(resolvingBookmarkData: data, options: [.withoutUI, .withoutMounting],
                    relativeTo: nil, bookmarkDataIsStale: &stale)
        })
    }

    let root: URL
    let simulated: Bool
    var bookmarks = Bookmarks.live
    var folder: URL { root.appending(path: "Shelf", directoryHint: .isDirectory) }
    var file: URL { root.appending(path: "Shelf.json") }

    /// A scratch file never carries a bookmark, including one copied in from another run.
    func permits(_ url: URL) -> Bool {
        guard url.isFileURL else { return false }
        if !simulated { return true }
        return (url.host() ?? "").isEmpty && url.deletingLastPathComponent().path == folder.path &&
            url.standardizedFileURL.deletingLastPathComponent().path == folder.standardizedFileURL.path
    }

    @concurrent func refreshed(_ items: [ShelfItem]) async throws -> [ShelfItem] {
        try items.map { item in
            try Task.checkCancellation()
            return resolve(item)
        }
    }

    func resolve(_ old: ShelfItem) -> ShelfItem {
        var item = old
        do {
            var stale = false
            if !simulated, let bookmark = item.bookmark {
                item.url = try bookmarks.resolve(bookmark, &stale)
            }
            if stale { item.bookmark = nil }
            return try describe(item)
        } catch {
            item.bookmark = old.bookmark
            item.missing = true
            item.bytes = nil
            return item
        }
    }

    /// Where a file is now. It may have been moved or renamed since the shelf last looked.
    func locate(_ item: ShelfItem) throws -> URL {
        guard !simulated, let bookmark = item.bookmark else { return item.url }
        var stale = false
        return try bookmarks.resolve(bookmark, &stale)
    }

    func describe(_ source: ShelfItem) throws -> ShelfItem {
        var item = source
        item.url.removeAllCachedResourceValues()
        let url = item.url
        guard permits(url) else { throw CocoaError(.fileReadNoPermission) }
        if simulated {
            guard try folder.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false,
                  try url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false else {
                throw CocoaError(.fileReadNoPermission)
            }
        } else if item.bookmark == nil {
            item.bookmark = try bookmarks.create(url)
        }
        let values = try url.resourceValues(forKeys: [.fileSizeKey, .isDirectoryKey, .contentModificationDateKey])
        item.missing = false
        item.folder = values.isDirectory == true
        item.modified = values.contentModificationDate
        if item.folder {
            if !source.folder || item.modified != source.modified || source.bytes == nil {
                item.bytes = simulated ? nil : size(of: url)
            }
        } else {
            item.bytes = values.fileSize.map(Int64.init)
        }
        return item
    }

    private func size(of folder: URL) -> Int64? {
        var complete = true
        guard let entries = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey],
                                                         errorHandler: { _, _ in complete = false; return false }) else { return nil }
        var total: Int64 = 0
        for case let file as URL in entries {
            guard !Task.isCancelled, let info = try? file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]) else { return nil }
            if info.isRegularFile == true, let bytes = info.fileSize { total += Int64(bytes) }
        }
        return complete ? total : nil
    }

    /// A supplied name is a suggestion, never a path. The final write itself is exclusive too.
    static func destination(_ name: String, in folder: URL) -> URL {
        let leaf = (name as NSString).lastPathComponent.replacingOccurrences(of: "\0", with: "")
        let safe = ["", ".", "..", "/"].contains(leaf) ? "File" : leaf
        let ext = (safe as NSString).pathExtension
        let stem = (safe as NSString).deletingPathExtension
        var candidate = folder.appending(component: safe), number = 2
        while FileManager.default.fileExists(atPath: candidate.path(percentEncoded: false)) {
            candidate = folder.appending(component: "\(stem) \(number)" + (ext.isEmpty ? "" : ".\(ext)"))
            number += 1
        }
        return candidate
    }

    func store(_ data: Data, named name: String) throws -> URL {
        try prepareFolder()
        let url = Self.destination(name, in: folder)
        try ToolFile.write(data, to: url)
        return url
    }

    func prepareFolder() throws {
        try ToolFile.directory(folder)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
    }

    func transfer(_ item: ShelfItem, into destination: URL, move: Bool) throws -> URL {
        guard !simulated || permits(item.url) && destination.standardizedFileURL == folder.standardizedFileURL else {
            throw CocoaError(.fileWriteNoPermission)
        }
        if item.folder, destination.resolvingSymlinksInPath().pathComponents.starts(with: item.url.resolvingSymlinksInPath().pathComponents) {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        let target = Self.destination(item.name, in: destination)
        if move {
            try FileManager.default.moveItem(at: item.url, to: target)
        } else {
            try FileManager.default.copyItem(at: item.url, to: target)
        }
        return target
    }

    func compress(_ items: [ShelfItem]) throws -> URL {
        guard !items.isEmpty, items.allSatisfy({ permits($0.url) && !$0.missing }) else { throw CocoaError(.fileReadNoSuchFile) }
        try prepareFolder()
        let output = Self.destination(String(localized: "Archive") + ".zip", in: folder)
        let staging = folder.appending(path: ".\(UUID())", directoryHint: .isDirectory)
        let source: URL
        let outputPath = folder.resolvingSymlinksInPath().pathComponents
        guard !items.contains(where: { $0.folder && outputPath.starts(with: $0.url.resolvingSymlinksInPath().pathComponents) })
        else { throw CocoaError(.fileWriteInvalidFileName) }
        if items.count == 1 {
            source = items[0].url
        } else {
            try ToolFile.directory(staging)
            source = staging
        }
        defer { if items.count > 1 { try? FileManager.default.removeItem(at: staging) } }
        if items.count > 1 {
            for item in items {
                try FileManager.default.copyItem(at: item.url, to: Self.destination(item.name, in: staging))
            }
        }
        let temporary = folder.appending(component: ".\(UUID()).zip")
        let archive = Process()
        archive.executableURL = URL(filePath: "/usr/bin/ditto")
        archive.arguments = ["-c", "-k"] + (items.count == 1 ? ["--keepParent"] : []) + [source.path, temporary.path]
        archive.standardError = FileHandle.nullDevice
        defer { unlink(temporary.path) }
        try archive.run()
        archive.waitUntilExit()
        guard archive.terminationStatus == 0 else { throw CocoaError(.fileWriteUnknown) }
        guard chmod(temporary.path, 0o600) == 0, renamex_np(temporary.path, output.path, UInt32(RENAME_EXCL)) == 0 else {
            throw Errno.last
        }
        return output
    }
}
