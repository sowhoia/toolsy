import SwiftUI

/// The SwiftUI root of the panel: the current page, page transitions, the in-panel dialog and
/// the open/close animation. The panel takes the height of its page at the top of a window that
/// is as tall as the panel may get (see `PanelPlacement`).
struct PanelRootView: View {
    @Environment(PanelState.self) private var panel
    @Environment(ModsModel.self) private var mods
    @Environment(ProtectionModel.self) private var protection
    @Environment(SubscriptionStore.self) private var subscriptions
    @Environment(DashboardStore.self) private var dashboard
    @Environment(ShelfModel.self) private var shelf
    @Environment(AppsModel.self) private var apps
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var condition = MacConditionModel()
    @State private var editing: Subscription?

    var body: some View {
        Group {
            if panel.isExpanded {
                contents
                    .debugAnchor("panel")
            } else {
                contents
                    .padding(Metrics.panelPadding)
                    .frame(width: Metrics.panelWidth)
                    .clipShape(.rect(cornerRadius: Metrics.panelRadius))
                    .panelGlass(isClearing: true)
                    .fixedSize(horizontal: false, vertical: true)
                    .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { panel.glassFrame = $0 }
                    .debugAnchor("panel")
                    .padding(Metrics.panelInset)
                    .scaleEffect(panel.isPresented || reduceMotion ? 1 : 0.96, anchor: .top)
                    .offset(y: panel.isPresented || reduceMotion ? 0 : -6)
                    .opacity(panel.isPresented ? 1 : 0)
                    .frame(maxHeight: .infinity, alignment: .top)
            }
        }
        .environment(condition)
        .onChange(of: panel.isVisible) { _, isVisible in
            if isVisible { condition.restart() }
        }
        .environment(\.panelOpenedAt, panel.openedAt)
        .environment(\.figureStyle, dashboard.layout.figures)
    }

    private var contents: some View {
        ZStack(alignment: panel.isExpanded ? .center : .top) {
            Group {
                if panel.isExpanded {
                    WorkspaceView(search: { panel.isSearching = true }) {
                        page(for: panel.currentPage).id(panel.currentPage).id(panel.targetRequest)
                    }
                    .sheet(item: $editing) { item in
                        SubscriptionEditor(item: item) { saved in
                            if let day = saved.nextPayment(from: subscriptions.today) {
                                panel.push(.payment(day))
                            }
                        }
                    }
                } else {
                    VStack(spacing: Metrics.tileSpacing) {
                        ZStack(alignment: .top) {
                            page(for: panel.currentPage)
                                .id(panel.currentPage)
                                .transition(PageTransition(panel: panel, reduceMotion: reduceMotion))
                        }
                        PanelBar()
                    }
                    .background {
                        Button(String(localized: "Search Toolsy")) { panel.isSearching = true }
                            .keyboardShortcut("k", modifiers: .command)
                            .frame(width: 0, height: 0)
                            .opacity(0)
                            .accessibilityHidden(true)
                    }
                }
            }
            .frame(height: panel.isSearching && !panel.isExpanded ? 0 : nil)
            .opacity(panel.isSearching && !panel.isExpanded ? 0 : 1)
            .opacity(panel.dialog == nil ? 1 : 0.35)
            .blur(radius: panel.dialog == nil || reduceMotion ? 0 : 2)
            .allowsHitTesting(panel.dialog == nil && !panel.isSearching)
            // Its keyboard shortcuts too: Return would also press the page's default button (Done while the
            // dashboard is edited), and ⌘[ would go back underneath the dialog. The dialog stays enabled.
            .disabled(panel.dialog != nil || panel.isSearching)
            .accessibilityHidden(panel.dialog != nil || panel.isSearching)
            .overlay {
                if panel.isDropTargeted {
                    DropTarget(purpose: dropPurpose).transition(.opacity)
                }
            }

            if panel.isSearching, panel.dialog == nil {
                WorkspaceSearch(close: { panel.isSearching = false }, edit: { editing = $0 })
                    .zIndex(1)
            }
            if let request = panel.dialog {
                ConfirmationDialog(
                    request: request,
                    onConfirm: { panel.dismissDialog(confirmed: true) },
                    onCancel: { panel.dismissDialog(confirmed: false) }
                )
                .frame(maxWidth: panel.isExpanded ? 460 : .infinity)
                .padding(.top, panel.isExpanded ? 0 : Metrics.headerHeight + Metrics.tileSpacing)
                .transition(.scale(scale: reduceMotion ? 1 : 0.94).combined(with: .opacity))
                .zIndex(1)
            }
        }
        .animation(Motion.fade, value: panel.isDropTargeted)
        .background {
            ShelfDrop(shelf: shelf, filesOnly: dropPurpose != .keep,
                      enabled: panel.dialog == nil && !panel.isSearching && (dropPurpose != .scan || canScan),
                      targeted: { panel.isDropTargeted = $0 }, files: accept)
        }
        .onChange(of: panel.currentPage) { panel.isDropTargeted = false }
    }

