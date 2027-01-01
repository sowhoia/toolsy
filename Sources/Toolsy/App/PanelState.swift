import AppKit
import SwiftUI

/// The pages the panel can show. Those with a tab take each other's place; everything else is pushed on top of the tab it
/// was opened from. Add a case here to add a page (and its view in `PanelRootView.page(for:)`).
enum PanelPage: Hashable, Sendable {
    case root
    /// How the Mac is doing and what would help it.
    case optimize
    /// Every app and program that runs, the heaviest by `measure` first, and what can be done about it. `showing` is unfolded.
    case processes(by: ProcessMeasure = .cpu, showing: ProcessGroup.ID? = nil)
    /// Files that can go because something makes them again.
    case cleanUp
    /// Whole apps, with what they leave behind elsewhere.
    case apps
    /// The largest files of the user.
    case largeFiles
    case protection
    /// What was copied lately.
    case clipboard
    /// Files put aside for a moment.
    case shelf
    case notes
    /// How fast the connection is and which programs wait for one.
    case network
    case subscriptions
    case payment(BillingDay)
    case widgets
    case settings
    #if DEBUG
    case gallery
    #endif
    /// The page of the installed mod with this id.
    case mod(String)
    /// Where the user changes the name, colour and icon of the installed mod with this id.
    case modAppearance(String)

    /// The tab the page is, for those the bar at the bottom of the panel leads to.
    var tab: PanelTab? {
        switch self {
        case .root: .home
        case .optimize: .mac
        case .processes: .processes
        case .cleanUp, .apps, .largeFiles: .cleanUp
        case .protection: .protection
        case .clipboard: .clipboard
        case .shelf: .shelf
        case .notes: .notes
        case .network: .network
        case .subscriptions, .payment: .subscriptions
        case .widgets: .widgets
        default: nil
        }
    }
}

/// The tabs of the panel, in the order of the bar at its side in the window.
enum PanelTab: CaseIterable, Sendable {
    case home, mac, processes, cleanUp, protection
    case clipboard, shelf, notes, network
    case subscriptions, widgets

    /// Those the bar at the bottom of the panel has.
    static let compact: [PanelTab] = [.home, .mac, .processes, .cleanUp]

    /// Whether the panel shows its page on top of the tab it was opened from, and only the window in a tab.
    var isTool: Bool {
        switch self {
        case .clipboard, .shelf, .notes, .network: true
        default: false
        }
    }

    /// The digit that opens it in the window together with ⌘. There are nine.
    var digit: Int? {
        PanelTab.allCases.firstIndex(of: self).flatMap { $0 < 9 ? $0 + 1 : nil }
    }

    /// What the tab opens on.
    var page: PanelPage {
        switch self {
        case .home: .root
        case .mac: .optimize
        case .processes: .processes()
        case .cleanUp: .cleanUp
        case .protection: .protection
        case .clipboard: .clipboard
        case .shelf: .shelf
        case .notes: .notes
        case .network: .network
        case .subscriptions: .subscriptions
        case .widgets: .widgets
        }
    }
}

/// A question asked inside the panel instead of a system alert.
struct ConfirmationRequest: Identifiable {
    let id = UUID()
    var title: String
    var message: String?
    /// Shown on an orange banner under the message: what the user must be warned about.
    var warning: String?
    /// Optional list shown under the message, e.g. the commands a mod will run as root.
    var details: [String] = []
    /// Symbol of the badge next to the title; without one a destructive request shows a warning sign.
    var icon: String?
    var iconTint: Color = .ink
    var confirmTitle: String
    /// Nil for a notice that has only the confirm button.
    var cancelTitle: String? = String(localized: "Cancel")
    var isDestructive = false
    /// A notice of work in progress: a spinner instead of buttons, not dismissed by Esc.
    var isProgress = false
    var onConfirm: () -> Void = {}
    var onCancel: () -> Void = {}
}

/// Navigation, in-panel dialogs and visibility of the panel. One instance lives for the life
/// of the app and is in the SwiftUI environment of every page.
@Observable
final class PanelState {
    /// The page of the tab that is open.
    private(set) var tabPage = PanelPage.root
    /// The pages pushed on top of it.
    private(set) var path: [PanelPage] = []
    /// A calendar or process list can move away from the target that originally opened it.
    /// A second request for that target must reapply it, even though the page is the same.
    private(set) var targetRequest = 0
    /// The last navigation, so that the page transition moves the right way.
    private(set) var navigation = Navigation.across

