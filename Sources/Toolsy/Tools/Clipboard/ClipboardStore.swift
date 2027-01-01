import Foundation

/// Only the small index changes when a clip is pinned or used again. Write immutable bodies before the index and
/// forget unreferenced ones afterwards, so either side of a crash still has everything its index names.
nonisolated struct ClipboardStore: Sendable {
    let folder: URL
    private var index: URL { folder.appending(path: "History.plist") }

    private struct Index: Codable {
        var version = 2
        let settings: ClipHistory.Settings
        let records: [ClipEntry.Record]
    }

    private func body(_ id: UUID) -> URL { folder.appending(path: id.uuidString + ".clip") }

    private func data(_ url: URL, limit: Int) throws -> Data {
        let values = try url.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey, .fileSizeKey])
        guard values.isSymbolicLink != true, values.isRegularFile == true, let size = values.fileSize, size <= limit else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return try Data(contentsOf: url, options: .mappedIfSafe)
    }

    func load() throws -> ClipHistory {
        // A folder that cannot be read, or one that lost its index, is not an empty history: the next save would
        // forget every body in it.
        let names: [String]
        do {
            names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return ClipHistory()
        }
        try checkFolder()
        guard names.contains(index.lastPathComponent) else {
            guard !names.contains(where: { $0.hasSuffix(".clip") }) else { throw CocoaError(.fileReadCorruptFile) }
            return ClipHistory()
        }
        let decoder = PropertyListDecoder()
        let saved = try decoder.decode(Index.self, from: data(index, limit: 8_000_000))
        guard (1...2).contains(saved.version), saved.records.filter({ $0.snippet == nil }).count <= ClipHistory.maxEntries,
              Set(saved.records.map(\.id)).count == saved.records.count else { throw CocoaError(.fileReadCorruptFile) }
        var history = ClipHistory(settings: saved.settings)
        var remaining = ClipHistory.maxBytes
        for record in saved.records {
            let bytes = try data(body(record.id), limit: 3 * remaining + 1_000_000)
            let payload = try decoder.decode(ClipPayload.self, from: bytes)
            guard record.date.timeIntervalSince1970.isFinite, payload.valid, payload.bytes <= remaining else {
                throw CocoaError(.fileReadCorruptFile)
            }
            remaining -= payload.bytes
            let entry = ClipEntry(record: record, payload: payload)
            if record.snippet != nil { history.snippets.append(entry) } else { history.entries.append(entry) }
        }
        return history
    }

    private func checkFolder() throws {
        let values = try folder.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values.isDirectory == true, values.isSymbolicLink != true else { throw CocoaError(.fileWriteNoPermission) }
    }

    func save(_ history: ClipHistory) throws {
        let fm = FileManager.default
        try ToolFile.directory(folder)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        var directory = folder
        var attributes = URLResourceValues()
        attributes.isExcludedFromBackup = true
        try directory.setResourceValues(attributes)

        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        var old = Set(try fm.contentsOfDirectory(atPath: folder.path))
        let all = history.entries + history.snippets
        for entry in all {
            let file = body(entry.id)
            if old.remove(file.lastPathComponent) == nil {
                try ToolFile.write(encoder.encode(entry.payload), to: file)
            }
        }
        let saved = Index(settings: history.settings, records: all.map(\.record))
        let data = try encoder.encode(saved)
        guard data.count <= 8_000_000 else { throw CocoaError(.fileWriteOutOfSpace) }
        try ToolFile.write(data, to: index, replacing: true)
        for name in old where name.hasSuffix(".clip") && UUID(uuidString: String(name.dropLast(5))) != nil {
            let file = folder.appending(path: name)
            guard try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { continue }
            try fm.removeItem(at: file)
        }
    }
}
