import Foundation
import ImageIO
import PDFKit
import Testing
import UniformTypeIdentifiers
@testable import Toolsy

struct ShelfTests {
    private let root = FileManager.default.temporaryDirectory.appending(path: "ToolsyShelf-\(UUID())", directoryHint: .isDirectory)
    private var model: ShelfModel { ShelfModel(root: root, panel: PanelState(announce: { _ in }), isSimulated: true) }

    @Test func dropsArePrivateAndCannotOverwriteOrEscape() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let shelf = model
        shelf.add(Data("one".utf8), named: "../First.txt")
        shelf.add(Data("two".utf8), named: "First.txt")
        await shelf.waitForWork()
        #expect(shelf.error == nil)
        #expect(shelf.items.map(\.name) == ["First 2.txt", "First.txt"])
        let last = try #require(shelf.items.last)
        #expect(last.url.deletingLastPathComponent().path == shelf.files.folder.path)
        #expect(try String(contentsOf: last.url, encoding: .utf8) == "one")
        #expect(throws: (any Error).self) { try ToolFile.write(Data(), to: last.url) }
        #expect(try String(contentsOf: last.url, encoding: .utf8) == "one")
        for file in [last.url, shelf.files.file] {
            #expect(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int == 0o600)
        }
        #expect(try FileManager.default.attributesOfItem(atPath: shelf.files.folder.path)[.posixPermissions] as? Int == 0o700)
        #expect(model.items == shelf.items)
    }

    @Test func selectionUsesTheVisibleOrderAndUndoRestoresIt() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let shelf = model
        for number in 0..<5 { shelf.add(Data(), named: "file\(number).txt") }
        await shelf.waitForWork()
        let original = shelf.items
        try #require(original.count == 5)
        // Dragging takes everything. A key or a button never does so unasked.
        #expect(shelf.targets == original && shelf.acted == [original[0]])
        shelf.select(original[1].id)
        shelf.select(original[3].id, shift: true)
        #expect(shelf.targets == Array(original[1...3]) && shelf.acted == shelf.targets)
        shelf.select(original[2].id, command: true)
        #expect(shelf.targets == [original[1], original[3]])
        shelf.remove(shelf.selected)
        #expect(shelf.items == [original[0], original[2], original[4]])
        shelf.undo()
        #expect(shelf.items == original)
        shelf.query = "file2"
        shelf.selectAll()
        #expect(shelf.selected == [original[2].id])
        shelf.query = ""
        shelf.selectAll()
        shelf.remove(shelf.selected)
        #expect(shelf.items.isEmpty)
        #expect(original.allSatisfy { FileManager.default.fileExists(atPath: $0.url.path) })
        shelf.undo()
        #expect(shelf.items == original)
    }

    @Test func onlySuccessfulDragsRemoveTheDraggedFilesWhenEnabled() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let shelf = model
        shelf.add(Data(), named: "a.txt")
        shelf.add(Data(), named: "b.txt")
        await shelf.waitForWork()
        let file = try #require(shelf.items.first)
        shelf.finishedDrag([file.id], accepted: true)
        #expect(shelf.items.count == 2)
        shelf.setRemoveAfterDrag(true)
        #expect(model.removeAfterDrag)
        shelf.finishedDrag([file.id], accepted: false)
        #expect(shelf.items.count == 2)
        shelf.finishedDrag([file.id], accepted: true)
        #expect(shelf.items.count == 1)
        #expect(FileManager.default.fileExists(atPath: file.url.path))
        shelf.undo()
        #expect(shelf.items.first == file)
    }

    @Test func missingFilesRemainVisibleAndSimulationNeverFollowsAnOutsidePath() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let shelf = model
        let outside = root.deletingLastPathComponent().appending(component: UUID().uuidString + ".jpg")
        let input = ShelfItem(url: outside, bookmark: Data("never resolve".utf8))
        #expect(!shelf.files.permits(outside))
        #expect(shelf.files.resolve(input).missing)
        shelf.add([outside, outside])
        await shelf.waitForWork()
        let file = try #require(shelf.items.first)
        #expect(shelf.items.count == 1)
        #expect(file.bookmark == nil)
        #expect(shelf.files.permits(file.url))
        #expect(try String(contentsOf: file.url, encoding: .utf8) == outside.lastPathComponent)
        try FileManager.default.removeItem(at: file.url)
        #expect(shelf.files.resolve(file).missing)
    }

    @Test func aMovedFileRefreshesItsBookmarkAndKeepsItsIdentityWhenOffline() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let old = root.appending(path: "Old.txt")
        let moved = root.appending(path: "New.txt")
        try ToolFile.write(Data("Notes".utf8), to: moved)
        let first = ShelfItem(url: old, bookmark: Data("Old.txt".utf8))
        let files = ShelfFiles(root: root, simulated: false, bookmarks: .init(create: { Data($0.lastPathComponent.utf8) },
            resolve: { _, stale in
                stale = true
                return moved
            }))
        let found = files.resolve(first)
        #expect(found.id == first.id)
        #expect(found.url == moved)
        #expect(found.bookmark == Data("New.txt".utf8))
        #expect(found.bytes == 5)
        // What is dragged, copied or opened is the file where it is now, also before the shelf has looked again.
        #expect(try files.locate(first) == moved)
        try FileManager.default.removeItem(at: moved)
        let offline = files.resolve(found)
        #expect(offline.missing)
        #expect(offline.bookmark == found.bookmark)
        #expect(offline.bytes == nil)
    }

    @Test func quittingWaitsForADropButNotForAnAppThatNeverDelivers() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let shelf = model
        shelf.add(Data("one".utf8), named: "One.txt")
        #expect(shelf.isBusy)
        await shelf.finish(within: .seconds(20))
        #expect(!shelf.isBusy && shelf.items.count == 1)
        shelf.promised.insert(UUID())
        let start = ContinuousClock.now
        await shelf.finish(within: .milliseconds(120))
        #expect(shelf.isBusy && ContinuousClock.now - start < .seconds(10))
    }

    @Test func aFailedDropKeepsEarlierResultsAndRejectsLinkedFiles() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let shelf = model
        let first = try shelf.files.store(Data("Hello".utf8), named: "First.txt")
        let link = shelf.files.folder.appending(path: "Linked.txt")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: first)
        shelf.add([first, link])
        await shelf.waitForWork()
        #expect(shelf.error != nil)
        #expect(shelf.items.map(\.url) == [first])
        #expect(model.items == shelf.items)
    }

    @Test func zipAndCopyKeepSourcesAndUseSeparateNames() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let shelf = model
        shelf.add(Data("first".utf8), named: "a.txt")
        shelf.add(Data("second".utf8), named: "b.txt")
        await shelf.waitForWork()
        let inputs = shelf.items
        try #require(inputs.count == 2)
        let copied = try shelf.files.transfer(inputs[0], into: shelf.files.folder, move: false)
        #expect(copied != inputs[0].url)
        #expect(try Data(contentsOf: copied) == Data(contentsOf: inputs[0].url))
        shelf.perform(.compress, on: inputs)
        await shelf.waitForWork()
        #expect(shelf.error == nil)
        let archive = try #require(shelf.items.first)
        #expect(archive.url.pathExtension == "zip")
        let data = try Data(contentsOf: archive.url)
        #expect(data.starts(with: [0x50, 0x4b]))
        for input in inputs { #expect(data.range(of: Data(input.name.utf8)) != nil) }
        #expect(try FileManager.default.attributesOfItem(atPath: archive.url.path)[.posixPermissions] as? Int == 0o600)
    }

    @Test func imageTransformsAndMixedPDFKeepSourceOrder() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let shelf = model
        let context = try #require(CGContext(data: nil, width: 80, height: 60, bitsPerComponent: 8, bytesPerRow: 0,
                                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let image = try #require(context.makeImage())
        let data = NSMutableData()
        let writer = try #require(CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(writer, image, nil)
        try #require(CGImageDestinationFinalize(writer))
        shelf.add(data as Data, named: "Test.png")
        await shelf.waitForWork()
        let original = try #require(shelf.items.first)
        for format in [ShelfMedia.Conversion.png, .jpeg, .heic] {
            let data = try ShelfMedia.converted(original.url, to: format)
            let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
            #expect(CGImageSourceGetType(source) as String? == format.type.identifier)
        }
        shelf.perform(.convert(.half), on: [original])
        await shelf.waitForWork()
        let half = try #require(shelf.items.first)
        let smaller = try ShelfMedia.image(half.url)
        #expect(smaller.width == 40 && smaller.height == 30)
        #expect(try ShelfMedia.image(original.url).width == 80)
        shelf.perform(.merge, on: [original, half])
        await shelf.waitForWork()
        let document = try #require(shelf.items.first)
        #expect(document.type == .pdf)
        let combined = try ShelfMedia.merge([document, half])
        let pdf = try #require(PDFDocument(data: combined))
        #expect(pdf.pageCount == 3)
        #expect(pdf.page(at: 0)?.bounds(for: .mediaBox).width == 80)
        #expect(pdf.page(at: 2)?.bounds(for: .mediaBox).width == 40)
    }

    @Test func damagedOrFutureIndexStaysIntact() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appending(path: "Shelf.json")
        for payload in ["damaged", #"{"version":17,"items":[],"removeAfterDrag":false}"#] {
            let data = Data(payload.utf8)
            try ToolFile.write(data, to: file, replacing: true)
            let shelf = model
            #expect(shelf.readError != nil)
            shelf.add(Data(), named: "Test.txt")
            await shelf.waitForWork()
            #expect(shelf.items.isEmpty)
            #expect(try Data(contentsOf: file) == data)
        }
    }
}
