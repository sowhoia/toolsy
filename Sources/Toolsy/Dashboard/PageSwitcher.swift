import SwiftUI

/// Two page titles fit on the panel. With more pages the symbols keep their places, even during a drag.
struct PageSwitcher: View {
    var board: TileBoard?
    @Environment(DashboardStore.self) private var store
    @Environment(PanelState.self) private var panel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let pages = store.layout.allPages
        let device = store.isHome && store.layout.showsDeviceLine && !store.isEditing && !panel.isExpanded
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: pages.count <= 2 ? 16 : 4) {
                    ForEach(pages) { page in
                        pageButton(page, named: pages.count <= 2, compact: device || store.catalogueFeedback != nil)
                    }
                    if pages.count > 2 {
                        Text(store.layout.title(of: store.current))
                            .font(.system(size: 16, weight: .bold))
                            .lineLimit(1)
                            .padding(.leading, 4)
                            .accessibilityHidden(true)
                    }
                }
                if let feedback = store.catalogueFeedback {
                    Label(feedback, systemImage: "checkmark")
                        .font(.system(size: 11, weight: .medium))
                        .lineLimit(1)
                        .foregroundStyle(.secondary)
                        .transition(.opacity)
                        .debugAnchor("catalogue-confirmation")
                } else if device {
                    DeviceLine(showsModel: true)
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(String(localized: "Dashboard pages"))
            Spacer(minLength: 0)
            if store.isEditing {
                IconButton("plus", label: String(localized: "Add page")) {
                    withAnimation(Motion.resolve(Motion.tab, reduceMotion: reduceMotion)) {
                        store.editedPart = .arrangement
                        store.addPage()
                    }
                }
                .disabled(!store.canAddPage)
                .debugAnchor("page-add")
            } else if !panel.isExpanded || panel.currentPage == .root {
                IconButton("slider.horizontal.3", label: String(localized: "Customise")) {
                    withAnimation(Motion.resolve(Motion.gentle, reduceMotion: reduceMotion)) {
                        store.customise(in: panel)
                    }
                }
                .debugAnchor("edit-widgets")
            }
        }
        .padding(.leading, Metrics.gridTilePadding)
        .padding(.trailing, 5)
        .frame(height: Metrics.headerHeight)
        .background {
            ForEach([-1, 1], id: \.self) { offset in
                if let id = store.neighbour(offset) {
                    Button { select(id) } label: { Color.clear }
                        .keyboardShortcut(offset < 0 ? "[" : "]", modifiers: [.command, .shift])
                        .hidden()
                }
            }
        }
        .task(id: store.catalogueFeedback) {
            guard let feedback = store.catalogueFeedback else { return }
            VoiceOver.announce(feedback)
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            withAnimation(Motion.fade) { store.catalogueFeedback = nil }
        }
        .debugAnchor("page-switcher")
    }

    private func pageButton(_ page: DashboardPage, named: Bool, compact: Bool) -> some View {
        let active = page.id == store.page
        let name = store.layout.title(of: page)
        let symbol = store.layout.symbol(of: page)
        return Button { select(page.id) } label: {
            HStack(spacing: 6) {
                SymbolImage(symbol, renderingMode: .monochrome)
                    .font(.system(size: 14, weight: .semibold))
                    .frame(width: named ? 17 : 26)
                if named {
                    Text(name).font(.system(size: 16, weight: .bold)).lineLimit(1).minimumScaleFactor(0.87)
                }
            }
            .foregroundStyle(active ? .primary : .secondary)
            .frame(height: compact ? 22 : 28)
            .contentShape(.rect)
        }
        .buttonStyle(RowButtonStyle())
        .accessibilityLabel(name)
        .accessibilityAddTraits(active ? [.isSelected, .isHeader] : [])
        .help(name)
        .background {
            if let board, store.isArranging { PageDropTarget(board: board, id: page.id) }
        }
        .debugAnchor("page:\(page.id)")
    }

    private func select(_ id: String) {
        withAnimation(Motion.resolve(Motion.tab, reduceMotion: reduceMotion)) { store.show(page: id) }
    }
}

/// Each page button is a fixed, one-slot grid on the drag board. A pause opens the destination so the
/// user can choose an exact place there. No tile changes pages until the button is released.
private struct PageDropTarget: View {
    let board: TileBoard
    let id: String
    @Environment(DashboardStore.self) private var store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var owner = UUID()

