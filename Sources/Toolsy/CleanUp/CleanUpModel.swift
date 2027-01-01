import AppKit
import Observation
import os
import Synchronization
import ToolsyShared

/// Cleaning up: finds what programs have left on the disk and make again by themselves, and removes what the user chooses.
///
/// Nothing runs by itself. The page starts a scan and, once the user has confirmed, a removal; what a scan has found is
/// forgotten when Toolsy quits. Closing the panel stops a scan, for nobody waits for it any more, but not a removal.
@Observable
final class CleanUpModel {
    enum Phase: Equatable {
        /// No scan has been made since Toolsy was started.
        case idle
        /// `sections` fills up meanwhile.
        case scanning(CleanUpScanProgress)
        case ready
        case removing(CleanUpRemovalProgress)
        /// Until `dismissResult()`.
        case finished(CleanUpResult)
        /// A message in the user's language. A new scan can be made.
        case failed(String)
    }

    /// How many items of a place are chosen, out of those that can be.
    enum PlaceSelection {
        case none, some, all
    }

    private(set) var phase: Phase = .idle
    /// What the last scan found. Has no empty sections and no empty places.
    private(set) var sections: [CleanUpSection] = []
    /// The chosen items, none of which is in use.
    private(set) var selection: Set<CleanUpItem.ID> = []
    /// When the scan ended that found `sections`.
    private(set) var scanned: Date?
    /// The scan was stopped before it got through, so there may be more.
    private(set) var isIncomplete = false
    /// The user has stopped a scan since the page was opened. Not the page's own: the panel and the window show it in turn.
    var wasStopped = false

    /// Whether what is removed gives room to the disk whose free space Toolsy shows.
    @ObservationIgnored let isOnStartupDisk: Bool
    var isSimulated: Bool { environment.simulated }
    @ObservationIgnored private let home: CleanUpHome?
    @ObservationIgnored private let environment: Environment
    @ObservationIgnored private let worker = CleanUpWorker()
    @ObservationIgnored private let fileUse: FileUseMemory
    /// What the items of `sections` stand for. Nothing else can be removed.
    @ObservationIgnored private var targets: [CleanUpItem.ID: CleanUpTarget] = [:]
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var icons: [String: NSImage] = [:]

    private static let logger = Logger(subsystem: ToolsyPaths.bundleIdentifier, category: "clean-up")

    /// `home` is `LaunchOptions.cleanUpHome`. Without one, a scan fails with a message.
    init(home: CleanUpHome?, panel: PanelState, environment: Environment = .app) {
        self.home = home
        isOnStartupDisk = !environment.simulated && home?.isOnStartupDisk == true
        self.environment = environment
        fileUse = FileUseMemory(read: environment.readUse)
        panel.addVisibilityHandler { [weak self] visible in
            if !visible, let self, case .scanning = self.phase { cancel() }
        }
    }

    // MARK: Looking

    /// Looks into every place of the catalogue, one after the other. Ignored while something is under way.
    func scan() {
        guard !isBusy else { return }
        forget()
        guard let home, (try? home.open()) != nil else {
            phase = .failed(String(localized: "Toolsy couldn’t open the home folder."))
            return
        }
        phase = .scanning(CleanUpScanProgress())
        task = Task { await runScan(in: home) }
    }

    /// Stops a scan at once; what it has found until then stays. A removal ends after the item it is at, so that no
    /// program is left with half of its files.
    func cancel() {
        switch phase {
        case .scanning:
            task?.cancel()
        case .removing(var progress):
            progress.isStopping = true
            phase = .removing(progress)
        default:
            break
        }
    }

    var isBusy: Bool {
        switch phase {
        case .scanning, .removing: true
        default: false
        }
    }

    /// While this is true, Toolsy should not be restarted. Quitting does no harm: what was put aside to be deleted belongs
    /// to its item again at the next scan.
    var isRemoving: Bool {
        if case .removing = phase { true } else { false }
    }

    /// What could be freed, if a scan was made since Toolsy was started. Never starts one.
    var estimate: CleanUpEstimate? {
        guard let scanned else { return nil }
        var estimate = CleanUpEstimate(recommended: 0, total: 0, scanned: scanned)
        for item in items where !item.isInUse {
            estimate.total += item.size
            if item.isPreselected { estimate.recommended += item.size }
        }
        return estimate
    }

    /// How long the amounts of a scan are worth showing, and choosing from: caches fill again while programs work.
    static let shelfLife: TimeInterval = 60 * 60

    /// The estimate for other pages, which cannot scan again; nil once it is out of date.
    func recentEstimate(at now: Date = .now) -> CleanUpEstimate? {
        estimate.flatMap { now.timeIntervalSince($0.scanned) < Self.shelfLife ? $0 : nil }
    }

