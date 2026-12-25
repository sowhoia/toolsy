import SwiftUI

/// Lays controls out side by side across the offered width, each as wide as its text needs and the rest shared evenly.
/// Where they do not all fit, controls that can be told by their symbol shrink to it, in the order of their
/// `collapseOrder` and the widest first, before any text is cut short: the row of a tile's quick controls.
struct FittedRow: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard !subviews.isEmpty else { return .zero }
        let ideal = subviews.map { $0.sizeThatFits(.unspecified) }
        let width = proposal.width ?? ideal.map(\.width).reduce(0, +) + spacing * CGFloat(subviews.count - 1)
        return CGSize(width: width, height: ideal.map(\.height).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let widths = Self.widths(of: subviews.map { subview in
            Item(ideal: subview.sizeThatFits(.unspecified).width.rounded(.up) + 1,
                 least: subview.sizeThatFits(ProposedViewSize(width: 0, height: nil)).width,
                 collapseOrder: subview[CollapseOrderKey.self])
        }, in: bounds.width - spacing * CGFloat(max(subviews.count - 1, 0)))
        var x = bounds.minX
        for (subview, width) in zip(subviews, widths) {
            subview.place(at: CGPoint(x: x, y: bounds.midY), anchor: .leading, proposal: ProposedViewSize(width: width, height: bounds.height))
            x += width + spacing
        }
    }

    nonisolated struct Item {
        var ideal: CGFloat
        /// How wide it is as a symbol.
        var least: CGFloat
        /// Nil for one that cannot be told by a symbol.
        var collapseOrder: Int?
    }

    /// The widths of `items` that fill `room`.
    nonisolated static func widths(of items: [Item], in room: CGFloat) -> [CGFloat] {
        var widths = items.map(\.ideal)
        var open = Set(items.indices)
        while widths.reduce(0, +) > room,
              let next = open.filter({ items[$0].collapseOrder != nil && items[$0].least < items[$0].ideal })
                  .min(by: { (items[$0].collapseOrder ?? 0, -items[$0].ideal) < (items[$1].collapseOrder ?? 0, -items[$1].ideal) }) {
            widths[next] = items[next].least
            open.remove(next)
        }
        guard !open.isEmpty else { return widths }
        let rest = room - widths.reduce(0, +)
        if rest >= 0 {
            for index in open { widths[index] += rest / CGFloat(open.count) }
        } else {
            // Nothing is left to shrink to a symbol: what has only its text shares what there is.
            let wanted = open.map { widths[$0] }.reduce(0, +)
            for index in open { widths[index] = max(widths[index] * (1 + rest / wanted), 0) }
        }
        return widths
    }
}

private nonisolated struct CollapseOrderKey: LayoutValueKey {
    static let defaultValue: Int? = nil
}

extension View {
    /// Lets the view shrink to its symbol in a `FittedRow`, those of a lower order first. The view shows the symbol by
    /// itself when it is offered too little width (`ViewThatFits`).
    func collapseOrder(_ order: Int?) -> some View {
        layoutValue(key: CollapseOrderKey.self, value: order)
    }
}