    private var key: String { "page:\(id)" }

    var body: some View {
        let over = board.drag?.target.grid == key && board.drag?.isSettling == false
        RoundedRectangle(cornerRadius: Metrics.innerRadius)
            .fill(Color.ink.opacity(over ? 0.18 : 0))
            .padding(-3)
            .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { frame in
                board.update(key, target(frame), by: owner)
            }
            .task(id: over) {
                guard over, store.page != id else { return }
                do { try await Task.sleep(for: .milliseconds(480)) } catch { return }
                withAnimation(Motion.resolve(Motion.tab, reduceMotion: reduceMotion)) { store.show(page: id) }
            }
            .onDisappear { board.remove(key, by: owner) }
            .allowsHitTesting(false)
    }

    private func target(_ frame: CGRect) -> TileBoard.Grid {
        let geometry = GridGeometry(width: frame.width, tileHeight: frame.height, shape: .rows)
        return TileBoard.Grid(geometry: geometry, frame: .zero, tiles: [], span: { _ in TileSpan(columns: 1) },
                              face: { _, _ in AnyView(Image(systemName: "arrow.down.to.line")) },
                              receive: { [store, id, reduceMotion] key, _, _ in
            let tile = WidgetID(rawValue: key)
            withAnimation(Motion.resolve(Motion.tab, reduceMotion: reduceMotion)) {
                store.show(page: id)
                store.move(tile, toPage: id)
            }
        }, pinnedFrame: frame)
    }
}

/// The first page is pinned, but its name and icon are still the user's.
struct PageOptions: View {
    let page: DashboardPage
    @Environment(DashboardStore.self) private var store
    @Environment(PanelState.self) private var panel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var choosingSymbol = false

    private static let symbols = [
        "square.grid.2x2.fill", "wrench.and.screwdriver.fill", "house.fill", "briefcase.fill", "star.fill", "heart.fill",
        "display", "cpu", "memorychip", "network", "wifi", "internaldrive.fill",
        "doc.on.clipboard", "note.text", "tray.fill", "folder.fill", "calendar", "clock.fill",
        "headphones", "music.note", "camera.fill", "paintpalette.fill", "gamecontroller.fill", "bolt.fill"
    ]

    var body: some View {
        let layout = store.layout
        let motion = Motion.resolve(Motion.snappy, reduceMotion: reduceMotion)
        HStack(spacing: 8) {
            IconButton(layout.symbol(of: page), label: String(localized: "Page icon"), isOn: choosingSymbol) {
                withAnimation(motion) { choosingSymbol.toggle() }
            }
            .debugAnchor("page-symbol")
            TextFieldRow(placeholder: String(localized: "Page name"), value: layout.title(of: page)) {
                store.setName($0, ofPage: page.id)
            }
            .debugAnchor("page-name")
            if let index = layout.pages.firstIndex(where: { $0.id == page.id }) {
                ForEach([-1, 1], id: \.self) { offset in
                    let earlier = offset < 0
                    SymbolButton(symbol: earlier ? "chevron.left" : "chevron.right",
                                 label: earlier ? String(localized: "Move Earlier") : String(localized: "Move Later")) {
                        withAnimation(motion) { store.movePage(page.id, to: index + offset) }
                    }
                    .disabled(!layout.pages.indices.contains(index + offset))
                    .debugAnchor(earlier ? "page-earlier" : "page-later")
                }
                SymbolButton(symbol: "trash", label: String(localized: "Remove page"), kind: .destructive, action: remove)
                    .debugAnchor("page-remove")
            }
        }
        .padding(.horizontal, 5)
        if choosingSymbol {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 6), spacing: 4) {
                ForEach(Self.symbols, id: \.self) { symbol in
                    SymbolCell(symbol: symbol, isSelected: symbol == layout.symbol(of: page)) {
                        withAnimation(motion) {
                            store.setSymbol(symbol, ofPage: page.id)
                            choosingSymbol = false
                        }
                    }
                    .debugAnchor("page-symbol:\(symbol)")
                }
            }
            .padding(.vertical, 4)
            .transition(.opacity)
        }
    }

    private func remove() {
        let remove = { [store, page, reduceMotion] in
            withAnimation(Motion.resolve(Motion.tab, reduceMotion: reduceMotion)) { store.removePage(page.id) }
        }
        guard !page.widgets.isEmpty else { return remove() }
        panel.confirm(ConfirmationRequest(
            title: String(localized: "Remove “\(store.layout.title(of: page))”?"),
            message: String(localized: "This removes the page and its tiles. Your data and mods stay."),
            confirmTitle: String(localized: "Remove page"), isDestructive: true, onConfirm: remove
        ))
    }
}