    // MARK: Choosing

    func isSelected(_ item: CleanUpItem) -> Bool {
        selection.contains(item.id)
    }

    /// An item in use cannot be chosen.
    func setSelected(_ isSelected: Bool, _ item: CleanUpItem) {
        change(isSelected, [item])
    }

    func selection(of place: CleanUpPlace) -> PlaceSelection {
        let available = place.items.filter { !$0.isInUse }
        let chosen = available.count { selection.contains($0.id) }
        return chosen == 0 ? .none : chosen == available.count ? .all : .some
    }

    func selection(of section: CleanUpSection) -> PlaceSelection {
        let places = section.places.filter { !$0.isInUse }.map(selection(of:))
        return places.allSatisfy { $0 == .none } ? .none : places.allSatisfy { $0 == .all } ? .all : .some
    }

    /// Chooses everything of a kind that is not in use, or nothing. Not during a scan: what it would still find of the kind
    /// would be chosen again.
    func setSelected(_ isSelected: Bool, _ section: CleanUpSection) {
        guard phase == .ready else { return }
        change(isSelected, section.places.flatMap(\.items))
    }

    func selectedBytes(in section: CleanUpSection) -> Int64 {
        section.places.flatMap(\.items).reduce(0) { selection.contains($1.id) ? $0 + $1.size : $0 }
    }

    /// What can be chosen with one click.
    enum Choice: CaseIterable {
        /// What a scan chooses by itself.
        case recommended
        case all, none
    }

    /// Nil when the user has made a choice of their own.
    var choice: Choice? {
        Choice.allCases.first { selection == ids(of: $0) }
    }

    func choose(_ choice: Choice) {
        guard phase == .ready else { return }
        selection = ids(of: choice)
    }

    private func ids(of choice: Choice) -> Set<CleanUpItem.ID> {
        Set(items.filter { !$0.isInUse && (choice == .all || choice == .recommended && $0.isPreselected) }.map(\.id))
    }

    /// Chooses all items of a place that are not in use, or none.
    func setSelected(_ isSelected: Bool, _ place: CleanUpPlace) {
        change(isSelected, place.items)
    }

    private func change(_ isSelected: Bool, _ items: [CleanUpItem]) {
        // Not under a removal, nor under its result.
        switch phase {
        case .scanning, .ready: break
        default: return
        }
        // The caller's copy of an item may be older than what is known now.
        let ids = Set(items.map(\.id))
        let known = Set(self.items.filter { ids.contains($0.id) && !$0.isInUse }.map(\.id))
        if isSelected { selection.formUnion(known) } else { selection.subtract(ids) }
    }

    /// What removing the chosen items gives back.
    var selectedBytes: Int64 {
        items.reduce(0) { selection.contains($1.id) ? $0 + $1.size : $0 }
    }

    var selectedCount: Int { selection.count }

    private var items: [CleanUpItem] {
        sections.flatMap(\.places).flatMap(\.items)
    }

    /// The icon of the app an item belongs to.
    func icon(of item: CleanUpItem) -> NSImage? {
        guard !environment.simulated, let path = item.appPath else { return nil }
        if let icon = icons[path] { return icon }
        let icon = NSWorkspace.shared.icon(forFile: path)
        icons[path] = icon
        return icon
    }

    /// Where an item is, to show it in Finder: the user is to have a look at what Toolsy does not know.
    func url(of item: CleanUpItem) -> URL? {
        environment.simulated ? nil : home.map { URL(filePath: $0.path + "/" + item.id.path.text) }
    }

    // MARK: Removing

    /// Removes the chosen items, one after the other. Only call it when the user has confirmed it: nothing goes to the
    /// Trash. Ignored unless a scan is ready.
    func removeSelected() {
        guard phase == .ready, let home else { return }
        let chosen = items.filter { selection.contains($0.id) && !$0.isInUse }
        guard let first = chosen.first else { return }
        phase = .removing(CleanUpRemovalProgress(total: chosen.count, item: first.title))
        task = Task { await runRemoval(of: chosen, in: home) }
    }

    /// Goes back to what the scan has found, without what was removed. Also after a failure.
    func dismissResult() {
        switch phase {
        case .finished, .failed: phase = scanned == nil ? .idle : .ready
        default: break
        }
    }

    // MARK: The scan

    private func forget() {
        sections = []
        selection = []
        targets = [:]
        scanned = nil
        isIncomplete = false
    }

