import SwiftUI

/// The size of a tile, each drawn as the place it takes in the grid.
struct TileSizeRow: View {
    @Binding var selection: WidgetSize

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                ControlLabel(String(localized: "Size"), icon: nil)
                Spacer()
                Text(selection.label).font(.rowValue).foregroundStyle(.secondary)
            }
            .accessibilityHidden(true)
            HStack(spacing: 6) {
                ForEach(WidgetSize.allCases, id: \.self) { size in
                    ChoiceCell(isSelected: size == selection, label: size.label) { selection = size } content: {
                        SizeGlyph(size: size, isSelected: size == selection)
                            .frame(height: 40)
                    }
                    .debugAnchor("size:\(size.rawValue)")
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(String(localized: "Size"))
        }
    }
}

extension WidgetSize {
    var label: String {
        switch self {
        case .small: String(localized: "Small")
        case .medium: String(localized: "Medium")
        case .wide: String(localized: "Wide")
        case .tall: String(localized: "Tall")
        case .large: String(localized: "Large")
        }
    }
}

/// Two rows of three places, with the tile over the ones it takes.
private struct SizeGlyph: View {
    let size: WidgetSize
    let isSelected: Bool

    private static let cell: CGFloat = 9
    private static let gap: CGFloat = 2

    var body: some View {
        let span = size.span
        Canvas { context, bounds in
            let whole = Self.length(3), high = Self.length(2)
            let origin = CGPoint(x: (bounds.width - whole) / 2, y: (bounds.height - high) / 2)
            for row in 0..<2 {
                for column in 0..<3 {
                    let rect = CGRect(x: origin.x + CGFloat(column) * (Self.cell + Self.gap),
                                      y: origin.y + CGFloat(row) * (Self.cell + Self.gap), width: Self.cell, height: Self.cell)
                    context.fill(Path(roundedRect: rect, cornerRadius: 2.5), with: .color(.primary.opacity(0.13)))
                }
            }
            let tile = CGRect(origin: origin, size: CGSize(width: Self.length(span.columns), height: Self.length(span.rows)))
            context.fill(Path(roundedRect: tile, cornerRadius: 2.5), with: .color(isSelected ? .accentColor : .primary.opacity(0.55)))
        }
    }

    private static func length(_ cells: Int) -> CGFloat {
        CGFloat(cells) * cell + CGFloat(cells - 1) * gap
    }
}

/// How a widget is drawn, each way on a tile in little.
struct StyleRow: View {
    let styles: [WidgetStyle]
    let selection: WidgetStyle?
    let tint: Color
    let onSelect: (WidgetStyle) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                ControlLabel(String(localized: "Style"), icon: nil)
                Spacer()
                Text(selection?.label ?? "").font(.rowValue).foregroundStyle(.secondary)
            }
            .accessibilityHidden(true)
            HStack(spacing: 6) {
                ForEach(styles, id: \.self) { style in
                    ChoiceCell(isSelected: style == selection, label: style.label) { onSelect(style) } content: {
                        StyleGlyph(style: style, tint: style == selection ? tint : .primary.opacity(0.6))
                            .frame(width: 30, height: 22)
                            .frame(height: 38)
                    }
                    .debugAnchor("style:\(style.name)")
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(String(localized: "Style"))
        }
    }
}

extension WidgetStyle {
    var label: String {
        switch self {
        case .chart(.area): String(localized: "Area")
        case .chart(.line): String(localized: "Line")
        case .chart(.bar): String(localized: "Bars")
        case .gauge(.edge): String(localized: "Edge")
        case .gauge(.scale): String(localized: "Scale")
        case .gauge(.level): String(localized: "Level")
        case .gauge(.dial): String(localized: "Dial")
        }
    }

    /// As it is saved.
    var name: String {
        switch self {
        case .chart(let style): style.rawValue
        case .gauge(let style): style.rawValue
        }
    }
}

/// A widget drawn in a style, in little.
struct StyleGlyph: View {
    let style: WidgetStyle
    let tint: Color

    private static let wave: [CGFloat] = [0.35, 0.5, 0.42, 0.72, 0.55, 0.86, 0.6]

    var body: some View {
        Canvas { context, size in
            let bounds = CGRect(origin: .zero, size: size), faint = GraphicsContext.Shading.color(.primary.opacity(0.2))
            let tile = Path(roundedRect: bounds, cornerRadius: 6, style: .continuous)
            context.clip(to: tile)
            context.fill(tile, with: .color(.primary.opacity(0.07)))
            switch style {
            case .chart(.bar):
                for (index, value) in Self.wave.enumerated() {
                    let bar = CGRect(x: 4.5 + CGFloat(index) * 3.2, y: size.height - 3 - value * 14, width: 1.6, height: value * 14)
                    context.fill(Path(bar), with: .color(tint))
                }
            case .chart(let style):
                let points = Self.wave.enumerated().map { index, value in
                    CGPoint(x: size.width * CGFloat(index) / CGFloat(Self.wave.count - 1), y: size.height * (1 - value * 0.85))
                }
                let line = CGMutablePath()
                line.addCurve(through: points)
                context.stroke(Path(line), with: .color(tint), lineWidth: 1.5)
                if style == .area {
                    line.addLine(to: CGPoint(x: size.width, y: size.height))
                    line.addLine(to: CGPoint(x: 0, y: size.height))
                    context.fill(Path(line), with: .color(tint.opacity(0.35)))
                }
            case .gauge(.edge):
                let edge = CGMutablePath()
                edge.addEdge(of: bounds.insetBy(dx: 3, dy: 3), corner: 4)
                ticks(along: Path(edge), of: 84, lit: 0.7, height: 2.5, in: context, faint: faint)
            case .gauge(.scale):
                let y = size.height - 7
                let line = Path { path in
                    path.move(to: CGPoint(x: 5, y: y))
                    path.addLine(to: CGPoint(x: size.width - 5, y: y))
                }
                ticks(along: line, of: size.width - 10, lit: 0.7, height: 6, in: context, faint: faint)
            case .gauge(.level):
                let level = size.width * 0.66
                context.fill(Path(CGRect(x: 0, y: 0, width: level, height: size.height)), with: .color(tint.opacity(0.35)))
                context.fill(Path(CGRect(x: level - 1.5, y: 0, width: 1.5, height: size.height)), with: .color(tint))
            case .gauge(.dial):
                let radius: CGFloat = 7
                let circle = Path { path in
                    path.addArc(center: CGPoint(x: bounds.midX, y: bounds.midY), radius: radius, startAngle: .degrees(-90), endAngle: .degrees(270), clockwise: false)
                }
                ticks(along: circle, of: 2 * .pi * radius, lit: 0.7, height: 3, in: context, faint: faint)
            }
        }
    }