    enum Navigation {
        /// To a page on top of the last one, and back from it.
        case forward, back
        /// From one tab to another.
        case across
    }
    private(set) var dialog: ConfirmationRequest?
    var searchQuery = ""
    var isSearching = false {
        didSet {
            if isSearching { isDropTargeted = false }
            else if oldValue { searchQuery = "" }
        }
    }

    func escapeSearch() {
        if searchQuery.isEmpty { isSearching = false } else { searchQuery = "" }
    }
    /// The menu bar panel and the dashboard window share a single view tree and navigation history.
    private(set) var isExpanded = false
    @ObservationIgnored var expand: () -> Void = {}
    @ObservationIgnored var returnToPanel: () -> Void = {}
    /// Takes the panel out of sight at once, for what needs the screen under it. The window stays.
    @ObservationIgnored var stepAside: () -> Void = {}
    /// Drives the open/close animation of the content; the window itself is shown before it
    /// becomes true and ordered out after it becomes false.
    var isPresented = false {
        didSet {
            guard isPresented != oldValue else { return }
            let presented = isPresented
            for handler in presentationHandlers { handler(presented) }
        }
    }
    /// The tallest the panel's content may be on the current screen.
    var maxHeight: CGFloat = 600
    private(set) var isVisible = false
    /// When the panel last opened (`EnvironmentValues.panelOpenedAt`).
    private(set) var openedAt: TimeInterval = 0
    /// A file is dragged over the panel; it shows where to drop it.
    var isDropTargeted = false
    /// The id of a view the page on screen scrolls to; the page clears it once it has. The view must be laid out by
    /// then: a scroll asked for while a change that adds it still animates goes nowhere.
    var scrollTarget: String?
    /// The same for a view that only has to come into sight: the page scrolls no further than that takes.
    var revealTarget: String?
    /// Where the panel's glass is, in the coordinates of the window's content (top-left origin): a mouse
    /// button released over it, at the end of a drag from another app, does not close the panel.
    @ObservationIgnored var glassFrame: CGRect = .zero

    @ObservationIgnored private var visibilityHandlers: [(Bool) -> Void] = []
    @ObservationIgnored private var samplingHandlers: [(Bool) -> Void] = []
    @ObservationIgnored private var isOccluded = false
    @ObservationIgnored private var presentationHandlers: [(Bool) -> Void] = []
    /// Greater than zero while something outside the panel needs the user (the administrator
    /// prompt); losing focus to it must not close the panel.
    @ObservationIgnored private(set) var holdCount = 0
    /// Set by the panel controller, which keeps the panel open while the open panel is up.
    @ObservationIgnored var chooseFilesHandler: ((NSOpenPanel) async -> [URL])?
    @ObservationIgnored private let announce: @MainActor (String) -> Void

    init(announce: @escaping @MainActor (String) -> Void = VoiceOver.announce) {
        self.announce = announce
    }

    var currentPage: PanelPage { path.last ?? tabPage }

    /// The tallest a page may be, above the bar with the tabs.
    var maxPageHeight: CGFloat {
        max(0, maxHeight - 2 * Metrics.panelPadding - Metrics.tabBarHeight - Metrics.tileSpacing)
    }

    // MARK: Navigation

    func setExpanded(_ expanded: Bool) {
        guard isExpanded != expanded else { return }
        isSearching = false
        isExpanded = expanded
        (scrollTarget, revealTarget) = (nil, nil)
        if expanded {
            // A tool that lay on top of another page has a tab of its own in the window.
            guard let index = path.lastIndex(where: { $0.tab?.isTool == true }) else { return }
            (tabPage, path) = (path[index], Array(path[(index + 1)...]))
        } else if let tab = tabPage.tab, !PanelTab.compact.contains(tab) {
            if tab.isTool { path.insert(tabPage, at: 0) }
            tabPage = .root
        }
    }

    /// Whether `page` takes the place of the open tab rather than lying on top of it.
    private func replacesTab(_ page: PanelPage) -> Bool {
        page.tab.map { isExpanded || !$0.isTool } ?? false
    }

    /// Opens `page`: on top of the current one, or, when it is that of a tab, in its tab. One that only the window has
    /// opens there.
    func push(_ page: PanelPage) {
        isSearching = false
        guard page != currentPage else {
            repeatTarget(page)
            return
        }
        guard replacesTab(page) else {
            navigation = .forward
            withAnimation(Motion.gentle) { path.append(page) }
            return
        }
        navigation = .across
        withAnimation(Motion.tab) { (tabPage, path) = (page, []) }
        if !isExpanded, let tab = page.tab, !PanelTab.compact.contains(tab) { expand() }
    }