    private func runScan(in home: CleanUpHome) async {
        let begin = ContinuousClock.now, pacemaker = Pacemaker()
        // Asked once: an app started from now on is noticed by its executable.
        let runningApps = environment.runningApps()
        let context = CleanUpContext(home: home, now: environment.now(), appPath: environment.appPath, simulated: environment.simulated)
        let places = await worker.run { [rules = environment.rules] isCancelled in
            rules().map { rule in (rule: rule, candidates: isCancelled() ? [] : rule.find(context)) }
                .filter { !$0.candidates.isEmpty }
        }
        var progress = CleanUpScanProgress(total: places.reduce(0) { $0 + $1.candidates.count })
        var found: [CleanUpSection.Kind: [CleanUpPlace]] = [:]
        for (rule, candidates) in places where !Task.isCancelled {
            // At every place, for the next one may take a while; within a place only now and then.
            progress.place = rule.title
            show(found, progress)
            var items: [CleanUpItem] = []
            for candidate in candidates where !Task.isCancelled {
                if pacemaker.isDue() { show(found, progress) }
                if let (item, target) = await look(at: candidate, of: rule, in: context, runningApps: runningApps) {
                    items.append(item)
                    targets[item.id] = target
                }
                progress.done += 1
            }
            if !items.isEmpty {
                items.sort { ($0.size, $1.title) > ($1.size, $0.title) }
                found[rule.section, default: []].append(CleanUpPlace(id: rule.id, title: rule.title, cost: rule.cost, items: items))
            }
        }
        show(found, progress)
        fileUse.forget()
        isIncomplete = Task.isCancelled
        let hasAnswer = !isIncomplete || !sections.isEmpty
        scanned = hasAnswer ? environment.now() : nil
        phase = hasAnswer ? .ready : .idle
        Self.logger.info("""
            Scan \(self.isIncomplete ? "stopped" : "done", privacy: .public) after \(ContinuousClock.now - begin, privacy: .public): \
            looked at \(progress.done) of \(progress.total), found \(self.items.count)
            """)
    }

    /// Lets the page see how far the scan is. What is new in it is chosen when it should be; what was there before stays as
    /// the user has it.
    private func show(_ places: [CleanUpSection.Kind: [CleanUpPlace]], _ progress: CleanUpScanProgress) {
        let known = Set(items.map(\.id))
        let sections = CleanUpSection.Kind.allCases.compactMap { kind in places[kind].map { CleanUpSection(id: kind, places: $0) } }
        if sections != self.sections {
            self.sections = sections
            selection.formUnion(items.filter { $0.isPreselected && !$0.isInUse && !known.contains($0.id) }.map(\.id))
        }
        phase = .scanning(progress)
    }

    /// Nil when there is nothing at the place, or too little.
    private func look(at candidate: CleanUpCandidate, of rule: CleanUpRule, in context: CleanUpContext,
                      runningApps: [String: String]) async -> (CleanUpItem, CleanUpTarget)? {
        typealias Found = (finding: CleanUpFinding, target: CleanUpTarget, users: [String])
        let found = await worker.run { [fileUse, smallest = environment.smallestItem] isCancelled -> Found? in
            guard let finding = try? CleanUpSurvey.look(at: candidate, in: context.home, now: context.now, isCancelled: isCancelled),
                  finding.bytes >= smallest else { return nil }
            let target = CleanUpTarget(rule: rule, candidate: candidate, identity: finding.identity)
            let use = fileUse.use(below: context.home.path, notOlderThan: .seconds(15))
            return (finding, target, target.users(in: finding.path, among: use, runningApps: runningApps, home: context.home))
        }
        guard let (finding, target, users) = found else { return nil }
        let activity = CleanUpActivity(used: candidate.lastUsed, changed: finding.changed)
        let item = CleanUpItem(
            id: CleanUpItem.ID(place: rule.id, path: candidate.path),
            title: candidate.app?.path.map(ProcessMonitor.bundleName(atPath:)) ?? candidate.title,
            detail: candidate.detail, cost: candidate.cost ?? rule.cost,
            size: finding.bytes, isAtLeast: finding.isAtLeast, activity: activity,
            isPreselected: (candidate.preselection ?? rule.preselection).applies(lastActive: activity?.date, now: context.now),
            users: users, appPath: candidate.app?.path
        )
        return (item, target)
    }

    // MARK: The removal

