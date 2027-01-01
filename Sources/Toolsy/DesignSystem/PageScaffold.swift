import SwiftUI

/// Two groups of related controls, in reading order on the panel and side by side in the window.
struct PageColumns<Leading: View, Trailing: View>: View {
    @ViewBuilder let leading: Leading
    @ViewBuilder let trailing: Trailing
    @Environment(PanelState.self) private var panel

    var body: some View {
        if panel.isExpanded {
            HStack(alignment: .top, spacing: 16) {
                VStack(spacing: 16) { leading }.frame(maxWidth: .infinity)
                VStack(spacing: 16) { trailing }.frame(maxWidth: .infinity)
            }
        } else {
            leading
            trailing
        }
    }
}

/// A page of the panel: a header with back button, title and trailing accessory, and content
/// that scrolls once it is taller than the screen allows, with its edges fading out.
struct PageScaffold<Details: View, Accessory: View, Content: View>: View {
    private let title: String?
    private let scrollID: String?
    private let subtitle: String?
    private let badge: PageBadge?
    private let board: TileBoard?
    private let details: Details
    private let accessory: Accessory
    private let content: Content

    @Environment(PanelState.self) private var panel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var edges = ScrollEdges()
    @State private var position = ScrollPosition()

    /// `subtitle` and `badge` give a page about one thing (a mod) its name, icon and details; `details` is a second line
    /// that is more than a text. Tiles are dragged over the page on its `board`, and it scrolls for one held at its edge.
    /// With no title, the details take the whole header, including in the window.
    init(_ title: String?, subtitle: String? = nil, badge: PageBadge? = nil, board: TileBoard? = nil,
         scrollID: String? = nil, @ViewBuilder content: () -> Content,
         @ViewBuilder details: () -> Details = { EmptyView() },
         @ViewBuilder accessory: () -> Accessory = { EmptyView() }) {
        self.title = title
        self.scrollID = scrollID
        self.subtitle = subtitle
        self.badge = badge
        self.board = board
        self.details = details()
        self.accessory = accessory()
        self.content = content()
    }

    var body: some View {
        // The content is inset inside the scroll view so that what reaches over its edges (a button's rim, and at the top
        // the badge in the corner of a tile) is not clipped; the spacing under the header gives that room back.
        let topRoom: CGFloat = 7, bottomRoom: CGFloat = 2
        ScrollViewReader { proxy in
            VStack(spacing: Metrics.tileSpacing - topRoom) {
                if title == nil {
                    details
                } else if let title, !panel.isExpanded || panel.currentPage.tab == nil && panel.currentPage != .settings {
                    PageHeader(title: title, subtitle: subtitle, badge: badge, showsBack: !panel.path.isEmpty, onBack: panel.pop) {
                        details
                    } accessory: {
                        accessory
                    }
                }
                ContentHeight(limit: panel.isExpanded ? nil : max(0, panel.maxPageHeight - Metrics.headerHeight - Metrics.tileSpacing + topRoom)) {
                    ScrollView {
                        Group {
                            if let board { stack.tileBoard(board) } else { stack }
                        }
                        .padding(.top, topRoom)
                        .padding(.bottom, bottomRoom)
                        .padding(.horizontal, Metrics.panelPadding)
                    }
                    // The panel is as wide as its tiles, so a scroller would lie on them; its fading edge says that there is more.
                    .scrollIndicators(panel.isExpanded ? .automatic : .hidden)
                    .scrollPosition($position)
                    .onChange(of: scrollID) { position.scrollTo(edge: .top) }
                    .modifier(BoardScrolling(board: board, position: $position))
                    .onScrollGeometryChange(for: ScrollEdges.self, of: ScrollEdges.init) { _, new in
                        if new != edges { edges = new }
                    }
                    .mask { EdgeFadeMask(edges: edges) }
                    .debugAnchor("scroll")
                }
                // As wide as the glass, so that nothing at the side of the page is cut off by its scroll view.
                .padding(.horizontal, -Metrics.panelPadding)
            }
            .background {
                if let badge, badge.isLamp {
                    // The middle of the badge in the header, beside the button that goes back.
                    let centre = CGPoint(x: 57 + Metrics.panelPadding, y: Metrics.headerHeight / 2 + Metrics.panelPadding)
                    LampLight(tint: badge.tint, isLit: badge.isLit, geometry: LampGeometry(centre: centre, reach: 270))
                        .padding(-Metrics.panelPadding)
                }
            }
            .onChange(of: panel.scrollTarget) { _, target in
                guard let target else { return }
                panel.scrollTarget = nil
                withAnimation(Motion.resolve(Motion.gentle, reduceMotion: reduceMotion)) { proxy.scrollTo(target, anchor: .top) }
            }
            .onChange(of: panel.revealTarget) { _, target in
                guard let target else { return }
                panel.revealTarget = nil
                withAnimation(Motion.resolve(Motion.gentle, reduceMotion: reduceMotion)) { proxy.scrollTo(target) }
            }
        }
    }

