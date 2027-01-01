import AppKit
import Observation
import UniformTypeIdentifiers

/// Files put aside for a moment. Removal changes only the index, even for items Toolsy made from a drop.
@Observable
final class ShelfModel {
    private nonisolated struct Saved: Codable {
        var version = 1
        var items: [ShelfItem]
        var removeAfterDrag: Bool
    }

    let files: ShelfFiles
    let panel: PanelState
    let exchange: ToolExchange
    var isSimulated: Bool { files.simulated }
    private(set) var items: [ShelfItem] = []
    private(set) var selected = Set<UUID>()
    private(set) var cursor: UUID?
    private var anchor: UUID?
    private(set) var removed: [(Int, ShelfItem)] = []
    private(set) var removeAfterDrag = false
    private(set) var readError: String?
    var error: String?
    var query = "" {
        didSet {
            if query != oldValue {
                selected.removeAll()
                cursor = shown.first?.id
                anchor = cursor
            }
        }
    }
    private(set) var working = 0
    /// Files another app has promised and is still writing.
    @ObservationIgnored var promised = Set<UUID>()
    var isBusy: Bool { working > 0 || !promised.isEmpty }
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private var tail: Task<Void, Never>?
    @ObservationIgnored var drag: ShelfDrag?

    init(root: URL, panel: PanelState, isSimulated: Bool) {
        files = ShelfFiles(root: root, simulated: isSimulated)
        self.panel = panel
        exchange = isSimulated ? .simulated : .live
        load()
    }

    func load() {
        do {
            if let saved = try ToolFile.read(Saved.self, from: files.file) {
                guard saved.version == 1, Set(saved.items.map(\.id)).count == saved.items.count,
                      saved.items.allSatisfy({ files.permits($0.url) && ($0.bytes ?? 0) >= 0 &&
                          (isSimulated ? $0.bookmark == nil : $0.bookmark != nil) }) else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                items = saved.items
                removeAfterDrag = saved.removeAfterDrag
            }
            readError = nil
        } catch {
            readError = String(localized: "Couldn’t read \(files.file.lastPathComponent). The file was left unchanged. \(error.localizedDescription)")
        }
    }

    private func save() {
        guard readError == nil else { return }
        do {
            let saved = Saved(items: items, removeAfterDrag: removeAfterDrag)
            try ToolFile.write(JSONEncoder().encode(saved), to: files.file, replacing: true)
        } catch {
            self.error = String(localized: "Couldn’t save the shelf. \(error.localizedDescription)")
        }
    }

    func refresh() {
        refreshTask?.cancel()
        guard panel.isVisible, !items.isEmpty, working == 0 else { return }
        let original = items
        refreshTask = Task { [weak self, files] in
            guard let updated = try? await files.refreshed(original), !Task.isCancelled,
                  let self, items == original, items != updated else { return }
            items = updated
            save()
        }
    }

    /// The files as they are at this moment, for whatever is about to use them.
    func locate(_ items: [ShelfItem]) throws -> [URL] {
        do {
            let urls = try items.map(files.locate)
            if urls != items.map(\.url) { refresh() }
            return urls
        } catch {
            refresh()
            throw error
        }
    }

    var shown: [ShelfItem] {
        guard !query.isEmpty else { return items }
        return items.filter { $0.url.path(percentEncoded: false).localizedStandardContains(query) }
    }

    var targets: [ShelfItem] { selected.isEmpty ? shown : shown.filter { selected.contains($0.id) } }
    /// What a button or a key works on. Everything at once has to be selected, or dragged by its own handle.
    var acted: [ShelfItem] { selected.isEmpty ? current.map { [$0] } ?? [] : targets }
    var current: ShelfItem? { shown.first { $0.id == cursor } ?? shown.first }

    static func size(_ items: [ShelfItem]) -> String {
        let bytes = items.compactMap(\.bytes)
        let total = bytes.reduce(Int64(0)) { $0 + min(Int64.max - $0, $1) }
        return (bytes.count < items.count ? "≥ " : "") + Format.storage(total)
    }

    func select(_ id: UUID, command: Bool = false, shift: Bool = false) {
        let ids = shown.map(\.id)
        guard let index = ids.firstIndex(of: id) else { return }
        if shift, let anchor, let start = ids.firstIndex(of: anchor) {
            let range = Set(ids[min(index, start)...max(index, start)])
            selected = command ? selected.union(range) : range
        } else {
            if command {
                if !selected.insert(id).inserted { selected.remove(id) }
            } else {
                selected = [id]
            }
            anchor = id
        }
        cursor = id
    }

    func selectAll() {
        selected = Set(shown.map(\.id))
        cursor = shown.first?.id
        anchor = cursor
    }

    func deselect() {
        selected.removeAll()
        cursor = nil
        anchor = nil
    }

    func remove(_ ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        let positions = items.enumerated().filter { ids.contains($0.element.id) }
        guard !positions.isEmpty else { return }
        removed = positions.map { ($0.offset, $0.element) }
        items.removeAll { ids.contains($0.id) }
        deselect()
        if items.isEmpty { query = "" }
        save()
    }

