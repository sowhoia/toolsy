import Foundation
import Observation

/// Which programs a list shows, in which order, and which of them is unfolded: the model of the Processes page and of the
/// lists in the dashboard's details.
///
/// The rows follow the samples calmly (`ProcessRow.members`, `ProcessRow.order`). While the pointer is over them or one is
/// unfolded they hold still altogether: values go on updating, a program that ends keeps its place, and a new one waits.
@Observable
final class ProcessListing {
    private(set) var rows: [ProcessRow] = []
    /// False until there is a sample to show.
    private(set) var hasSamples = false
    /// How many programs there are to list, shown or not: all, or those the search finds.
    private(set) var total = 0
    private(set) var measure: ProcessMeasure
    private(set) var query = ""
    /// Every program is listed, not only the first `count`.
    private(set) var showsAll = false
    /// The program whose details are shown under its row.
    private(set) var unfolded: ProcessGroup.ID?
    /// Those details; nil when it has ended.
    private(set) var detail: ProgramDetail?

    /// The pointer is over the rows.
    @ObservationIgnored var isPointedAt = false
    /// Where the unfolded program is on the page. Not observed: it changes with every step of a scroll.
    @ObservationIgnored var frame: UnfoldedFrame?

    @ObservationIgnored private let count: Int
    @ObservationIgnored private let readFolder: (pid_t) -> String?
    @ObservationIgnored private var groups: [ProcessGroup] = []
    /// Where the processes run that were asked. Each question is a system call, so none is put twice.
    @ObservationIgnored private var places: [ProcessKey: ProcessPlace] = [:]

    /// `count` is how many programs are listed until the user asks for all, and `unfolded` one to begin with.
    init(by measure: ProcessMeasure, count: Int, unfolded: ProcessGroup.ID? = nil,
         readFolder: @escaping (pid_t) -> String? = ProcessFacts.workingDirectory) {
        self.measure = measure
        self.count = count
        self.unfolded = unfolded
        self.readFolder = readFolder
    }

    /// There are more programs than are listed. A search lists all it finds.
    var hasMore: Bool { total > rows.count && !isWhole }

    private var isWhole: Bool { showsAll || !words.isEmpty }

    // MARK: Samples

    /// Replace the ranking in one frame. Animating a sort would move names and figures through other rows.
    func take(_ groups: [ProcessGroup]) {
        guard !groups.isEmpty else { return }
        self.groups = groups
        show(isHeld ? held() : listed(after: rows.map(\.id)))
    }

    private var isHeld: Bool {
        !rows.isEmpty && (isPointedAt || unfolded != nil)
    }

    // MARK: What the user asks for

    /// Another ranking is another list: it starts at the top, with nothing unfolded.
    func rank(by measure: ProcessMeasure) {
        self.measure = measure
        unfolded = nil
        show(listed(after: []))
    }

    /// Lists every program with these words in its name, that of its interpreter or the folder it runs in.
    func search(_ query: String) {
        self.query = query
        detail = nil
        show(listed(after: []))
    }

    func showAll() {
        showsAll = true
        show(listed(after: rows.map(\.id)))
    }

    /// Unfolds a program, and folds the one before, or folds it.
    func toggle(_ id: ProcessGroup.ID) {
        unfolded = unfolded == id ? nil : id
        detail = nil
        show(rows)
    }

    /// The row to scroll to the top so that the unfolded program is in view with its details. Nil when it is.
    var rowRevealingUnfolded: ProcessGroup.ID? {
        guard let rowsAbove = frame?.rowsAbove, let index = rows.firstIndex(where: { $0.id == unfolded }) else { return nil }
        return rows[max(0, index - rowsAbove)].id
    }

    // MARK: Rows

    private func show(_ new: [ProcessRow]) {
        guard !groups.isEmpty else { return }
        hasSamples = true
        if new != rows { rows = new }
        let row = new.first { $0.id == unfolded }
        // One that is not listed cannot be folded by anybody, and would hold the others still.
        if row == nil, unfolded != nil { unfolded = nil }
        let newDetail = row.flatMap { row in row.hasEnded ? nil : describe(row.group) }
        if newDetail != detail { detail = newDetail }
    }

    private func describe(_ group: ProcessGroup) -> ProgramDetail {
        ProgramDetail(of: group, after: detail, by: measure,
                      isFound: { member in contains(words, in: [place(of: member, in: group).folderPath]) },
                      place: { place(of: $0, in: group) })
    }

    /// The same rows with the values of the latest sample.
    private func held() -> [ProcessRow] {
        total = found().count
        let latest = Dictionary(groups.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let maximum = highest
        return rows.map { ProcessRow(latest[$0.id] ?? $0.group, measure: measure, highest: maximum, hasEnded: latest[$0.id] == nil) }
    }

    /// The programs that belong in the list; those of `previous` keep their places through noise.
    private func listed(after previous: [ProcessGroup.ID]) -> [ProcessRow] {
        let found = found()
        total = found.count
        var top = ProcessRow.members(of: found, count: isWhole ? found.count : count, previous: previous, by: measure)
        if let unfolded, !top.contains(where: { $0.id == unfolded }) { top += found.filter { $0.id == unfolded } }
        let maximum = highest
        return ProcessRow.order(top, previous: previous, by: measure).map { ProcessRow($0, measure: measure, highest: maximum) }
    }

    /// Of all programs, also those a search leaves out: its bars then mean the same.
    private var highest: Double { groups.reduce(0) { max($0, measure.value(of: $1)) } }

    // MARK: Searching

    private var words: [Substring] { query.split(whereSeparator: \.isWhitespace) }

    /// What the search finds, or everything, the highest first.
    private func found() -> [ProcessGroup] {
        let ranked = measure.ranked(groups), words = words
        guard !words.isEmpty else { return ranked }
        return ranked.filter { group in
            // Many processes of a program run in the same folder.
            let folders = Set(group.members.compactMap { place(of: $0, in: group).folderPath })
            return words.allSatisfy { contains([$0], in: [group.name, group.interpreter] + Array(folders)) }
        }
    }

    /// Whether one of the words is in one of the texts, whatever the case and accents.
    private func contains(_ words: [Substring], in texts: [String?]) -> Bool {
        words.contains { word in texts.contains { $0?.localizedStandardContains(word) == true } }
    }

    private func place(of member: ProcessMember, in group: ProcessGroup) -> ProcessPlace {
        if let known = places[member.key] { return known }
        let place = ProcessPlace(of: member, role: group.role, readFolder: readFolder)
        places[member.key] = place
        return place
    }
}

/// How much of the unfolded program the page shows.
nonisolated struct UnfoldedFrame: Equatable {
    /// The page fades out towards its ends.
    static let fade: CGFloat = 16

    /// How tall its row and its details are together.
    let height: CGFloat
    /// The top and the bottom of what the page shows, measured from the top of the row.
    let top: CGFloat
    let bottom: CGFloat

    /// How many rows above it stay in view when the page scrolls to show all of it, and no further than that takes: one at
    /// least, as the first is half faded. Nil when all of it is in view.
    @MainActor var rowsAbove: Int? {
        if top > -Self.fade { return 1 }
        guard bottom < height + Self.fade else { return nil }
        return max(1, Int((bottom - top - height - Self.fade) / (ProgramRow.height + ProgramRow.spacing)))
    }
}
