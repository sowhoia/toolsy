import Foundation

/// A size as the page writes it and as VoiceOver reads it.
struct CleanUpAmount: Equatable {
    let text: String
    let spoken: String

    /// `isAtLeast`: parts could not be read.
    init(_ bytes: Int64, isAtLeast: Bool = false) {
        let size = Format.storage(bytes)
        text = isAtLeast ? "≥ " + size : size
        spoken = isAtLeast ? String(localized: "at least \(size)") : size
    }
}

extension CleanUpAmount {
    /// Only a folder counted in this total can make it a lower bound.
    init(in places: [CleanUpPlace], including: (CleanUpItem) -> Bool = { _ in true }) {
        var bytes: Int64 = 0
        var isAtLeast = false
        for place in places {
            for item in place.items where including(item) {
                bytes += item.size
                if item.isAtLeast { isAtLeast = true }
            }
        }
        self.init(bytes, isAtLeast: isAtLeast)
    }
}

// MARK: The list

extension CleanUpActivity {
    /// "Used yesterday", to the day. A date still to come (some clock was wrong) counts as today.
    func text(now: Date = .now, locale: Locale = .autoupdatingCurrent) -> String {
        let day = Date.AnchoredRelativeFormatStyle(anchor: min(date, now), allowedFields: [.day, .week, .month, .year],
                                                   presentation: .named, locale: locale).format(now)
        return switch self {
        case .used: String(localized: "Used \(day)")
        case .changed: String(localized: "Changed \(day)")
        }
    }
}

extension CleanUpItem {
    /// The quiet lines under the title of an item in an unfolded place: only what the place has not said already.
    func captions(cost placeCost: String, showsDetail: Bool, now: Date = .now) -> [String] {
        var lines: [String] = []
        if showsDetail, let detail { lines.append(detail) }
        if isInUse {
            lines.append(Self.inUse(by: users))
        } else {
            if cost != placeCost { lines.append(cost) }
            if let activity { lines.append(activity.text(now: now)) }
        }
        return lines
    }

    static func inUse(by users: [String]) -> String {
        String(localized: "In use by \(users.formatted(.list(type: .and)))")
    }
}

extension CleanUpPlace {
    /// Under the cost, when only some of the items are in use: why the place does not go as a whole.
    var partInUse: String? {
        let used = items.filter(\.isInUse)
        guard !used.isEmpty, used.count < items.count else { return nil }
        let size = Format.storage(used.reduce(0) { $0 + $1.size })
        return String(localized: "\(size) in use by \(users.formatted(.list(type: .and)))")
    }
}

/// What has to be said about a scan below its result.
enum CleanUpNotes {
    /// Until then a scan is as good as new.
    private static let freshness: TimeInterval = 3600

    static func about(isIncomplete: Bool, hasUnreadableParts: Bool, scanned: Date?, now: Date = .now) -> [String] {
        var notes: [String] = []
        if isIncomplete { notes.append(String(localized: "The scan was stopped, so there may be more.")) }
        if hasUnreadableParts {
            notes.append(String(localized: "Some folders couldn’t be read: sizes marked ≥ may be larger."))
        }
        if let scanned, now.timeIntervalSince(scanned) >= freshness {
            let time = Date.AnchoredRelativeFormatStyle(anchor: scanned, presentation: .named).format(now)
            notes.append(String(localized: "Scanned \(time). Sizes may have changed since."))
        }
        return notes
    }
}

/// The button at the bottom of the page: it names the amount, or says why there is nothing to press.
struct CleanUpButtonText: Equatable {
    let title: String
    let isEnabled: Bool

    init(isScanning: Bool, selectedCount: Int, selected: CleanUpAmount) {
        isEnabled = !isScanning && selectedCount > 0
        title = if isScanning {
            String(localized: "Scanning…")
        } else if selectedCount == 0 {
            String(localized: "Nothing selected")
        } else {
            String(localized: "Clean \(selected.text)")
        }
    }
}

// MARK: The question

/// What the page asks before it removes anything: how much, from where, that it is final, and which of it does not simply
/// come back.
struct CleanUpQuestion: Equatable {
    let title: String
    let message: String
    /// What a user should know beyond "it comes back by itself", one line for each such place.
    let warning: String?
    /// The places with their sizes.
    let details: [String]

    /// More would make a dialog nobody reads.
    private static let namedPlaces = 5, namedCosts = 3

