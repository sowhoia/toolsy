import SwiftUI

/// The `style` of a mod's button.
enum ButtonKind: String, CaseIterable, Sendable {
    case normal, prominent, destructive
}

/// A capsule button on Liquid Glass. `isBusy` shows a spinner and makes it inert while its
/// action is running.
struct GlassButton: View {
    private let title: String
    private let icon: String?
    private let kind: ButtonKind
    private let tint: Color
    private let isBusy: Bool
    private let fillsWidth: Bool
    private let action: () -> Void

    /// `tint` colours a prominent button; Toolsy's own are of ink.
    init(_ title: String, icon: String? = nil, kind: ButtonKind = .normal, tint: Color = .ink,
         isBusy: Bool = false, fillsWidth: Bool = false, action: @escaping () -> Void) {
        self.title = title
        self.icon = icon
        self.kind = kind
        self.tint = tint
        self.isBusy = isBusy
        self.fillsWidth = fillsWidth
        self.action = action
    }

    var body: some View {
        Button(role: kind == .destructive ? .destructive : nil, action: action) {
            buttonLabel
                .font(.system(size: 13, weight: kind == .prominent ? .semibold : .regular))
                .frame(maxWidth: fillsWidth ? .infinity : nil)
                .frame(height: Metrics.controlHeight)
                .padding(.horizontal, 12)
        }
        .buttonStyle(LiquidGlassButtonStyle(shape: Capsule(), tint: kind == .prominent ? tint : nil,
                                            foreground: kind == .destructive ? .red : nil, pressedScale: 1.04))
        .disabled(isBusy)
        .accessibilityValue(isBusy ? String(localized: "In progress") : "")
    }

    @ViewBuilder
    private var buttonLabel: some View {
        if icon == nil && !isBusy {
            label(showsIcon: false)
        } else {
            // In a narrow column (three buttons in a row) the label keeps its words and drops the icon.
            ViewThatFits(in: .horizontal) {
                label(showsIcon: true)
                label(showsIcon: false)
            }
        }
    }

    /// The full label must fit as it is to be chosen; the last fallback shrinks, then truncates.
    private func label(showsIcon: Bool) -> some View {
        HStack(spacing: 6) {
            if isBusy {
                ProgressView().controlSize(.small)
            } else if showsIcon, let icon {
                SymbolImage(icon).imageScale(.medium)
            }
            if showsIcon {
                Text(title).lineLimit(1).fixedSize()
            } else {
                Text(title).lineLimit(1).minimumScaleFactor(0.8)
            }
        }
    }
}

/// A `GlassButton` in a place too narrow for its title: its symbol alone, round or as wide as it is offered.
struct SymbolButton: View {
    let symbol: String
    let label: String
    var kind = ButtonKind.normal
    var tint = Color.ink
    var isBusy = false
    var fillsWidth = false
    let action: () -> Void

    var body: some View {
        Button(role: kind == .destructive ? .destructive : nil, action: action) {
            SymbolImage(symbol)
                .font(.system(size: 13, weight: .medium))
                .opacity(isBusy ? 0 : 1)
                .overlay { if isBusy { ProgressView().controlSize(.small) } }
                .frame(width: fillsWidth ? nil : Metrics.controlHeight, height: Metrics.controlHeight)
                .frame(maxWidth: fillsWidth ? .infinity : nil)
        }
        .buttonStyle(LiquidGlassButtonStyle(shape: Capsule(), tint: kind == .prominent ? tint : nil,
                                            foreground: kind == .destructive ? .red : nil, pressedScale: fillsWidth ? 1.04 : 1.1))
        .disabled(isBusy)
        .help(label)
        .accessibilityLabel(label)
        .accessibilityValue(isBusy ? String(localized: "In progress") : "")
    }
}

/// A round button of Liquid Glass with a symbol, for headers and toolbars.
struct IconButton: View {
    private let symbol: String
    private let label: String
    private let isOn: Bool
    private let action: () -> Void

    /// `isOn` marks the button of the page that is open.
    init(_ symbol: String, label: String, isOn: Bool = false, action: @escaping () -> Void) {
        self.symbol = symbol
        self.label = label
        self.isOn = isOn
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            SymbolImage(symbol)
                .font(.system(size: 13, weight: .semibold))
                .frame(width: Metrics.iconButtonSize, height: Metrics.iconButtonSize)
        }
        .buttonStyle(LiquidGlassButtonStyle(shape: Circle(), tint: isOn ? .ink : nil, pressedScale: 1.1))
        .help(label)
        .accessibilityLabel(label)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// A small round button on the corner of a tile that is being arranged, half over its edge, where it covers nothing of
/// the tile. `hoverTint` is its colour under the pointer.
struct CornerBadge: View {
    let symbol: String
    let label: String
    var hoverTint = Color.ink
    let action: () -> Void
    @State private var isHovered = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let size: CGFloat = 20

