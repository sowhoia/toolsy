import AppKit
import Observation

/// What was copied, while the user wants it kept.
@Observable
final class ClipboardModel {
    private let store: ClipboardStore
    private let panel: PanelState
    private let access: ClipboardAccess
    let isSimulated: Bool
    @ObservationIgnored private let writer = DispatchQueue(label: "Toolsy.clipboard", qos: .utility)
    @ObservationIgnored private var monitor: Timer?
    @ObservationIgnored private var baseline: Int?
    @ObservationIgnored private var present = false
    @ObservationIgnored private var resumeTimer: Task<Void, Never>?
    @ObservationIgnored private var pasting: Task<Void, Never>?
    @ObservationIgnored private var waitingForPaste = 0
    @ObservationIgnored private var reset: Task<Void, Never>?
    @ObservationIgnored private var undoTimeout: Task<Void, Never>?
    @ObservationIgnored private var loading: Task<Void, Never>?
    @ObservationIgnored private var expiry: Task<Void, Never>?
    @ObservationIgnored private var revision = 0
    @ObservationIgnored private(set) var popup: ClipboardPopup?

    private(set) var history = ClipHistory() { didSet { found = nil } }
    /// Searching a long history again for every redraw of the page would hold up the typing.
    @ObservationIgnored private var found: (query: String, kind: ClipKind?, entries: [ClipEntry])?
    private(set) var isLoading = true
    private(set) var unreadable = false
    private(set) var denied = false
    private(set) var asks = false
    private(set) var needsAccessibility = false
    private(set) var copied: UUID?
    private var deleted: [(index: Int, entry: ClipEntry)] = []
    var removed: ClipEntry? { deleted.first?.entry }
    var removedCount: Int { deleted.count }
    var draft: SnippetDraft?
    private(set) var marked: [UUID] = []
    @ObservationIgnored private var rangeStart: (anchor: UUID, initial: [UUID])?
    private(set) var turn: Turn?
    var apps: [ToolChoice]?
    var preview: UUID?
    private(set) var recognising: UUID?
    var error: String?
    var saveError: String?
    var enabled: Bool { history.settings.enabled }
    var pastes: Bool { history.settings.pasteDirectly && !needsAccessibility }
    var query = "" { didSet { if query != oldValue { clearMarks(); preview = nil } } }
    var kind: ClipKind? { didSet { if kind != oldValue { clearMarks(); preview = nil } } }
    var selection: UUID?

    init(folder: URL, panel: PanelState, isSimulated: Bool, access: ClipboardAccess? = nil) {
        store = ClipboardStore(folder: folder)
        self.panel = panel
        self.isSimulated = isSimulated
        self.access = access ?? (isSimulated ? .simulated : .live())
        panel.addVisibilityHandler { [weak self] visible in
            guard let self, visible else { return }
            self.refreshAccess()
        }
    }

    func togglePopup() {
        if let popup {
            self.popup = nil
            popup.close()
        } else {
            if panel.isPresented, !panel.isExpanded { panel.stepAside() }
            refreshAccess()
            let popup = ClipboardPopup(model: self)
            self.popup = popup
            popup.show()
        }
    }

    func markPasteTipShown() {
        guard history.settings.showedPasteTip != true else { return }
        history.settings.showedPasteTip = true
        save()
    }

    func dismissKeyTip() {
        history.settings.dismissedKeyTip = true
        save()
    }

    func start() {
        guard loading == nil, isLoading || unreadable else { return }
        isLoading = true
        loading = Task { [weak self, store] in
            let result = await Task.detached { Result { try store.load() } }.value
            guard let self, !Task.isCancelled else { return }
            isLoading = false
            loading = nil
            switch result {
            case .success(let loaded):
                history = loaded
                unreadable = false
                if history.prune(now: .now) { save() } else { scheduleExpiry() }
                if enabled { watch() }
            case .failure:
                unreadable = true
            }
        }
    }