    /// `chosen` has the chosen items only, the biggest place first.
    init(_ chosen: [CleanUpPlace], ordinaryCosts: Set<String> = Self.ordinaryCosts) {
        title = String(localized: "Remove \(CleanUpAmount(in: chosen).text) for good?")

        let isOrdinary = { (item: CleanUpItem) in item.isPreselected || ordinaryCosts.contains(item.cost) }
        let costs = chosen.flatMap { place in
            Set(place.items.filter { !isOrdinary($0) }.map(\.cost)).sorted().map { place.title + ": " + $0 }
        }
        let final = String(localized: "Places: \(chosen.count). The files are deleted at once, not moved to the Trash.")
        message = if costs.isEmpty {
            final + " " + String(localized: "Programs make them again when they need them.")
        } else if chosen.contains(where: { $0.items.contains(where: isOrdinary) }) {
            final + " " + String(localized: "Programs make them again when they need them, except for this:")
        } else {
            final
        }
        warning = costs.isEmpty ? nil : Self.warning(costs)
        details = Self.sizes(of: chosen)
    }

    private static func warning(_ costs: [String]) -> String {
        var lines = Array(costs.prefix(namedCosts))
        if costs.count > namedCosts {
            lines.append(String(localized: "More like this: \(Int64(costs.count - namedCosts)). The list says what they cost."))
        }
        return lines.count == 1 ? lines[0] : lines.map { "• " + $0 }.joined(separator: "\n")
    }

    private static func sizes(of places: [CleanUpPlace]) -> [String] {
        // One more than that is named as well: a line for "the others" would take the same room.
        let named = places.prefix(places.count <= namedPlaces + 1 ? places.count : namedPlaces)
        var lines = named.map { $0.title + ": " + CleanUpAmount(in: [$0]).text }
        if named.count < places.count {
            let rest = CleanUpAmount(in: Array(places.dropFirst(named.count))).text
            lines.append(String(localized: "Others: \(rest)"))
        }
        return lines
    }

    /// The costs at which a scan chooses something by itself: it comes back in ordinary work, after a wait at most.
    static var ordinaryCosts: Set<String> {
        Set(CleanUpCatalogue.rules().filter { $0.preselection != .never }.map(\.cost))
    }

    func request(onConfirm: @escaping () -> Void) -> ConfirmationRequest {
        ConfirmationRequest(title: title, message: message, warning: warning, details: details,
                            confirmTitle: String(localized: "Remove"), isDestructive: true, onConfirm: onConfirm)
    }
}

// MARK: The result

/// What came of a removal, in plain words and with what was measured.
struct CleanUpOutcome: Equatable {
    /// Something that is still there, or partly.
    struct Skipped: Identifiable, Equatable {
        let id: CleanUpItem.ID
        let title: String
        let reason: String
    }

    let title: String
    /// What was removed, as `title` has it. Nil when that is nothing.
    let amount: String?
    /// The sentences below the title.
    let details: [String]
    let skipped: [Skipped]

    var hasRemoved: Bool { amount != nil }

    init(_ result: CleanUpResult) {
        amount = result.removedBytes > 0 ? Format.storage(result.removedBytes) : nil
        title = amount.map { String(localized: "\($0) removed") } ?? String(localized: "Nothing was removed")
        var details: [String] = []
        let explanation = result.explanation
        if amount != nil, let gained = result.gained, let free = result.freeAfter.map(Format.storage) {
            let more = Format.storage(gained)
            let space = if gained > 0 {
                String(localized: "The disk has \(more) more free space now: \(free).")
            } else if explanation != nil {
                String(localized: "The disk has no more free space than before: \(free).")
            } else {
                // Little was removed: what is written to a disk all the time is enough to use it up.
                String(localized: "The disk has no more free space than before: \(free). Other programs write to it as well.")
            }
            details.append(space)
        }
        if let explanation { details.append(explanation) }
        if result.wasStopped { details.append(String(localized: "You stopped it. What is left is still selected.")) }
        self.details = details
        skipped = result.skipped.map { Skipped(id: $0.id, title: $0.title, reason: Self.text($0.reason)) }
    }

    private static func text(_ reason: CleanUpResult.Skipped.Reason) -> String {
        switch reason {
        case .inUse(let users): CleanUpItem.inUse(by: users)
        case .changed: String(localized: "It has changed since the scan.")
        case .filesLeft(let files):
            String(localized: "Files left behind: \(Int64(files)). They are in use, locked or belong to somebody else.")
        case .refused: String(localized: "macOS didn’t allow it.")
        }
    }

    /// The title of the list of what was skipped.
    var skippedTitle: String? {
        skipped.isEmpty ? nil : String(localized: "Not removed (\(skipped.count))")
    }

    /// What VoiceOver says when the removal ends, wherever the user's focus is by then.
    var announcement: String {
        ([title] + details + [skippedTitle].compactMap(\.self)).joined(separator: "\n")
    }
}