    /// Opens a tab. The one that is open goes back to its first page.
    func select(_ tab: PanelTab) {
        isSearching = false
        guard tabPage.tab == tab else { return push(tab.page) }
        switch tabPage {
        case .payment, .apps, .largeFiles: return push(tab.page)
        default: break
        }
        guard !path.isEmpty else { return }
        navigation = .back
        withAnimation(Motion.gentle) { path = [] }
    }

    func pop() {
        isSearching = false
        guard !path.isEmpty else { return }
        navigation = .back
        withAnimation(Motion.gentle) { _ = path.removeLast() }
    }

    /// Shows `page` at once, in its tab or directly on top of the dashboard (used when opening from the menu).
    func show(_ page: PanelPage) {
        isSearching = false
        if page == currentPage { repeatTarget(page) }
        navigation = .forward
        (tabPage, path) = replacesTab(page) ? (page, []) : (.root, [page])
    }

    private func repeatTarget(_ page: PanelPage) {
        switch page {
        case .payment, .processes: targetRequest &+= 1
        default: break
        }
    }

    // MARK: Dialogs

    /// Shows `request`. A dialog still on screen is cancelled first, so every request gets an answer.
    func confirm(_ request: ConfirmationRequest) {
        isSearching = false
        if dialog != nil { dismissDialog(confirmed: false) }
        withAnimation(Motion.snappy) { dialog = request }
        // The page that VoiceOver's focus was on is hidden from it now; say what took its place.
        announce(request.title)
    }

    /// Removes a progress notice shown with `confirm`, unless another dialog has replaced it.
    func dismissProgress() {
        guard dialog?.isProgress == true else { return }
        withAnimation(Motion.snappy) { dialog = nil }
    }

    /// Shows `request` and returns whether it was confirmed. Closing the panel cancels it.
    func ask(_ request: ConfirmationRequest) async -> Bool {
        await withCheckedContinuation { continuation in
            var request = request
            let confirm = request.onConfirm, cancel = request.onCancel
            request.onConfirm = { confirm(); continuation.resume(returning: true) }
            request.onCancel = { cancel(); continuation.resume(returning: false) }
            self.confirm(request)
        }
    }

    /// Keeps the panel open while `work` waits for something outside it, such as a system prompt.
    func holdingOpen<T>(_ work: () async throws -> T) async rethrows -> T {
        holdCount += 1
        defer { holdCount -= 1 }
        return try await work()
    }

    func dismissDialog(confirmed: Bool) {
        guard let request = dialog else { return }
        withAnimation(Motion.snappy) { dialog = nil }
        confirmed ? request.onConfirm() : request.onCancel()
    }

    /// Shows `openPanel` above the panel and returns the chosen files (empty if cancelled).
    func chooseFiles(_ openPanel: NSOpenPanel) async -> [URL] {
        await chooseFilesHandler?(openPanel) ?? []
    }

    // MARK: Visibility

    /// `handler(true)` runs when the panel starts to appear and `handler(false)` after it has
    /// disappeared. Work that only matters while the panel is visible starts and stops here.
    func addVisibilityHandler(_ handler: @escaping (_ isVisible: Bool) -> Void) {
        visibilityHandlers.append(handler)
        if isVisible { handler(true) }
    }

    func setVisible(_ visible: Bool) {
        guard visible != isVisible else { return }
        isVisible = visible
        if visible { openedAt = CACurrentMediaTime() }
        // A scroll asked for just before the panel closed belongs to that opening.
        if !visible { (scrollTarget, revealTarget) = (nil, nil) }
        for handler in visibilityHandlers { handler(visible) }
        if !isOccluded { for handler in samplingHandlers { handler(visible) } }
    }

    /// An obscured or minimised dashboard still owns its dialogs, scans and pending edits.
    /// Only the live readings are suspended until it comes back into view.
    func setOccluded(_ occluded: Bool) {
        guard isOccluded != occluded else { return }
        isOccluded = occluded
        if isVisible { for handler in samplingHandlers { handler(!occluded) } }
    }

    func addSamplingHandler(_ handler: @escaping (Bool) -> Void) {
        samplingHandlers.append(handler)
        if isVisible && !isOccluded { handler(true) }
    }

    /// Runs synchronously when `isPresented` changes (e.g. when an animated hide begins).
    func addPresentationHandler(_ handler: @escaping (_ isPresented: Bool) -> Void) {
        presentationHandlers.append(handler)
    }
}
