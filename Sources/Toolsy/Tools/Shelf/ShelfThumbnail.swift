import QuickLookThumbnailing
import SwiftUI

struct ShelfThumbnail: View {
    let item: ShelfItem
    let size: CGFloat
    @Environment(ShelfModel.self) private var shelf
    @Environment(PanelState.self) private var panel
    @State private var image: CGImage?
    private static let cache: NSCache<NSString, CGImage> = {
        let cache = NSCache<NSString, CGImage>()
        cache.totalCostLimit = 32 * 1024 * 1024
        return cache
    }()

    var body: some View {
        let pixels = size > 72 ? 900 : 120
        let key = "\(item.url.absoluteString):\(item.modified?.timeIntervalSince1970 ?? 0):\(pixels):\(item.missing)"
        Group {
            if let image, !item.missing {
                Image(decorative: image, scale: 2)
                    .resizable().interpolation(.high).scaledToFit()
                    .clipShape(.rect(cornerRadius: min(9, size / 9)))
            } else {
                Image(systemName: item.symbol)
                    .font(.system(size: min(78, size * 0.66), weight: .regular))
                    .foregroundStyle(item.missing ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
        .task(id: panel.isVisible ? key : "") {
            guard panel.isVisible, !item.missing else { return }
            image = Self.cache.object(forKey: key as NSString)
            guard image == nil else { return }
            let cg = await Self.thumbnail(item, files: shelf.files, pixels: pixels)
            guard let cg, !Task.isCancelled else { return }
            Self.cache.setObject(cg, forKey: key as NSString, cost: cg.bytesPerRow * cg.height)
            image = cg
        }
    }

    @concurrent private static func thumbnail(_ item: ShelfItem, files: ShelfFiles, pixels: Int) async -> CGImage? {
        do {
            if files.simulated {
                guard item.picture else { return nil }
                let safe = try files.describe(item)
                return try ShelfMedia.image(safe.url, limit: pixels)
            }
            let request = QLThumbnailGenerator.Request(fileAt: item.url, size: CGSize(width: pixels, height: pixels),
                                                       scale: 1, representationTypes: .all)
            return try await QLThumbnailGenerator.shared.generateBestRepresentation(for: request).cgImage
        } catch {
            // Some formats have no thumbnail provider. The type symbol remains visible.
            return nil
        }
    }
}