    private func runRemoval(of chosen: [CleanUpItem], in home: CleanUpHome) async {
        let begin = ContinuousClock.now, pacemaker = Pacemaker()
        // It goes on when the panel is closed, and macOS slows down apps that show nothing.
        let activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "Cleaning up")
        defer { ProcessInfo.processInfo.endActivity(activity) }
        var result = CleanUpResult()
        /// What becomes of each item that had its turn: nil when it is no longer there.
        var after: [CleanUpItem.ID: CleanUpItem?] = [:]
        let before = await readSpace(in: home)
        let size = chosen.reduce(0) { $0 + $1.size }
        var handled: Int64 = 0
        for (index, item) in chosen.enumerated() {
            guard case .removing(let progress) = phase, !progress.isStopping else {
                result.wasStopped = true
                break
            }
            guard let target = targets[item.id] else { continue }
            let freed = result.removedBytes, sizeBefore = handled
            let show: @MainActor @Sendable (Int64) -> Void = { bytes in
                let fraction = Double(sizeBefore + min(bytes, item.size)) / Double(size)
                self.showRemoval(done: index, item: item.title, bytes: freed + bytes, fraction: fraction)
            }
            show(0)
            let outcome = await worker.run { [fileUse, runningApps = environment.runningApps()] _ in
                CleanUpRemover(home: home, runningApps: runningApps, fileUse: fileUse) { bytes in
                    guard pacemaker.isDue() else { return }
                    Task { @MainActor in show(bytes) }
                }.remove(target)
            }
            handled += item.size
            result.removedBytes += outcome.bytes
            if let reason = outcome.reason {
                result.skipped.append(CleanUpResult.Skipped(id: item.id, title: item.title, reason: reason))
                after[item.id] = await what(is: item, target, after: reason, in: home)
            } else {
                result.removedItems += 1
                after[item.id] = .some(nil)
            }
        }
        showRemoval(done: after.count, item: nil, bytes: result.removedBytes, fraction: Double(handled) / Double(size))
        let space = await settledSpace(in: home, since: before, removed: result.removedBytes)
        result.freeBefore = before?.free
        result.freeAfter = space?.free
        result.snapshots = space?.snapshots
        fileUse.forget()
        update(after)
        phase = .finished(result)
        Self.logger.info("""
            Removed \(result.removedItems) of \(chosen.count) in \(ContinuousClock.now - begin, privacy: .public): \
            \(result.removedBytes) bytes, the disk gained \(result.gained ?? 0); skipped \(result.skipped.count)
            """)
    }

    private func showRemoval(done: Int, item: String?, bytes: Int64, fraction: Double) {
        // A message from the worker may arrive after the item it is about is done.
        guard case .removing(var progress) = phase, done >= progress.done, bytes >= progress.bytes else { return }
        progress.done = done
        progress.item = item
        progress.bytes = bytes
        progress.fraction = fraction
        phase = .removing(progress)
    }

    /// The item as it is after it could not be removed, or not entirely. Nil when it is not what the page shows any more.
    private func what(is item: CleanUpItem, _ target: CleanUpTarget, after reason: CleanUpResult.Skipped.Reason,
                      in home: CleanUpHome) async -> CleanUpItem? {
        var item = item
        switch reason {
        case .changed:
            return nil
        case .refused:
            break
        case .inUse(let users):
            item.users = users
        case .filesLeft:
            let finding = await worker.run { [now = environment.now()] isCancelled in
                try? CleanUpSurvey.look(at: target.candidate, in: home, now: now, isCancelled: isCancelled)
            }
            guard let finding, finding.bytes >= environment.smallestItem else { return nil }
            item.size = finding.bytes
            item.isAtLeast = finding.isAtLeast
        }
        return item
    }

    /// Takes over what became of the items, without choosing any of them again.
    private func update(_ changed: [CleanUpItem.ID: CleanUpItem?]) {
        selection.subtract(changed.keys)
        sections = sections.compactMap { section in
            var section = section
            section.places = section.places.compactMap { place in
                var place = place
                place.items = place.items.compactMap { changed[$0.id] ?? $0 }
                return place.items.isEmpty ? nil : place
            }
            return section.places.isEmpty ? nil : section
        }
        for (id, item) in changed where item == nil { targets[id] = nil }
    }

    private func readSpace(in home: CleanUpHome) async -> VolumeSpace? {
        await worker.run { [read = environment.readSpace] _ in read(home) }
    }

    /// The free space a moment after a removal. As a rule all of it is there at once; where it is not, a few seconds may
    /// bring it. Nothing does as long as a snapshot holds the files.
    private func settledSpace(in home: CleanUpHome, since before: VolumeSpace?, removed: Int64) async -> VolumeSpace? {
        guard removed > 0 else { return before }
        var space: VolumeSpace?
        for _ in 0..<5 {
            // Nothing cancels this task, so the sleep runs to its end.
            try? await environment.clock.sleep(for: .seconds(1))
            space = await readSpace(in: home)
            guard let before, let space, space.snapshots ?? 0 == 0, space.free - before.free < removed / 10 * 9 else { break }
        }
        return space
    }
}