    private func ticks(along path: Path, of length: CGFloat, lit: CGFloat, height: CGFloat, in context: GraphicsContext, faint: GraphicsContext.Shading) {
        let stroke = StrokeStyle(lineWidth: height, dash: [1.2, 1.6])
        context.stroke(path.trimmedPath(from: lit, to: 1), with: faint, style: stroke)
        context.stroke(path.trimmedPath(from: 0, to: lit), with: .color(tint), style: stroke)
    }
}

/// The finish of tiles, each shown on a small tile in `tint` that is on. With `offersDefault` nil can be chosen too: the
/// finish of all tiles.
struct FinishPicker: View {
    let selection: TileFinish?
    /// The finish nil stands for; without one it is not offered.
    var standard: TileFinish?
    let tint: Color
    let onSelect: (TileFinish?) -> Void

    var body: some View {
        HStack(spacing: 6) {
            if let standard {
                cell(nil, looksLike: standard, label: String(localized: "As All"))
            }
            ForEach(TileFinish.allCases, id: \.self) { finish in
                cell(finish, looksLike: finish, label: finish.label)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(String(localized: "Tile Finish"))
    }

    private func cell(_ finish: TileFinish?, looksLike: TileFinish, label: String) -> some View {
        ChoiceCell(isSelected: finish == selection, label: label) { onSelect(finish) } content: {
            VStack(spacing: 5) {
                FinishSwatch(finish: looksLike, tint: tint)
                    .frame(height: 34)
                    .padding(.horizontal, 4)
                ChoiceLabel(label, isSelected: finish == selection)
            }
            .padding(.top, 5)
            .padding(.bottom, 6)
        }
        .debugAnchor("finish:\(finish?.rawValue ?? "default")")
    }
}

extension TileFinish {
    var label: String {
        switch self {
        case .quiet: String(localized: "Quiet")
        case .tinted: String(localized: "Tinted")
        case .solid: String(localized: "Solid")
        case .outline: String(localized: "Outline")
        }
    }
}

/// A tile in little: its badge and a line of text.
private struct FinishSwatch: View {
    let finish: TileFinish
    let tint: Color

    var body: some View {
        let surface = TileSurface(finish: finish, tint: tint, hasLamp: true, isLit: true)
        SwatchMarks(tint: tint)
            .onTile(surface)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .groupSurface(surface, radius: 9)
            .clipShape(.rect(cornerRadius: 9))
    }

    private struct SwatchMarks: View {
        let tint: Color
        @Environment(\.tileIsFilled) private var tileIsFilled

        var body: some View {
            VStack(alignment: .leading, spacing: 6) {
                Circle().fill(tileIsFilled ? .primary : tint).frame(width: 10, height: 10)
                Capsule().fill(Color.primary.opacity(tileIsFilled ? 0.8 : 0.45)).frame(width: 20, height: 3)
            }
            .padding(7)
        }
    }
}

/// The name of a drawn choice, under it.
struct ChoiceLabel: View {
    private let text: String
    private let isSelected: Bool

    init(_ text: String, isSelected: Bool) {
        self.text = text
        self.isSelected = isSelected
    }

    var body: some View {
        FittedText(text, size: 10, weight: isSelected ? .semibold : .regular)
            .padding(.horizontal, 2)
    }
}

/// One of a row of drawn choices of equal width; the chosen one lies on a lighter plate.
struct ChoiceCell<Content: View>: View {
    let isSelected: Bool
    let label: String
    let action: () -> Void
    @ViewBuilder let content: Content
    @State private var isHovered = false

    init(isSelected: Bool, label: String, action: @escaping () -> Void, @ViewBuilder content: () -> Content) {
        self.isSelected = isSelected
        self.label = label
        self.action = action
        self.content = content()
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        Button(action: action) {
            content
                .frame(maxWidth: .infinity)
                .background { shape.fill(Color.primary.opacity(isSelected ? 0.12 : isHovered ? 0.07 : 0.03)) }
                .contentShape(shape)
        }
        .buttonStyle(.plain)
        .contentShape(.focusEffect, shape)
        .help(label)
        .accessibilityLabel(label)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .animation(Motion.fade, value: isHovered)
        .animation(Motion.fade, value: isSelected)
        .onHover { isHovered = $0 }
    }
}
