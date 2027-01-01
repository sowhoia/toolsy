import AppKit
import Observation

/// Ask only the app in the reviewed location. A second copy with the same identifier must not be quit.
struct AppExit {
    var request: (InstalledApp) async -> Bool
    static let simulated = AppExit { _ in true }
    static let live = AppExit { app in
        func running() -> [NSRunningApplication] {
            NSWorkspace.shared.runningApplications.filter { $0.bundleURL?.path == app.id && !$0.isTerminated }
        }
        let open = running()
        guard open.allSatisfy({ $0.bundleIdentifier == app.bundleID && $0.terminate() }) else { return false }
        for process in open where !process.isTerminated {
            await MacProcessCalls().waitForExit(of: process.processIdentifier, within: AppQuitting.patience)
        }
        return running().isEmpty
    }
}

@Observable
final class AppsModel {
    enum Order: CaseIterable { case size, name, lastUse }
    var order = Order.size
    var query = ""
    var onlyUnused = false
    var cursor: String?
    private(set) var inventory = AppRemoval.Inventory()
    private(set) var selected: String?
    private(set) var review: AppRemoval.Review?
    private(set) var included: Set<String> = []
    private(set) var scanning = false
    private(set) var scanned = false
    var issue: String?
    let trash = CleanUpTrash()
    let disk: CleanUpDisk?
    @ObservationIgnored private let panel: PanelState
    @ObservationIgnored private let exit: AppExit
    @ObservationIgnored private let worker = CleanUpWorker()
    @ObservationIgnored private var scanTask: Task<Void, Never>?
    @ObservationIgnored private var reviewTask: Task<Void, Never>?
    @ObservationIgnored private var pendingDrop: String?

    init(home: URL, panel: PanelState, isSimulated: Bool, exit: AppExit? = nil) {
        disk = CleanUpDisk(home: home, isSimulated: isSimulated)
        self.panel = panel
        self.exit = exit ?? (isSimulated ? .simulated : .live)
        panel.addVisibilityHandler { [weak self] visible in if !visible { self?.stop() } }
    }

    var apps: [InstalledApp] { inventory.apps }
    var current: InstalledApp? { apps.first { $0.id == selected } }
    var estimate: Int64? {
        guard scanned else { return nil }
        return apps.filter { !$0.protected }.compactMap(\.size).reduce(0, +)
    }