    func undo() {
        for (index, item) in removed where !items.contains(where: { $0.url == item.url || $0.id == item.id }) {
            items.insert(item, at: min(index, items.count))
        }
        removed.removeAll()
        query = ""
        save()
        refresh()
    }

    func setRemoveAfterDrag(_ value: Bool) {
        removeAfterDrag = value
        save()
    }

    func finishedDrag(_ ids: Set<UUID>, accepted: Bool) {
        drag = nil
        if accepted && removeAfterDrag { remove(ids) }
    }

    /// Serialise drops and transforms so two pictures with the same name get separate files in the order received.
    private func enqueue(_ operation: @escaping @Sendable (ShelfFiles, inout [ShelfItem]) throws -> Void) {
        guard readError == nil else { panel.push(.shelf); return }
        let before = tail
        working += 1
        tail = Task { [weak self, files] in
            await before?.value
            guard let self else { return }
            defer {
                working -= 1
                if working == 0 { tail = nil }
            }
            // An earlier move or conversion is already on disk even when the next file fails.
            let (results, failure) = await Task.detached(priority: .userInitiated) { () -> ([ShelfItem], String?) in
                var results: [ShelfItem] = []
                do {
                    try operation(files, &results)
                    return (results, nil)
                } catch { return (results, error.localizedDescription) }
            }.value
            if !results.isEmpty {
                query = ""
                let urls = Set(results.map(\.url)), ids = Set(results.map(\.id))
                items.removeAll { urls.contains($0.url) || ids.contains($0.id) }
                items.insert(contentsOf: results, at: 0)
                deselect()
                save()
            }
            if let failure {
                self.error = failure
                panel.push(.shelf)
            }
        }
    }

    /// Quitting in the middle of a drop would lose what was dropped. An app that never delivers must not keep Toolsy open.
    func finish(within limit: Duration) async {
        let deadline = ContinuousClock.now + limit
        while isBusy, .now < deadline { try? await Task.sleep(for: .milliseconds(50)) }
    }

    func waitForWork() async { await tail?.value }

    func add(_ urls: [URL]) {
        var seen = Set<URL>()
        let unique = urls.filter { $0.isFileURL && seen.insert($0).inserted }
        guard !unique.isEmpty else { return }
        enqueue { files, results in
            for url in unique {
                if files.simulated && !files.permits(url) {
                    let name = url.lastPathComponent
                    let local = try files.store(Data(name.utf8), named: name + ".txt")
                    results.append(try files.describe(ShelfItem(url: local)))
                } else {
                    results.append(try files.describe(ShelfItem(url: url)))
                }
            }
        }
    }

    func add(_ data: Data, named name: String) {
        enqueue { files, results in
            let url = try files.store(data, named: name)
            results.append(try files.describe(ShelfItem(url: url)))
        }
    }

    enum Job: Sendable {
        case compress, merge, recognise, convert(ShelfMedia.Conversion), transfer(URL, move: Bool)
    }

    func perform(_ job: Job, on inputs: [ShelfItem]) {
        guard !inputs.isEmpty, !inputs.contains(where: \.missing) else { return }
        enqueue { files, results in
            let sources = inputs.map(files.resolve)
            guard !sources.contains(where: \.missing) else { throw CocoaError(.fileReadNoSuchFile) }
            for item in sources {
                let stem = item.url.deletingPathExtension().lastPathComponent
                let url: URL
                switch job {
                case .compress:
                    results.append(try files.describe(ShelfItem(url: files.compress(sources))))
                    return
                case .merge:
                    url = try files.store(ShelfMedia.merge(sources), named: String(localized: "Combined") + ".pdf")
                    results.append(try files.describe(ShelfItem(url: url)))
                    return
                case .convert(let format):
                    let data = try ShelfMedia.converted(item.url, to: format)
                    url = try files.store(data, named: stem + "." + (format.type.preferredFilenameExtension ?? "png"))
                case .recognise:
                    let text = try files.simulated ? String(localized: "Summer festival") : ShelfMedia.recognise(item.url)
                    url = try files.store(Data(text.utf8), named: stem + ".txt")
                case .transfer(let destination, let move):
                    url = try files.transfer(item, into: destination, move: move)
                    if move {
                        results.append(try files.describe(ShelfItem(id: item.id, url: url)))
                        continue
                    }
                }
                results.append(try files.describe(ShelfItem(url: url)))
            }
        }
    }

    func chooseFiles() {
        guard !isSimulated else {
            add(Data(String(localized: "Weekend plans").utf8), named: String(localized: "Weekend plans") + ".txt")
            return
        }
        Task {
            let picker = NSOpenPanel()
            picker.allowsMultipleSelection = true
            picker.canChooseDirectories = true
            add(await panel.chooseFiles(picker))
        }
    }

    func chooseFolder(for inputs: [ShelfItem], move: Bool) {
        guard !isSimulated else { return }
        Task {
            let picker = NSOpenPanel()
            picker.canChooseDirectories = true
            picker.canChooseFiles = false
            picker.canCreateDirectories = true
            guard let folder = await panel.chooseFiles(picker).first else { return }
            perform(.transfer(folder, move: move), on: inputs)
        }
    }
}
