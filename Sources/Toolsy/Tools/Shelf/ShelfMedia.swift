import AppKit
import ImageIO
import PDFKit
import UniformTypeIdentifiers
import Vision

nonisolated enum ShelfMedia {
    enum Conversion: String, CaseIterable, Sendable {
        case png = "PNG", jpeg = "JPEG", heic = "HEIC", half
        var type: UTType {
            switch self {
            case .jpeg: .jpeg
            case .heic: .heic
            case .png, .half: .png
            }
        }
    }

    static func image(_ url: URL, half: Bool = false, limit: Int? = nil) throws -> CGImage {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int else { throw CocoaError(.fileReadCorruptFile) }
        let extent = max(1, max(width, height) / (half ? 2 : 1))
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                        kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceThumbnailMaxPixelSize: min(limit ?? extent, extent)]
        guard let result = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return result
    }

    static func converted(_ url: URL, to format: Conversion) throws -> Data {
        let image = try image(url, half: format == .half)
        let data = NSMutableData()
        guard let output = CGImageDestinationCreateWithData(data, format.type.identifier as CFString, 1, nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        CGImageDestinationAddImage(output, image, nil)
        guard CGImageDestinationFinalize(output) else { throw CocoaError(.fileWriteUnknown) }
        return data as Data
    }

    static func recognise(_ url: URL) throws -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["en-US", "ru-RU"]
        try VNImageRequestHandler(cgImage: image(url)).perform([request])
        let text = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
        guard !text.isEmpty else { throw NoText() }
        return text
    }

    private struct NoText: LocalizedError {
        var errorDescription: String? { String(localized: "No text found. Try a clearer picture.") }
    }

    static func merge(_ items: [ShelfItem]) throws -> Data {
        let result = PDFDocument()
        for item in items {
            if item.picture {
                let bitmap = try image(item.url)
                let picture = NSImage(cgImage: bitmap, size: NSSize(width: bitmap.width, height: bitmap.height))
                guard let page = PDFPage(image: picture) else { throw CocoaError(.fileReadCorruptFile) }
                result.insert(page, at: result.pageCount)
            } else {
                guard let input = PDFDocument(url: item.url), !input.isLocked, input.allowsCopying, input.pageCount > 0 else {
                    throw CocoaError(.fileReadNoPermission)
                }
                for index in 0..<input.pageCount {
                    guard let page = input.page(at: index) else { throw CocoaError(.fileReadCorruptFile) }
                    result.insert(page, at: result.pageCount)
                }
            }
        }
        guard result.pageCount > 0, let data = result.dataRepresentation() else { throw CocoaError(.fileWriteUnknown) }
        return data
    }
}
