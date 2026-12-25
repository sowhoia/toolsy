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