    func stop() {
        endTurn()
        if popup != nil { togglePopup() }
        loading?.cancel()
        expiry?.cancel()
        reset?.cancel()
        undoTimeout?.cancel()
        stopWatching()
        writer.sync {}
    }

    func save() {
        guard !unreadable, !isLoading else { return }
        // Expiry and eviction can remove an entry even while its preview or a turn is open.
        if !marked.isEmpty || turn != nil || preview != nil || popup?.preview != nil {
            let remaining = Set(history.quick.map(\.id))
            if let preview, !remaining.contains(preview) { self.preview = nil }
            if let id = popup?.preview, !remaining.contains(id) { popup?.preview = nil }
            if !remaining.isSuperset(of: marked) { clearMarks() }
            if let turn, !remaining.isSuperset(of: turn.ids.dropFirst(turn.used)) { endTurn() }
        }
        scheduleExpiry()
        revision &+= 1
        writer.async { [weak self, store, history, revision] in
            let result = Result { try store.save(history) }
            Task { @MainActor in
                guard let self, self.revision == revision else { return }
                switch result {
                case .success: self.saveError = nil
                case .failure(let reason):
                    self.saveError = String(localized: "Couldn’t save clipboard history. \(reason.localizedDescription)")
                }
            }
        }
    }

    /// A one-shot deadline also clears old entries if nothing else is copied for days.
    private func scheduleExpiry() {
        expiry?.cancel()
        let retention = history.settings.retention
        guard retention != .forever, let date = history.entries.last(where: { !$0.record.pinned })?.record.date else { return }
        let delay = max(1, date.timeIntervalSince(retention.cutoff(now: .now)))
        expiry = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(min(delay, 31 * 86_400))) } catch { return }
            guard let self else { return }
            if history.prune(now: .now) { save() } else { scheduleExpiry() }
        }
    }

    func setEnabled(_ on: Bool) {
        guard !unreadable, !isLoading, on != enabled else { return }
        history.settings.enabled = on
        if on {
            watch()
        } else {
            endTurn()
            stopWatching()
            history.settings.pausedUntil = nil
            history.settings.pasteDirectly = false
            denied = false
            asks = false
            needsAccessibility = false
            deleted = []
            draft = nil
            apps = nil
            clearSearch()
        }
        save()
    }

    private func watch() {
        scheduleResume()
        access.observe({ [weak self] in self?.presenceChanged($0) }, { [weak self] previous in
            // The user can switch away from a password manager between two ticks.
            guard let self, self.baseline != nil else { return }
            if previous.isPrivate(excluding: self.history.settings.excluded) { self.baseline = self.access.changeCount() }
        })
        refreshAccess()
    }

    private func stopWatching() {
        resumeTimer?.cancel()
        pasting?.cancel()
        pasting = nil
        presenceChanged(false)
        access.stop()
    }

    private func presenceChanged(_ present: Bool) {
        self.present = present
        if !present, popup != nil { togglePopup() }
        updateMonitor()
    }

    var pauseLabel: String? {
        guard let deadline = history.settings.pausedUntil else { return nil }
        if deadline == .distantFuture { return String(localized: "History paused") }
        return String(localized: "Paused until \(deadline.formatted(date: .omitted, time: .shortened))")
    }

    func pause(until date: Date = .now.addingTimeInterval(15 * 60)) {
        guard enabled else { return }
        history.settings.pausedUntil = date
        scheduleResume()
        updateMonitor()
        save()
    }

    private func scheduleResume() {
        resumeTimer?.cancel()
        guard let deadline = history.settings.pausedUntil, deadline != .distantFuture else { return }
        guard deadline > .now else { return resume() }
        resumeTimer = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow))) } catch { return }
            self?.resume()
        }
    }

    func resume() {
        guard history.settings.pausedUntil != nil else { return }
        resumeTimer?.cancel()
        history.settings.pausedUntil = nil
        updateMonitor()
        save()
    }

    /// Start from the current change count, discarding anything copied while paused or away.
    private func updateMonitor() {
        monitor?.invalidate()
        monitor = nil
        baseline = nil
        guard present, enabled, history.settings.pausedUntil == nil else { return }
        baseline = access.changeCount()
        let timer = Timer(timeInterval: 0.6, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
        timer.tolerance = 0.12
        RunLoop.main.add(timer, forMode: .common)
        monitor = timer
    }

    func refreshAccess() {
        guard enabled else { return }
        denied = access.denied()
        asks = access.asks()
        needsAccessibility = history.settings.pasteDirectly && !access.trusted(false)
    }

    func poll() {
        guard let last = baseline, enabled else { return }
        let count = access.changeCount()
        guard count != last else { return }
        baseline = count
        denied = access.denied()
        guard !denied else { return }
        let item = access.read(history.settings.excluded)
        denied = access.denied()
        guard !denied, let (payload, source) = item, baseline == count, access.changeCount() == count else { return }
        if case .picture(let data, _) = payload, data.count > ClipHistory.maxPicture {
            error = String(localized: "Picture skipped. The limit is 20 MB.")
            return
        }
        if history.remember(payload, from: source, now: .now) {
            save()
        } else if !source.isPrivate(excluding: history.settings.excluded), payload.valid {
            error = String(localized: "History is full. Unpin an entry or copy something smaller.")
        }
    }

    func clearSearch() {
        clearMarks()
        preview = nil
        query = ""
        kind = nil
        selection = nil
    }

    var results: [ClipEntry] {
        guard enabled else { return [] }
        if let found, found.query == query, found.kind == kind { return found.entries }
        let words = query.split(whereSeparator: \.isWhitespace)
        let items = kind == .snippets ? history.snippets : kind == nil && !words.isEmpty ? history.quick : history.ordered
        let entries = items.filter { (kind == nil || kind == .snippets || $0.kind == kind) && $0.contains(words) }
        found = (query, kind, entries)
        return entries
    }

    func matches(_ query: String) async -> [ToolMatch] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard enabled, !query.isEmpty else { return [] }
        return await Self.ranked(history.quick, by: query).map { entry, title in
            ToolMatch(id: entry.id.uuidString, title: title, detail: entry.record.source.name, symbol: entry.kind.symbol) {
                // The list says that this copies, so it must not paste into whatever was in front.
                [weak self] in self?.copy(entry, paste: false)
            }
        }
    }

    /// Exact text and prefixes come first. Ties keep pins first and then the order of copying.
    @concurrent private nonisolated static func ranked(_ entries: [ClipEntry], by query: String) async -> [(ClipEntry, title: String)] {
        let words = query.split(whereSeparator: \.isWhitespace)
        var exact: [ClipEntry] = [], prefix: [ClipEntry] = [], other: [ClipEntry] = []
        for entry in entries where !Task.isCancelled && entry.contains(words) {
            if let range = entry.title.localizedStandardRange(of: query), range.lowerBound == entry.title.startIndex {
                if range.upperBound == entry.title.endIndex { exact.append(entry) } else { prefix.append(entry) }
            } else { other.append(entry) }
        }
        return (exact + prefix + other).prefix(8).map { entry in
            // The name of a snippet or a file says more than a piece of it.
            let named = entry.record.snippet != nil || entry.title.localizedStandardRange(of: query)?.lowerBound == entry.title.startIndex
            return (entry, named ? entry.title : entry.payload.string.flatMap { ToolMatch.excerpt(of: $0, around: query) } ?? entry.title)
        }
    }

    func setRetention(_ value: ClipRetention) {
        history.settings.retention = value
        history.prune(now: .now)
        save()
    }

    func exclude(_ source: ClipSource) {
        apps = nil
        history.settings.excluded[source.id] = source.name
        save()
    }

    func include(_ id: String) {
        history.settings.excluded.removeValue(forKey: id)
        save()
    }

    func listApps() {
        var seen = Set<String>()
        apps = access.runningApps().filter {
            seen.insert($0.id).inserted && !ClipSource(id: $0.id, name: $0.name).isPrivate(excluding: history.settings.excluded)
        }.sorted(by: ToolChoice.precedes)
    }

    func chooseApp() async {
        do {
            guard let source = try await access.chooseApp(panel), enabled, apps != nil else { return }
            exclude(source)
        } catch {
            self.error = String(localized: "Couldn’t identify this app. Choose a different one.")
        }
    }

    func togglePin(_ entry: ClipEntry) {
        if let index = history.entries.firstIndex(where: { $0.id == entry.id }) {
            history.entries[index].record.pinned.toggle()
            history.prune(now: .now)
        } else if let index = history.snippets.firstIndex(where: { $0.id == entry.id }) {
            history.snippets[index].record.pinned.toggle()
        } else { return }
        selection = entry.id
        save()
    }

    func saveSnippet(_ draft: SnippetDraft) {
        guard enabled, draft.isValid else { return }
        let snippet = draft.entry
        let index = history.snippets.firstIndex { $0.id == draft.original?.id }
        let replaced = index.map { history.snippets[$0].bytes } ?? 0
        let used = history.entries.reduce(history.snippetBytes) { $0 + $1.bytes }
        guard snippet.bytes <= ClipHistory.maxBytes - used + replaced else {
            error = String(localized: "Not enough room. Delete some entries or shorten the snippet.")
            return
        }
        if let index { history.snippets[index] = snippet } else { history.snippets.append(snippet) }
        self.draft = nil
        clearSearch()
        kind = .snippets
        selection = snippet.id
        save()
    }

    func moveSnippet(_ entry: ClipEntry, by distance: Int) {
        guard let index = history.snippets.firstIndex(where: { $0.id == entry.id }),
              history.snippets.indices.contains(index + distance) else { return }
        history.snippets.swapAt(index, index + distance)
        selection = entry.id
        save()
    }

    func clearMarks() {
        marked = []
        rangeStart = nil
    }

    func mark(_ entry: ClipEntry, range: Bool) {
        let displayed = results
        if range, let start = displayed.firstIndex(where: { $0.id == (rangeStart?.anchor ?? selection) }) ?? displayed.indices.first,
           let end = displayed.firstIndex(where: { $0.id == entry.id }) {
            let initial = rangeStart?.initial ?? marked
            rangeStart = (displayed[start].id, initial)
            let existing = Set(initial)
            let span = stride(from: start, through: end, by: start <= end ? 1 : -1)
            marked = initial + span.map { displayed[$0].id }.filter { !existing.contains($0) }
        } else {
            rangeStart = nil
            if let index = marked.firstIndex(of: entry.id) { marked.remove(at: index) }
            else { marked.append(entry.id) }
        }
        selection = entry.id
    }

    var markedEntries: [ClipEntry] {
        let items = Dictionary(uniqueKeysWithValues: results.map { ($0.id, $0) })
        return marked.compactMap { items[$0] }
    }

    func copyMarked() {
        let entries = markedEntries
        guard let first = entries.first, recognising == nil else { return }
        let ids = marked
        Task {
            defer { recognising = nil }
            var lines: [String] = []
            for entry in entries {
                switch entry.payload {
                case .text(let text, _, _): lines.append(text)
                case .files(let files): lines.append(contentsOf: files.map { $0.path })
                case .picture(let data, _):
                    recognising = entry.id
                    do {
                        let text = try await access.recognise(data)
                        guard !text.isEmpty else { error = String(localized: "No text found in this picture."); return }
                        lines.append(text)
                    } catch {
                        self.error = String(localized: "Couldn’t read the picture. \(error.localizedDescription)")
                        return
                    }
                }
            }
            guard marked == ids, Set(results.map(\.id)).isSuperset(of: ids) else { return }
            copy(first, as: lines.joined(separator: "\n"), paste: false)
            if copied == first.id { clearMarks(); selection = first.id }
        }
    }

    func delete(_ entry: ClipEntry) { delete(ids: [entry.id]) }
    func deleteMarked() { delete(ids: Set(marked)) }

    private func delete(ids: Set<UUID>) {
        let displayed = results
        let keep = displayed.filter { !ids.contains($0.id) }
        let next = displayed.firstIndex { ids.contains($0.id) } ?? 0
        let removed = [history.entries, history.snippets].flatMap { items in
            items.enumerated().compactMap { index, entry in ids.contains(entry.id) ? (index, entry) : nil }
        }
        guard !removed.isEmpty else { return }
        deleted = removed
        clearMarks()
        selection = keep.isEmpty ? nil : keep[min(next, keep.count - 1)].id
        history.entries.removeAll { ids.contains($0.id) }
        history.snippets.removeAll { ids.contains($0.id) }
        undoTimeout?.cancel()
        undoTimeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(10)) } catch { return }
            self?.deleted = []
        }
        save()
    }

    func undoDelete() {
        guard let removed else { return }
        var restored = history
        for (position, entry) in deleted {
            if entry.record.snippet != nil {
                restored.snippets.insert(entry, at: min(position, restored.snippets.count))
            } else if let index = restored.duplicate(of: entry.payload) {
                if entry.record.pinned { restored.entries[index].record.pinned = true }
            } else {
                restored.entries.append(entry)
            }
        }
        restored.entries.sort { $0.record.date > $1.record.date }
        guard restored.entries.count <= ClipHistory.maxEntries,
              restored.entries.reduce(restored.snippetBytes, { $0 + $1.bytes }) <= ClipHistory.maxBytes else {
            error = String(localized: "Not enough room to undo. Clear some space first.")
            return
        }
        history = restored
        history.prune(now: .now)
        selection = removed.id
        deleted = []
        undoTimeout?.cancel()
        save()
    }

    func askToClear(includingPins: Bool) {
        panel.confirm(ConfirmationRequest(
            title: includingPins ? String(localized: "Clear history including pins?") : String(localized: "Clear clipboard history?"),
            message: includingPins ? String(localized: "History and pins will be deleted. Snippets will stay.") : String(localized: "Pinned entries will stay."),
            confirmTitle: String(localized: "Clear history"), isDestructive: true
        ) { [weak self] in
            guard let self else { return }
            history.entries.removeAll { includingPins || !$0.record.pinned }
            deleted = []
            clearSearch()
            save()
        })
    }

    func setDirectPaste(_ on: Bool) {
        history.settings.pasteDirectly = on
        needsAccessibility = on && !access.trusted(true)
        save()
    }

    func settings(accessibility: Bool) {
        let section = accessibility ? "Privacy_Accessibility" : "Privacy_Pasteboard"
        guard let url = URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?" + section) else { return }
        open(url)
    }

    func open(_ url: URL) {
        if !access.open(url) { error = String(localized: "Couldn’t open this link. Try copying it instead.") }
    }

    func reveal(_ files: [URL]) {
        if !access.reveal(files) { error = String(localized: "Check that the files are still in their original folder.") }
    }

    func icon(_ source: ClipSource) -> NSImage? { access.icon(source.id) }
    func fileIcon(_ url: URL) -> NSImage? { access.fileIcon(url) }

    func savePicture(_ data: Data, format: ClipPayload.PictureFormat) {
        Task {
            do { try await panel.holdingOpen { try await access.save(data, format) } }
            catch { self.error = String(localized: "Couldn’t save the picture. \(error.localizedDescription)") }
        }
    }

    func recognise(_ entry: ClipEntry) {
        guard case .picture(let data, _) = entry.payload, recognising == nil else { return }
        recognising = entry.id
        Task {
            defer { recognising = nil }
            do {
                let text = try await access.recognise(data)
                guard enabled, history.quick.contains(where: { $0.id == entry.id }) else { return }
                guard !text.isEmpty else { error = String(localized: "No text found in this picture."); return }
                copy(entry, as: text, paste: false)
            } catch { self.error = String(localized: "Couldn’t read the picture. \(error.localizedDescription)") }
        }
    }

    func transform(_ entry: ClipEntry, using transform: ClipTransform) {
        guard let text = entry.payload.string else { return }
        Task {
            do {
                let result = try await Task.detached { try transform.apply(text) }.value
                copy(entry, as: result, paste: false)
            } catch { self.error = String(localized: "Couldn’t format this text. Check that it’s valid JSON.") }
        }
    }

    struct Turn {
        let ids: [UUID]
        var used = 0
        var progress: String { String(localized: "\(Int(used)) of \(ids.count)") }
    }

    /// What the next paste of the turn puts in. Nothing once that entry is gone.
    var nextInTurn: ClipEntry? {
        turn.flatMap { turn in history.quick.first { $0.id == turn.ids[turn.used] } }
    }

    func startTurn() {
        guard enabled, marked.count > 1 else { return }
        waitingForPaste = 0
        turn = Turn(ids: marked)
        clearMarks()
    }

    func endTurn() {
        waitingForPaste = 0
        turn = nil
    }

    func pasteNext() {
        guard var next = turn, let entry = nextInTurn else {
            endTurn()
            access.hud(String(localized: "Nothing left to paste."), "list.number")
            return
        }
        // Changing the clipboard while the previous paste waits for focus would skip an entry.
        if pasting != nil {
            waitingForPaste = min(next.ids.count - next.used, waitingForPaste + 1)
            return
        }
        next.used += 1
        guard write(entry, plain: nil, paste: true, fromPopup: popup != nil, progress: next.progress) else {
            waitingForPaste = 0
            access.hud(next.progress + " · " + String(localized: "Couldn’t copy. Try again."), "exclamationmark.circle")
            return
        }
        if next.used == next.ids.count { endTurn() } else { turn = next }
    }

    func copy(_ entry: ClipEntry, as plain: String? = nil, paste: Bool = true, fromPopup: Bool = false) {
        _ = write(entry, plain: plain, paste: paste, fromPopup: fromPopup, progress: nil)
    }

    private func write(_ entry: ClipEntry, plain: String?, paste: Bool, fromPopup: Bool, progress: String?) -> Bool {
        let index = history.entries.firstIndex(where: { $0.id == entry.id })
        guard enabled, index != nil || history.snippets.contains(where: { $0.id == entry.id }) else { return false }
        let value = plain.map { ClipPayload.text($0) } ?? entry.payload
        guard access.write(value, plain != nil) else {
            copied = nil
            error = String(localized: "Couldn’t copy. Try again.")
            return false
        }
        pasting?.cancel()
        pasting = nil
        if progress == nil { waitingForPaste = 0 }
        if fromPopup, popup != nil { togglePopup() }
        let count = access.changeCount()
        if baseline != nil { baseline = count }
        copied = entry.id
        if progress == nil { access.announce(String(localized: "Copied")) }
        reset?.cancel()
        reset = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(1.5)) } catch { return }
            self?.copied = nil
        }
        if let index, plain == nil || plain == entry.payload.string {
            var used = history.entries.remove(at: index)
            used.record.date = .now
            history.entries.insert(used, at: 0)
            save()
        }
        let direct = paste && history.settings.pasteDirectly
        if direct { needsAccessibility = !access.trusted(false) }
        let fallback = progress.map { String(localized: "\($0) · press ⌘V") }
            ?? String(localized: "Copied. Press ⌘V to paste.")
        guard direct, !needsAccessibility else {
            waitingForPaste = 0
            if progress != nil || direct { access.hud(fallback, "doc.on.clipboard") }
            return true
        }
        panel.stepAside()
        pasting = Task {
            guard !Task.isCancelled else { return }
            let succeeded = await access.paste(count)
            guard !Task.isCancelled else { return }
            pasting = nil
            guard succeeded else {
                waitingForPaste = 0
                access.hud(fallback, "doc.on.clipboard")
                return
            }
            if let progress { access.hud(progress, "list.number") }
            if waitingForPaste > 0 {
                waitingForPaste -= 1
                pasteNext()
            }
        }
        return true
    }

    #if DEBUG
    func simulate(_ entries: [ClipEntry], denied: Bool = false) {
        guard isSimulated else { return }
        setEnabled(true)
        history.entries = entries
        self.denied = denied
        deleted = []
        clearSearch()
        save()
    }
    #endif
}

