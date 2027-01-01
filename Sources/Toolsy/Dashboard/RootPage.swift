import SwiftUI

/// The preview in the window is the panel at its real width. Its catalogue scrolls independently so the
/// page being arranged stays in sight, even at the end of a long list of mods.
struct RootPage: View {
    @Environment(DashboardStore.self) private var dashboard
    @Environment(PanelState.self) private var panel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var board = TileBoard()
    @State private var sourcePage: String?

    var body: some View {
        HStack(alignment: .top, spacing: 20) {
            PageScaffold(nil, board: board, scrollID: dashboard.page) {
                if let error = dashboard.saveError {
                    InlineBanner(error, action: .init(title: String(localized: "Try again"), perform: dashboard.save))
                }
                if dashboard.isEditing, dashboard.editedPart == .look, !panel.isExpanded {
                    LookEditor()
                } else {
                    pages
                    if !panel.isExpanded, dashboard.isArranging {
                        TileCatalogue()
                        ResetDashboardButton()
                    }
                }
            } details: {
                PageSwitcher(board: board)
            }
            .frame(width: panel.isExpanded ? Metrics.panelWidth - 2 * Metrics.panelPadding : nil)
            if panel.isExpanded { inspector }
        }
        .frame(maxWidth: 1160, alignment: .top)
        .background {
            if !panel.isExpanded {
                PageSwipeView { offset in
                    guard panel.currentPage == .root, panel.isPresented, !panel.isSearching, panel.dialog == nil,
                          board.drag == nil, let id = dashboard.neighbour(offset) else { return }
                    withAnimation(Motion.resolve(Motion.tab, reduceMotion: reduceMotion)) { dashboard.show(page: id) }
                }
            }
        }
        .onChange(of: dashboard.isArranging) {
            board.cancel()
            if !dashboard.isArranging { dashboard.selection = nil }
            dashboard.expanded = nil
            dashboard.choosingTool = nil
        }
        .onChange(of: board.drag?.token) { _, token in sourcePage = token == nil ? nil : dashboard.page }
    }

    /// A drag belongs to its source tile. Keep that page mounted off the board while another page opens
    /// under the pointer, until the gesture ends.
    private var pages: some View {
        let visible = dashboard.page
        let pages = dashboard.layout.allPages.filter { $0.id == visible || $0.id == sourcePage }
        return ZStack(alignment: .top) {
            ForEach(pages) { item in
                page(item)
                    .frame(height: item.id == visible ? nil : 0, alignment: .top)
                    .offset(x: item.id == visible ? 0 : -2 * Metrics.panelWidth)
                    .opacity(item.id == visible ? 1 : 0)
                    .accessibilityHidden(item.id != visible)
                    .transition(DashboardTransition(store: dashboard, reduceMotion: reduceMotion))
            }
        }
    }

    private func page(_ page: DashboardPage) -> some View {
        let home = page.id == DashboardPage.home
        return VStack(spacing: Metrics.tileSpacing) {
            if dashboard.isArranging { PageOptions(page: page) }
            if home {
                if !dashboard.isEditing, !panel.isExpanded { UpdateBanner() }
                if panel.isExpanded, dashboard.layout.showsDeviceLine { DeviceLine(showsModel: true) }
                if !dashboard.isArranging, dashboard.layout.showsCondition { ConditionStrip() }
                if dashboard.isArranging {
                    ModsArrangement(place: .aboveDashboard)
                } else if !panel.isExpanded {
                    ModsSection(place: .aboveDashboard)
                }
            }
            DashboardView(page: page)
            if home {
                if dashboard.isArranging {
                    ModsArrangement(place: .belowDashboard)
                } else if !panel.isExpanded {
                    ModsSection(place: .belowDashboard)
                }
            }
        }
    }

    private var inspector: some View {
        PageScaffold(nil) {
            VStack(spacing: 14) {
                if dashboard.isEditing, dashboard.editedPart == .look {
                    LookEditor(showsPreview: false)
                } else {
                    if dashboard.isArranging {
                        Text("Drag tiles, pull a corner to resize")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, Metrics.gridTilePadding)
                            .padding(.top, 8)
                    } else if dashboard.isHome {
                        ModsSection(place: .aboveDashboard)
                        ModsSection(place: .belowDashboard)
                    }
                    TileCatalogue()
                    if dashboard.isArranging { ResetDashboardButton() }
                }
            }
        }
        .frame(maxWidth: .infinity)
        .debugAnchor("catalogue-scroll")
    }
}
