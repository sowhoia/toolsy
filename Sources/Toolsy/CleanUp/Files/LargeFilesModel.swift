import Foundation
import Observation

@Observable
final class LargeFilesModel {
    enum Order: CaseIterable { case size, age }
    var order = Order.size
    var query = "" { didSet { narrowSelection() } }
    var kind: LargeFile.Kind? { didSet { narrowSelection() } }
    var limit = LargeFile.Limit.hundred { didSet { narrowSelection() } }
    var cursor: String?
    var preview: URL?
    var issue: String?
    private(set) var files: [LargeFile] = []
    private(set) var selection: Set<String> = []
    private(set) var scanning = false
    private(set) var scanned = false
    let trash = CleanUpTrash()
    let disk: CleanUpDisk?
    @ObservationIgnored private let panel: PanelState
    @ObservationIgnored private let worker = CleanUpWorker()
    @ObservationIgnored private var task: Task<Void, Never>?

    init(home: URL, panel: PanelState, isSimulated: Bool) {
        disk = CleanUpDisk(home: home, isSimulated: isSimulated)
        self.panel = panel
        panel.addVisibilityHandler { [weak self] visible in if !visible { self?.stop() } }
    }

    var estimate: Int64? { scanned ? files.filter { $0.size > limit.rawValue }.reduce(0) { $0 + $1.size } : nil }

    var matches: [LargeFile] {
        let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return files.filter { $0.size > limit.rawValue && (search.isEmpty || $0.path.localizedStandardContains(search)) }
    }

    var groups: [(kind: LargeFile.Kind, files: [LargeFile])] {
        let all = Dictionary(grouping: matches, by: \.kind)
        return LargeFile.Kind.allCases.compactMap { group in
            guard kind == nil || kind == group, let files = all[group] else { return nil }
            return (group, files.sorted {
                if order == .age, $0.date != $1.date { return $0.date < $1.date }
                if $0.size != $1.size { return $0.size > $1.size }
                return $0.path < $1.path
            })
        }
    }

    var visible: [LargeFile] { groups.flatMap(\.files) }
    var chosen: [LargeFile] { files.filter { selection.contains($0.id) } }

    /// Narrowing the view cannot leave a hidden selection behind a destructive button.
    private func narrowSelection() {
        let ids = Set(visible.map(\.id))
        selection.formIntersection(ids)
        if let cursor, !ids.contains(cursor) { self.cursor = nil }
    }

    func toggle(_ file: LargeFile) {
        cursor = file.id
        if !selection.insert(file.id).inserted { selection.remove(file.id) }
    }

    func chooseAll(_ chosen: Bool) { selection = chosen ? Set(visible.map(\.id)) : [] }

    func stop() {
        task?.cancel()
        scanning = false
        preview = nil
    }

    func start() {
        if panel.isVisible, !scanning, !scanned { scan() }
    }

    func scan() {
        guard !trash.busy else { return }
        stop()
        guard let disk else { issue = String(localized: "Toolsy couldn’t open the home folder."); return }
        issue = nil
        cursor = nil
        selection = []
        files = []
        scanned = false
        scanning = true
        task = Task {
            let result = await worker.run { cancelled in
                Result { try LargeFileScan(disk: disk).scan(isCancelled: cancelled) }
            }
            guard !Task.isCancelled else { return }
            scanning = false
            switch result {
            case .failure(LargeFileScan.SearchError.timedOut):
                issue = String(localized: "Spotlight took too long to respond. Try scanning again.")
            case .failure:
                issue = String(localized: "The search failed. Check Spotlight indexing and try again.")
            case .success(let result):
                if result.inaccessible { issue = String(localized: "Some files couldn’t be read. Check folder access and try again.") }
                files = result.files
                scanned = true
            }
        }
    }

    func ask() {
        let items = chosen
        guard !items.isEmpty, !trash.busy, let disk else { return }
        let size = Format.storage(items.reduce(0) { $0 + $1.size })
        panel.confirm(ConfirmationRequest(
            title: String(localized: "Move \(size) to the Trash?"),
            message: String(localized: "Empty the Trash to free space. You can undo this until you quit Toolsy or empty the Trash."),
            details: items.map(\.path), confirmTitle: String(localized: "Move to Trash"), isDestructive: true
        ) { [weak self] in
            guard let self, !self.trash.busy else { return }
            self.trash.start()
            self.preview = nil
            Task {
                let result = await self.worker.run { _ in LargeFileScan(disk: disk).remove(items) }
                self.trash.finish(result)
                let moved = Set(result.moves.map(\.original.path))
                self.files.removeAll { moved.contains($0.id) }
                self.selection.subtract(moved)
                self.cursor = nil
            }
        })
    }

    func undo() {
        guard let disk else { return }
        trash.undo(on: disk, worker: worker) {
            self.scanned = false
            if self.panel.currentPage == .largeFiles { self.start() }
        }
    }
}