struct WidgetPageRow: View {
    let id: WidgetID
    @Environment(DashboardStore.self) private var store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let layout = store.layout
        let page = layout.page(containing: id)
        if page != nil || id.modTile != nil {
            let label = String(localized: "Page")
            HStack(spacing: 8) {
                ControlLabel(label, icon: "square.grid.2x2").accessibilityHidden(true)
                Spacer(minLength: 8)
                MenuPicker(selection: Binding(
                    get: { page?.id ?? DashboardPage.home },
                    set: { target in
                        withAnimation(Motion.resolve(Motion.tab, reduceMotion: reduceMotion)) { store.move(id, toPage: target) }
                    }
                ), options: layout.allPages.map {
                    PickerOption(value: $0.id, label: layout.title(of: $0), icon: layout.symbol(of: $0))
                }, label: label, fillsWidth: true)
                .frame(maxWidth: 204)
            }
            .frame(minHeight: Metrics.rowMinHeight)
            .disabled(layout.pages.isEmpty)
            .debugAnchor("option-page")
        }
    }
}

struct MoveToPageMenu: View {
    let id: WidgetID
    @Environment(DashboardStore.self) private var store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let layout = store.layout
        if !layout.pages.isEmpty {
            Menu(String(localized: "Move to page"), systemImage: "rectangle.on.rectangle") {
                ForEach(layout.allPages) { page in
                    Button(layout.title(of: page), systemImage: layout.symbol(of: page)) {
                        withAnimation(Motion.resolve(Motion.gentle, reduceMotion: reduceMotion)) { store.move(id, toPage: page.id) }
                    }
                    .disabled(page.id == store.page)
                }
            }
        }
    }
}

struct DashboardTransition: Transition {
    let store: DashboardStore
    let reduceMotion: Bool

    func body(content: Content, phase: TransitionPhase) -> some View {
        let distance: CGFloat = reduceMotion ? 0 : store.advancing ? 84 : -84
        content
            .offset(x: phase.isIdentity ? 0 : phase == .willAppear ? distance : -distance)
            .opacity(phase.isIdentity ? 1 : 0)
    }
}

/// A trackpad sends many samples followed by momentum. Lock the axis early and turn just one page per gesture.
struct PageSwipe {
    private var x: CGFloat = 0
    private var y: CGFloat = 0
    private var finished = false

    mutating func step(dx: CGFloat, dy: CGFloat, began: Bool) -> Int? {
        if began { self = PageSwipe() }
        guard !finished else { return nil }
        x += dx
        y += dy
        if abs(y) >= 12 && abs(y) >= abs(x) { finished = true }
        guard !finished, abs(x) >= 42, abs(x) > 1.6 * abs(y) else { return nil }
        finished = true
        return x < 0 ? 1 : -1
    }
}

/// Observe only this window's two-finger scrolls, leaving ordinary scrolling and slider drags to their controls.
struct PageSwipeView: NSViewRepresentable {
    let turn: (Int) -> Void

    func makeNSView(context: Context) -> Observer { Observer() }
    func updateNSView(_ view: Observer, context: Context) { view.turn = turn }

    final class Observer: NSView {
        var turn: ((Int) -> Void)?
        private var swipe = PageSwipe()
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                guard event.hasPreciseScrollingDeltas, event.momentumPhase.isEmpty,
                      !event.phase.intersection([.began, .changed]).isEmpty else { return event }
                let number = event.windowNumber, dx = event.scrollingDeltaX, dy = event.scrollingDeltaY
                let began = event.phase.contains(.began)
                MainActor.assumeIsolated {
                    guard let self, self.window?.windowNumber == number else { return }
                    if let offset = self.swipe.step(dx: dx, dy: dy, began: began) {
                        self.turn?(offset)
                    }
                }
                return event
            }
        }

        isolated deinit {
            if let monitor { NSEvent.removeMonitor(monitor) }
        }
    }
}
