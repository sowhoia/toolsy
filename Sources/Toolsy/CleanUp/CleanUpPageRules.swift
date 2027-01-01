import Foundation

/// What the page shows below its header.
enum CleanUpStage: Equatable {
    /// A scan is under way, or about to start, and has found nothing yet.
    case looking
    /// What a scan has found so far or altogether, to choose from.
    case list
    case nothingFound
    /// The user has stopped a scan that had found nothing.
    case stopped
    case removing
    case finished(CleanUpResult)
    case failed(String)

    /// `wasStopped`: the user has stopped a scan on this page.
    init(_ phase: CleanUpModel.Phase, hasPlaces: Bool, wasStopped: Bool) {
        self = switch phase {
        case .idle: wasStopped ? .stopped : .looking
        case .scanning: hasPlaces ? .list : .looking
        case .ready: hasPlaces ? .list : .nothingFound
        case .removing: .removing
        case .finished(let result): .finished(result)
        case .failed(let message): .failed(message)
        }
    }
}

extension CleanUpModel {
    var isScanning: Bool { isBusy && !isRemoving }

    /// Whether the page starts a scan by itself, for the user has come for one. `wasStopped`: on this page, the user has
    /// stopped a scan and wants what it had found, not another one. One that ended early for any other reason (the page
    /// was left, the panel closed) counts as not made, and so does one that is out of date.
    static func startsScan(in phase: Phase, isIncomplete: Bool, isOutdated: Bool, wasStopped: Bool) -> Bool {
        guard !wasStopped else { return false }
        return switch phase {
        case .idle, .failed: true
        case .ready: isIncomplete || isOutdated
        case .scanning, .removing, .finished: false
        }
    }

    /// The chosen items, in their places; the biggest place first.
    var chosenPlaces: [CleanUpPlace] {
        let places = sections.flatMap(\.places).compactMap { place in
            var place = place
            place.items.removeAll { !isSelected($0) }
            return place.items.isEmpty ? nil : place
        }
        return CleanUpOrder.arranged(places)
    }
}

/// Where the places of a section stand in the list.
enum CleanUpOrder {
    /// The biggest first. While the user is at the list, `shown` names the places as they stand on screen: those stay where
    /// they are, whatever is found meanwhile, and what is new comes below them.
    static func arranged(_ places: [CleanUpPlace], keeping shown: [CleanUpPlace.ID] = []) -> [CleanUpPlace] {
        guard !shown.isEmpty else {
            return places.sorted { ($0.size, $1.title) > ($1.size, $0.title) }
        }
        let positions = Dictionary(shown.enumerated().map { ($1, $0) }, uniquingKeysWith: min)
        return places.enumerated()
            .sorted { (positions[$0.element.id] ?? Int.max, $0.offset) < (positions[$1.element.id] ?? Int.max, $1.offset) }
            .map(\.element)
    }
}

/// The sidebar counts matches in every group. The list and its selection controls share the same subset of them.
struct CleanUpResults {
    let query: String
    let group: CleanUpSection.Kind?
    let groups: [CleanUpSection]
    let visible: [CleanUpSection]
    let total: Int
    let count: Int

    var isSearching: Bool { !query.isEmpty }
    var isFiltered: Bool { isSearching || group != nil }

    init(_ sections: [CleanUpSection], query: String, group: CleanUpSection.Kind?) {
        self.query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        self.group = group
        let words = query.split(whereSeparator: \.isWhitespace)
        total = sections.flatMap(\.places).reduce(0) { $0 + $1.items.count }
        groups = words.isEmpty ? sections : sections.map { section in
            let places = section.places.compactMap { place -> CleanUpPlace? in
                let terms = words.filter { !place.title.localizedStandardContains($0) }
                guard !terms.isEmpty else { return place }
                var place = place
                place.items = place.items.filter { item in
                    let path = "~/" + item.id.path.text
                    return terms.allSatisfy { word in
                        item.title.localizedStandardContains(word) || item.detail?.localizedStandardContains(word) == true
                            || path.localizedStandardContains(word) || item.appPath?.localizedStandardContains(word) == true
                    }
                }
                return place.items.isEmpty ? nil : place
            }
            return CleanUpSection(id: section.id, places: CleanUpOrder.arranged(places))
        }
        visible = groups.filter { !$0.places.isEmpty && (group == nil || group == $0.id) }
        count = visible.flatMap(\.places).reduce(0) { $0 + $1.items.count }
    }

    func hiddenSelection(in model: CleanUpModel) -> Set<CleanUpItem.ID> {
        guard isFiltered else { return [] }
        return model.selection.subtracting(visible.lazy.flatMap(\.places).flatMap(\.items).map(\.id))
    }

    func deselectHidden(in model: CleanUpModel) {
        guard model.phase == .ready else { return }
        let hidden = hiddenSelection(in: model)
        for section in model.sections {
            let changes = section.including { hidden.contains($0.id) }
            if !changes.places.isEmpty { model.setSelected(false, changes) }
        }
    }

    func choice(in model: CleanUpModel) -> CleanUpModel.Choice? {
        let available = visible.flatMap(\.places).flatMap(\.items).filter { !$0.isInUse }
        guard !available.isEmpty else { return nil }
        return CleanUpModel.Choice.allCases.first { choice in
            available.allSatisfy { model.isSelected($0) == choice.includes($0) }
        }
    }

    func choose(_ choice: CleanUpModel.Choice, in model: CleanUpModel) {
        guard model.phase == .ready else { return }
        for section in visible {
            for selected in [true, false] {
                let changes = section.including { choice.includes($0) == selected && model.isSelected($0) != selected }
                if !changes.places.isEmpty { model.setSelected(selected, changes) }
            }
        }
    }
}

private extension CleanUpModel.Choice {
    func includes(_ item: CleanUpItem) -> Bool {
        self == .all || self == .recommended && item.isPreselected
    }
}

private extension CleanUpSection {
    func including(_ test: (CleanUpItem) -> Bool) -> Self {
        let places = places.compactMap { place -> CleanUpPlace? in
            var place = place
            place.items = place.items.filter(test)
            return place.items.isEmpty ? nil : place
        }
        return Self(id: id, places: places)
    }
}

extension CleanUpPlace {
    /// Whether there is more to see than the place itself says: several items, or one that has a name of its own.
    var unfolds: Bool {
        items.count > 1 || items.first?.title != title
    }

    /// How many of its items an unfolded place shows, the biggest, until the user asks for all of them. Nothing is hidden
    /// for the sake of one or two rows.
    func shownItems(all: Bool) -> ArraySlice<CleanUpItem> {
        items.prefix(all || items.count <= Self.fewItems + 2 ? items.count : Self.fewItems)
    }

    private static let fewItems = 8

    /// The items that share their title with another one: only for these does the list say where they are.
    var ambiguousTitles: Set<String> {
        let counts = Dictionary(items.map { ($0.title, 1) }, uniquingKeysWith: +)
        return Set(counts.filter { $0.value > 1 }.keys)
    }

    var isInUse: Bool { items.allSatisfy(\.isInUse) }

    /// Everything that uses some of it, in the order of the items.
    var users: [String] {
        var known: Set<String> = []
        return items.flatMap(\.users).filter { known.insert($0).inserted }
    }

    var isAtLeast: Bool { items.contains(where: \.isAtLeast) }
}