    /// A file dragged to the antivirus is never a request to install a mod, nor one dragged to the mods for the shelf.
    private var dropPurpose: DropPurpose {
        if panel.currentPage == .apps { return .reviewApp }
        guard panel.isExpanded else { return .keep }
        return switch panel.currentPage {
        case .protection: .scan
        case .widgets: .install
        default: .keep
        }
    }

    private var canScan: Bool { !protection.isSimulated && protection.canScan && !protection.isBusy }

    private func accept(_ files: [URL]) -> Bool {
        switch dropPurpose {
        case .reviewApp:
            guard files.count == 1, let app = files.first, app.pathExtension.lowercased() == "app" else { return false }
            apps.drop(app)
        case .scan:
            guard canScan else { return false }
            protection.scan(.selection, selection: files)
        case .install: mods.install(files)
        case .keep:
            let dropped = DroppedFiles(files)
            if !dropped.others.isEmpty { shelf.add(dropped.others) }
            if !dropped.mods.isEmpty { mods.install(dropped.mods) }
        }
        return true
    }

    @ViewBuilder
    private func page(for page: PanelPage) -> some View {
        switch page {
        case .root:
            if panel.isExpanded {
                WorkspaceOverview { editing = .draft(on: subscriptions.today) }
            } else {
                RootPage()
            }
        case .widgets: RootPage()
        case .protection: ProtectionPage()
        case .subscriptions: SubscriptionsPage()
        case .payment(let day): SubscriptionsPage(showing: day)
        case .optimize: OptimizePage()
        case .processes(let measure, let group): ProcessesPage(by: measure, showing: group)
        case .cleanUp:
            if panel.isExpanded { CleanUpWorkspace() } else { CleanUpPage() }
        case .apps: AppsPage()
        case .largeFiles: LargeFilesPage()
        case .clipboard: ClipboardPage()
        case .shelf: ShelfPage()
        case .notes: NotesPage()
        case .network: NetworkPage()
        case .settings: SettingsPage()
        #if DEBUG
        case .gallery: GalleryPage()
        #endif
        case .mod(let id): ModPage(id: id)
        case .modAppearance(let id): ModAppearancePage(id: id)
        }
    }
}

/// What a file dropped on the page is for.
private enum DropPurpose {
    case scan, install, keep, reviewApp

    var symbol: String {
        switch self {
        case .scan: "shield.lefthalf.filled"
        case .install: "square.and.arrow.down.fill"
        case .keep: "tray.and.arrow.down.fill"
        case .reviewApp: "app.badge.checkmark"
        }
    }

    var title: String {
        switch self {
        case .scan: String(localized: "Drop to scan")
        case .install: String(localized: "Drop to install")
        case .keep: String(localized: "Drop to put on the shelf")
        case .reviewApp: String(localized: "Drop an app to review its files")
        }
    }

    var note: String {
        switch self {
        case .scan: String(localized: "Scans run locally on demand. Toolsy leaves every file in place.")
        case .install: String(localized: "Toolsy asks before it installs anything.")
        case .keep: String(localized: "A mod is installed instead, once you confirm.")
        case .reviewApp: String(localized: "Nothing moves to the Trash until you confirm.")
        }
    }
}

/// Make the operation explicit before a file is dropped.
private struct DropTarget: View {
    let purpose: DropPurpose

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Metrics.tileRadius, style: .continuous)
        VStack(spacing: 8) {
            Image(systemName: purpose.symbol)
                .font(.system(size: 28, weight: .medium))
            Text(purpose.title)
                .font(.system(size: 14, weight: .semibold))
            Text(purpose.note)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            shape.fill(.regularMaterial)
            shape.fill(Color.ink.opacity(0.06))
        }
        .overlay {
            shape.strokeBorder(Color.ink, style: StrokeStyle(lineWidth: 1.5, dash: [1.5, 5]))
        }
        .allowsHitTesting(false)
    }
}

/// Pages slide in from the trailing edge when pushed and from the leading edge when popped; one tab comes into focus as the
/// other goes out of it, for neither is before the other.
/// The direction is read when the transition runs, not when the outgoing page last rendered,
/// so the outgoing page always leaves the opposite way. The page that leaves has faded before the
/// one that arrives shows, so the text of one is never read through the other.
private struct PageTransition: Transition {
    let panel: PanelState
    let reduceMotion: Bool

    func body(content: Content, phase: TransitionPhase) -> some View {
        let direction: CGFloat = switch panel.navigation {
        case .forward: 1
        case .back: -1
        case .across: 0
        }
        let offset: CGFloat = switch phase {
        case .willAppear: direction * 60
        case .identity: 0
        case .didDisappear: -direction * 60
        }
        content
            .offset(x: reduceMotion ? 0 : offset)
            .blur(radius: direction == 0 && !phase.isIdentity && !reduceMotion ? 10 : 0)
            .animation(phase == .didDisappear ? .easeOut(duration: 0.1) : .easeIn(duration: 0.18).delay(0.06)) {
                $0.opacity(phase.isIdentity ? 1 : 0)
            }
    }
}