    var body: some View {
        let dark = colorScheme == .dark
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 9.5, weight: .bold))
                .foregroundStyle(isHovered ? (hoverTint.prefersDarkLabel(in: colorScheme) ? .black : .white) : .primary.opacity(0.8))
                .contentTransition(.symbolEffect(.replace))
                .frame(width: Self.size, height: Self.size)
                .background {
                    // Opaque: what the tile draws along its edge runs under it.
                    Circle().fill(isHovered ? hoverTint : Color(white: dark ? 0.32 : 1))
                        .shadow(color: .black.opacity(dark ? 0.35 : 0.16), radius: 3, y: 1)
                    GlassRim(shape: Circle(), intensity: 0.9, lineWidth: 0.75)
                }
                .scaleEffect(isHovered && !reduceMotion ? 1.12 : 1)
                .padding(5)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .animation(Motion.snappy, value: isHovered)
        .help(label)
        .accessibilityLabel(label)
        .offset(x: 10, y: -10)
    }
}

/// A round button like `IconButton` that opens a menu.
struct IconMenu<Items: View>: View {
    private let symbol: String
    private let label: String
    private let items: Items
    @State private var isHovered = false

    init(_ symbol: String, label: String, @ViewBuilder items: () -> Items) {
        self.symbol = symbol
        self.label = label
        self.items = items()
    }

    var body: some View {
        Menu { items } label: {
            SymbolImage(symbol)
                .font(.system(size: 13, weight: .semibold))
                .frame(width: Metrics.iconButtonSize, height: Metrics.iconButtonSize)
                .background { GlassChip(shape: Circle(), isHovered: isHovered) }
                .contentShape(.circle)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .onHover { isHovered = $0 }
        .animation(Motion.fade, value: isHovered)
        .help(label)
        .accessibilityLabel(label)
    }
}

/// Liquid Glass as iOS 26 draws a button: clear glass, or tinted glass for a prominent one. Light
/// gathers where the pointer is; under a press the glass swells and brightens, and it springs back
/// on release.
private struct LiquidGlassButtonStyle<S: InsettableShape>: ButtonStyle {
    let shape: S
    var tint: Color?
    /// The label colour of clear glass; nil for the primary colour.
    var foreground: Color?
    let pressedScale: CGFloat

    func makeBody(configuration: Configuration) -> some View {
        LiquidGlassButtonBody(configuration: configuration, style: self)
    }

    fileprivate struct LiquidGlassButtonBody: View {
        let configuration: Configuration
        let style: LiquidGlassButtonStyle
        @State private var pointer: CGPoint?
        @State private var size: CGSize = .zero
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @Environment(\.colorScheme) private var colorScheme

        var body: some View {
            let pressed = configuration.isPressed
            configuration.label
                .foregroundStyle(labelColor)
                .contentShape(style.shape)
                .background {
                    GlassChip(shape: style.shape, tint: style.tint, isHovered: pointer != nil && isEnabled,
                              isPressed: pressed, glow: glow)
                }
                .onGeometryChange(for: CGSize.self, of: { $0.size }) { size = $0 }
                .onContinuousHover { phase in
                    guard isEnabled else {
                        if pointer != nil { pointer = nil }
                        return
                    }
                    switch phase {
                    case .active(let point): pointer = point
                    case .ended: pointer = nil
                    }
                }
                .scaleEffect(pressed && !reduceMotion ? style.pressedScale : 1)
                .opacity(isEnabled ? 1 : 0.45)
                .animation(Motion.liquid, value: pressed)
                .animation(Motion.fade, value: pointer == nil)
                .contentShape(.focusEffect, style.shape)
        }

        private var glow: UnitPoint? {
            guard let pointer, size.width > 0, size.height > 0 else { return nil }
            return UnitPoint(x: pointer.x / size.width, y: pointer.y / size.height)
        }

        private var labelColor: Color {
            if let tint = style.tint {
                return tint.prefersDarkLabel(in: colorScheme) ? .black : .white
            }
            return style.foreground ?? .primary
        }
    }
}

/// An SF Symbol that falls back to a neutral glyph when the name (often from a mod manifest)
/// does not exist, instead of rendering nothing.
struct SymbolImage: View {
    private let name: String
    private let renderingMode: SymbolRenderingMode

    /// `renderingMode` `.monochrome` draws every layer alike, for symbols shown side by side as equals.
    init(_ name: String, renderingMode: SymbolRenderingMode = .hierarchical) {
        self.name = name
        self.renderingMode = renderingMode
    }

    var body: some View {
        Image(systemName: Self.exists(name) ? name : "questionmark.square.dashed")
            .symbolRenderingMode(renderingMode)
    }

    private static var known: [String: Bool] = [:]

    /// Whether macOS has a symbol of this name.
    static func exists(_ name: String) -> Bool {
        if let cached = known[name] { return cached }
        let exists = NSImage(systemSymbolName: name, accessibilityDescription: nil) != nil
        known[name] = exists
        return exists
    }
}
