import AppKit

/// A mod in the menu bar, beside Toolsy's icon.
struct MenuBarReading: Equatable {
    let name: String
    let symbol: String
    let value: String?
    /// Faint while the mod is off.
    let isOn: Bool

    nonisolated static let longestValue = 14

    /// A value as the menu bar has room for it; nil for one that says nothing.
    nonisolated static func brief(_ value: String) -> String? {
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.contains(where: { $0.isLetter || $0.isNumber }) else { return nil }
        return text.count <= longestValue ? text : text.prefix(longestValue - 1).trimmingCharacters(in: .whitespaces) + "…"
    }
}

/// Toolsy's part of the menu bar as one picture. A template image takes the colour of the menu bar on every wallpaper and
/// while the item is highlighted, which text and symbols set on the button by themselves do not agree on.
enum MenuBarImage {
    static let icon = "wrench.and.screwdriver"

    private static let height: CGFloat = 18
    private static let font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)

    static func make(_ readings: [MenuBarReading]) -> NSImage {
        let icon = symbol(Self.icon, size: 14)
        var parts: [(width: CGFloat, draw: (CGFloat) -> Void)] = [part(icon, opacity: 1)]
        for reading in readings {
            parts.append((9, { _ in }))
            let opacity: CGFloat = reading.isOn ? 1 : 0.4
            parts.append(part(symbol(reading.symbol, size: 12) ?? symbol("questionmark.square.dashed", size: 12), opacity: opacity))
            if let value = reading.value {
                let text = NSAttributedString(string: value, attributes: [.font: font, .foregroundColor: NSColor.black])
                let size = text.size()
                parts.append((4, { _ in }))
                parts.append((size.width.rounded(.up), { x in text.draw(at: NSPoint(x: x, y: (height - size.height) / 2)) }))
            }
        }
        let image = NSImage(size: NSSize(width: parts.map(\.width).reduce(0, +), height: height), flipped: false) { _ in
            var x: CGFloat = 0
            for part in parts {
                part.draw(x)
                x += part.width
            }
            return true
        }
        image.isTemplate = true
        return image
    }

    private static func part(_ image: NSImage?, opacity: CGFloat) -> (width: CGFloat, draw: (CGFloat) -> Void) {
        guard let image else { return (0, { _ in }) }
        let size = image.size
        return (size.width, { x in
            image.draw(in: NSRect(x: x, y: (height - size.height) / 2, width: size.width, height: size.height), from: .zero,
                       operation: .sourceOver, fraction: opacity)
        })
    }

    private static func symbol(_ name: String, size: CGFloat) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: size, weight: .medium))
    }
}
