import SwiftUI

/// A page of the panel: a header with back button, title and trailing accessory, and content
/// that scrolls once it is taller than the screen allows, with its edges fading out.
struct PageScaffold<Accessory: View, Content: View>: View {
    private let title: String
    private let subtitle: String?
    private let badge: PageBadge?
    private let accessory: Accessory
    private let content: Content

    @Environment(PanelState.self) private var panel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var edges = ScrollEdges()

    /// `subtitle` and `badge` give a page about one thing (a mod) its name, icon and details.
    init(_ title: String, subtitle: String? = nil, badge: PageBadge? = nil, @ViewBuilder content: () -> Content,
         @ViewBuilder accessory: () -> Accessory = { EmptyView() }) {
        self.title = title
        self.subtitle = subtitle
        self.badge = badge
        self.accessory = accessory()
        self.content = content()
    }

    var body: some View {
        // The content is inset by `edgeRoom` inside the scroll view so glass at its edges (a
        // button's rim) is not clipped; the spacing under the header gives that room back.
        let edgeRoom: CGFloat = 2
        ScrollViewReader { proxy in
            VStack(spacing: Metrics.tileSpacing - edgeRoom) {
                PageHeader(title: title, subtitle: subtitle, badge: badge, showsBack: !panel.path.isEmpty, onBack: panel.pop) {
                    accessory
                }
                ContentHeight(limit: max(0, panel.maxHeight - 2 * Metrics.panelPadding
                                            - Metrics.headerHeight - Metrics.tileSpacing + edgeRoom)) {
                    ScrollView {
                        VStack(spacing: Metrics.tileSpacing) { content }
                            .padding(.vertical, edgeRoom)
                    }
                    .scrollIndicators(.automatic)
                    .onScrollGeometryChange(for: ScrollEdges.self, of: ScrollEdges.init) { _, new in
                        guard new != edges else { return }
                        withAnimation(Motion.fade) {
                            edges = new
                        }
                    }
                    .mask { EdgeFadeMask(edges: edges) }
                    .debugAnchor("scroll")
                }
            }
            .onChange(of: panel.scrollTarget) { _, target in
                guard let target else { return }
                panel.scrollTarget = nil
                withAnimation(Motion.resolve(Motion.gentle, reduceMotion: reduceMotion)) { proxy.scrollTo(target, anchor: .top) }
            }
        }
    }
}

/// Gives a scroll view the height of its content, up to a limit beyond which it scrolls. The height
/// is part of the layout, so it changes in the same transaction as the content and animates with it.
/// Measured into state instead, it arrived a frame late and unanimated: a page appeared at zero
/// height, and a group that collapsed cut off everything below it until the rows had moved up.
private struct ContentHeight: Layout {
    let limit: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let scrollView = subviews.first else { return .zero }
        // Without a proposed height a scroll view asks for all of its content.
        let content = scrollView.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        return CGSize(width: proposal.width ?? content.width, height: min(content.height, limit))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

/// Which ends of a scroll view have more content beyond them.
private struct ScrollEdges: Equatable {
    var top = false
    var bottom = false

    init() {}

    init(_ geometry: ScrollGeometry) {
        top = geometry.contentOffset.y > 1
        bottom = geometry.contentOffset.y + geometry.containerSize.height < geometry.contentSize.height - 1
    }
}

private struct EdgeFadeMask: View {
    let edges: ScrollEdges
    private let fade: CGFloat = 18

    var body: some View {
        VStack(spacing: 0) {
            LinearGradient(colors: [.black.opacity(edges.top ? 0 : 1), .black], startPoint: .top, endPoint: .bottom)
                .frame(height: fade)
            Rectangle()
            LinearGradient(colors: [.black, .black.opacity(edges.bottom ? 0 : 1)], startPoint: .top, endPoint: .bottom)
                .frame(height: fade)
        }
    }
}

/// The icon of a page header; unlit for a mod that is switched off.
struct PageBadge {
    var symbol: String
    var tint: Color
    var isLit = true
}

/// The header bar of a page.
struct PageHeader<Accessory: View>: View {
    let title: String
    var subtitle: String?
    var badge: PageBadge?
    let showsBack: Bool
    let onBack: () -> Void
    @ViewBuilder let accessory: Accessory

    var body: some View {
        HStack(spacing: 8) {
            if showsBack {
                IconButton("chevron.left", label: String(localized: "Back"), action: onBack)
                    .keyboardShortcut("[", modifiers: .command)
                    .debugAnchor("back")
            }
            if let badge {
                IconBadge(badge.symbol, tint: badge.tint, size: 28, isLit: badge.isLit)
                    .padding(.leading, showsBack ? 0 : 6)
            }
            VStack(alignment: .leading, spacing: 0) {
                Text(title)
                    .font(.system(size: 15, weight: .semibold))
                    .lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
                if let subtitle {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .padding(.leading, showsBack || badge != nil ? 0 : 9)
            Spacer(minLength: 8)
            accessory
        }
        // Round buttons sit as far from the side of the glass as from its top, concentric with its corner.
        .padding(.horizontal, (Metrics.headerHeight - Metrics.iconButtonSize) / 2)
        .frame(height: Metrics.headerHeight)
    }
}