    private var stack: some View {
        VStack(spacing: panel.isExpanded ? 16 : Metrics.tileSpacing) { content }
    }
}

/// Scrolls a page while a tile is held at its top or bottom edge, so that it can be dragged past what is in sight.
private struct BoardScrolling: ViewModifier {
    let board: TileBoard?
    @Binding var position: ScrollPosition
    @State private var offset: CGFloat = 0
    @State private var furthest: CGFloat = 0

    func body(content: Content) -> some View {
        if let board {
            content
                .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { board.viewport = $0 }
                .onScrollGeometryChange(for: [CGFloat].self, of: { [$0.contentOffset.y, max($0.contentSize.height - $0.containerSize.height, 0)] }) { _, new in
                    (offset, furthest) = (new[0], new[1])
                }
                .task(id: board.scrollSpeed != 0) {
                    let clock = ContinuousClock()
                    var last = clock.now
                    while board.scrollSpeed != 0, !Task.isCancelled {
                        do { try await Task.sleep(for: .milliseconds(12)) } catch { return }  // the tile was let go
                        let now = clock.now, elapsed = last.duration(to: now) / .seconds(1)
                        last = now
                        let next = min(max(offset + board.scrollSpeed * elapsed, 0), furthest)
                        if next != offset { position.scrollTo(y: next) }
                    }
                }
        } else {
            content
        }
    }
}

/// Gives a scroll view the height of its content, up to a limit beyond which it scrolls. The height
/// is part of the layout, so it changes in the same transaction as the content and animates with it.
/// Measured into state instead, it arrived a frame late and unanimated: a page appeared at zero
/// height, and a group that collapsed cut off everything below it until the rows had moved up.
struct ContentHeight: Layout {
    /// The dashboard window supplies its own height.
    let limit: CGFloat?

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let scrollView = subviews.first else { return .zero }
        guard let limit else { return scrollView.sizeThatFits(proposal) }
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
        .animation(Motion.fade, value: edges)
    }
}

/// The icon of a page header; unlit for a mod that is switched off. A lamp is round, as the badge of a mod with a switch
/// is on its tile, and lights the top of the page.
struct PageBadge {
    var symbol: String
    var tint: Color
    var isLit = true
    var isLamp = false
}

/// The header bar of a page.
struct PageHeader<Details: View, Accessory: View>: View {
    let title: String
    var subtitle: String?
    var badge: PageBadge?
    let showsBack: Bool
    let onBack: () -> Void
    @ViewBuilder let details: Details
    @ViewBuilder let accessory: Accessory

    var body: some View {
        HStack(spacing: 8) {
            if showsBack {
                IconButton("chevron.left", label: String(localized: "Back"), action: onBack)
                    .keyboardShortcut("[", modifiers: .command)
                    .debugAnchor("back")
            }
            if let badge {
                IconBadge(badge.symbol, tint: badge.tint, size: 28, isLit: badge.isLit, isRound: badge.isLamp)
                    .padding(.leading, showsBack ? 0 : 6)
            }
            VStack(alignment: .leading, spacing: 0) {
                Text(title)
                    .font(isTitleAlone ? .pageTitle : .system(size: 15, weight: .bold))
                    .tracking(isTitleAlone ? -0.4 : 0)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .accessibilityAddTraits(.isHeader)
                if let subtitle {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                details
            }
            // On the edge the texts of the tiles below have.
            .padding(.leading, showsBack || badge != nil ? 0 : Metrics.gridTilePadding - Self.margin)
            Spacer(minLength: 8)
            accessory
        }
        // Round buttons sit as far from the side of the glass as from its top, concentric with its corner.
        .padding(.horizontal, Self.margin)
        .frame(height: Metrics.headerHeight)
    }

    private static var margin: CGFloat { (Metrics.headerHeight - Metrics.iconButtonSize) / 2 }

    /// The page of a tab, with nothing in its header but its name.
    private var isTitleAlone: Bool { subtitle == nil && !showsBack && Details.self == EmptyView.self }
}
