import Foundation
import System

/// Notes, bookmarks and files made from a drop must be private even while their replacement is being written.
nonisolated enum ToolFile {
    static func read<T: Decodable>(_ type: T.Type, from url: URL) throws -> T? {
        do {
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false))
            guard attributes[.type] as? FileAttributeType == .typeRegular else { throw CocoaError(.fileReadNoPermission) }
            return try JSONDecoder().decode(type, from: Data(contentsOf: url))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return nil
        }
    }

    static func directory(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard try url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false else {
            throw CocoaError(.fileWriteNoPermission)
        }
    }

    static func write(_ data: Data, to url: URL, replacing: Bool = false) throws {
        let folder = url.deletingLastPathComponent()
        try directory(folder)
        let temporary = folder.appending(path: ".\(UUID()).tmp").path(percentEncoded: false)
        let writer = try FileDescriptor.open(FilePath(temporary), .writeOnly,
                                             options: [.create, .exclusiveCreate, .noFollow, .closeOnExec],
                                             permissions: .ownerReadWrite)
        do {
            try writer.closeAfter { _ = try writer.writeAll(data) }
            guard renamex_np(temporary, url.path(percentEncoded: false), replacing ? 0 : UInt32(RENAME_EXCL)) == 0 else {
                throw Errno.last
            }
        } catch {
            unlink(temporary)
            throw error
        }
    }
}