    var visible: [InstalledApp] {
        let cutoff = Calendar.current.date(byAdding: .month, value: -6, to: .now) ?? .distantPast
        let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return apps.filter { app in
            (!onlyUnused || app.unused(since: cutoff)) &&
                (search.isEmpty || app.id.localizedStandardContains(search) || app.bundleID.localizedStandardContains(search))
        }.sorted { a, b in
            if order == .size, a.size != b.size { return a.size ?? -1 > b.size ?? -1 }
            if order == .lastUse, a.lastUse != b.lastUse { return a.lastUse ?? .distantFuture < b.lastUse ?? .distantFuture }
            return a.name == b.name ? a.id < b.id : a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
    }

    func stop() {
        scanTask?.cancel()
        reviewTask?.cancel()
        scanning = false
    }

    func start() {
        guard panel.isVisible, !scanning, !trash.busy else { return }
        if !scanned { scan() }
        else if let current, review == nil { select(current) }
        else if panel.isExpanded, current == nil, let first = visible.first { select(first) }
    }

    func scan() {
        guard !trash.busy else { return }
        stop()
        guard let disk else { issue = String(localized: "Toolsy couldn’t open the home folder."); return }
        issue = nil
        scanned = false
        scanning = true
        selected = nil
        review = nil
        let removal = AppRemoval(disk: disk)
        scanTask = Task {
            let result = await worker.run { cancelled -> AppRemoval.Inventory? in
                #if DEBUG
                do { try disk.seedApps() } catch { return nil }
                #endif
                return removal.inventory(isCancelled: cancelled)
            }
            guard !Task.isCancelled else { return }
            guard let result else {
                scanning = false
                issue = String(localized: "Couldn’t read the Applications folders. Check access and scan again.")
                return
            }
            inventory = result
            if result.incomplete { issue = String(localized: "Some apps couldn’t be read. Check access and scan again.") }
            if let pendingDrop {
                self.pendingDrop = nil
                openDrop(pendingDrop)
            }
            for (index, app) in result.apps.enumerated() {
                let size = await worker.run { cancelled in
                    try? CleanUpSurvey.size(of: app.item, simulated: disk.simulated, isCancelled: cancelled)
                }
                guard !Task.isCancelled else { return }
                inventory.apps[index].size = size
            }
            scanning = false
            scanned = true
            if panel.isExpanded, selected == nil, let first = visible.first { select(first) }
        }
    }

    func drop(_ url: URL) {
        guard !trash.busy, url.isFileURL else { return }
        let path = url.path
        if scanning && apps.isEmpty { pendingDrop = path }
        else if apps.contains(where: { $0.id == path }) { openDrop(path) }
        else {
            pendingDrop = path
            scan()
        }
    }

    private func openDrop(_ path: String) {
        guard let app = apps.first(where: { $0.id == path }) else {
            issue = String(localized: "Drop an installed app from Applications. Links and other locations aren’t supported.")
            return
        }
        query = ""
        onlyUnused = false
        select(app)
    }

    func back() {
        reviewTask?.cancel()
        selected = nil
        review = nil
    }

    func select(_ app: InstalledApp) {
        guard !trash.busy, let disk else { return }
        back()
        cursor = app.id
        selected = app.id
        included = []
        guard !app.protected else { return }
        let snapshot = inventory
        reviewTask = Task {
            let review = await worker.run { AppRemoval(disk: disk).review(app, in: snapshot, isCancelled: $0) }
            guard !Task.isCancelled else { return }
            self.review = review
            included = Set(review.items.filter { !$0.byName }.map(\.id))
        }
    }

    func choose(_ id: String, _ chosen: Bool) {
        if chosen { included.insert(id) } else { included.remove(id) }
    }

    var chosen: [AppRemoval.Leftover] { review?.items.filter { included.contains($0.id) } ?? [] }
    var total: Int64? { current?.size.map { size in chosen.reduce(size) { $0 + $1.size } } }

    func ask() {
        guard let disk, let app = current, !app.protected, review != nil, !trash.busy else { return }
        let items = chosen
        panel.confirm(ConfirmationRequest(
            title: String(localized: "Move “\(app.name)” to the Trash?"),
            message: String(localized: "Toolsy will ask the app to quit first. You can undo this until you quit Toolsy or empty the Trash."),
            warning: items.isEmpty ? nil : items.contains(where: \.byName)
                ? String(localized: "Some of the folders match by name only. Another app may use them.")
                : String(localized: "Selected folders may contain documents and settings."),
            details: ([app.id] + items.map(\.id)).map(disk.display),
            confirmTitle: String(localized: "Move to Trash"), isDestructive: true
        ) { [weak self] in
            guard let self, !self.trash.busy else { return }
            self.trash.start()
            Task {
                let unchanged = await self.worker.run { _ in app.item.isCurrent() }
                guard unchanged, await self.exit.request(app) else {
                    let message = unchanged ? String(localized: "The app is still open. Save your work, quit it and try again.")
                        : String(localized: "The app changed. Scan again before removing it.")
                    self.trash.finish(.init(failures: [message]))
                    return
                }
                let result = await self.worker.run { _ in AppRemoval(disk: disk).remove(app, including: items) }
                self.trash.finish(result)
                if !result.moves.isEmpty { self.refresh() }
            }
        })
    }

    private func refresh() {
        stop()
        back()
        inventory = .init()
        scanned = false
        if panel.currentPage == .apps { start() }
    }

    func undo() {
        if let disk { trash.undo(on: disk, worker: worker, refresh: refresh) }
    }
}