extension ClipboardModel {
    func escape() -> Bool {
        if apps != nil { apps = nil; return true }
        if draft != nil { draft = nil; return true }
        if preview != nil { preview = nil; return true }
        if !marked.isEmpty { clearMarks(); return true }
        if !query.isEmpty { query = ""; return true }
        if kind != nil { kind = nil; return true }
        if !panel.isExpanded { panel.pop(); return true }
        return false
    }

    func press(_ key: ToolPageKeys.Key, in picker: ClipboardPopup? = nil, focusSearch: () -> Void) -> Bool {
        guard enabled, picker != nil || (draft == nil && apps == nil) else { return false }
        let entries = picker?.entries ?? results
        let selected = picker == nil ? preview ?? selection : picker?.preview ?? picker?.selection
        let index = entries.firstIndex { $0.id == selected } ?? 0
        let compact = picker != nil || !panel.isExpanded
        let previewing = picker == nil ? preview != nil : picker?.preview != nil
        if compact, !entries.isEmpty, picker != nil || marked.isEmpty,
           (key.code == 16 && key.modifiers == .command) ||
            (key.code == 49 && key.modifiers.isEmpty && (picker?.query ?? query).isEmpty) {
            let id = entries[index].id
            if let picker {
                picker.selection = id
                picker.preview = previewing ? nil : id
            } else {
                selection = id
                preview = previewing ? nil : id
            }
            return true
        }
        // With Option held the character may be a symbol, so use the physical number row too.
        if key.modifiers == (compact ? .command : [.command, .option]) {
            let numbers: [UInt16] = [18, 19, 20, 21, 23, 22, 26, 28, 25]
            if let digit = Int(key.text) ?? numbers.firstIndex(of: key.code).map({ $0 + 1 }),
               (1...9).contains(digit), digit <= entries.count {
                copy(entries[digit - 1], fromPopup: picker != nil)
                return true
            }
        }
        if key.modifiers == .command {
            if key.code == 6, removed != nil { undoDelete(); return true }
            guard !entries.isEmpty else { return false }
            if key.code == 35 {
                togglePin(entries[index])
                picker?.selection = entries[index].id
            } else if key.code == 51 {
                if picker == nil, !marked.isEmpty { deleteMarked() } else { delete(entries[index]) }
            } else { return false }
            return true
        }
        guard key.modifiers.isSubset(of: [.shift, .option]) else { return false }
        if previewing && key.code != 36 && key.code != 76 { return false }
        switch key.code {
        case 125, 126:
            guard !entries.isEmpty else { return false }
            let target = index + (key.code == 125 ? 1 : -1)
            if key.modifiers.contains(.shift), !entries.indices.contains(target) { return true }
            let next = (target + entries.count) % entries.count
            if let picker { picker.selection = entries[next].id }
            else if key.modifiers.contains(.shift) { mark(entries[next], range: true) }
            else { clearMarks(); selection = entries[next].id }
        case 36, 76:
            if picker == nil, !marked.isEmpty { copyMarked(); return true }
            guard !entries.isEmpty else { return false }
            let entry = entries[index]
            copy(entry, as: key.modifiers.isEmpty ? nil : entry.payload.string, fromPopup: picker != nil)
        default:
            guard !key.inField, !key.text.isEmpty, key.text.unicodeScalars.allSatisfy({
                !CharacterSet.controlCharacters.contains($0) && $0.properties.generalCategory != .privateUse
            }) else { return false }
            if let picker { picker.query += key.text } else { query += key.text }
            focusSearch()
        }
        return true
    }
}
