import Observation

/// The cards under “What would help”. The advice is ranked anew with every sample, but a card on screen keeps its place
/// among the others: nothing may jump away under the pointer because something else has become more pressing.
@Observable
final class AdviceList {
    private(set) var cards: [Advice] = []
    /// Which cards and rows there are, whatever their numbers. The page glides when this changes.
    private(set) var outline: [String] = []
    /// The cards whose programs are listed, for as long as the page is open.
    var unfolded: Set<Advice.ID> = []

    @ObservationIgnored private var latest: [Advice] = []
    @ObservationIgnored private var ended: Set<ProcessKey> = []
    @ObservationIgnored private var slowed: Set<ProcessGroup.ID> = []

    /// Shows new advice.
    func show(_ advice: [Advice]) {
        latest = advice
        arrange()
    }

    /// Takes off the cards what has ended by the user's word, before the next sample misses it.
    func remove(_ ended: Set<ProcessKey>) {
        guard !ended.isSubset(of: self.ended) else { return }
        self.ended.formUnion(ended)
        arrange()
    }

    /// Takes the cards away that suggest slowing down what is slowed down now, as soon as it is.
    func remove(slowed: Set<ProcessGroup.ID>) {
        guard slowed != self.slowed else { return }
        self.slowed = slowed
        arrange()
    }

    private func arrange() {
        let new = Self.arranged(latest.compactMap { $0.without(ended, slowed: slowed) }, previous: cards.map(\.id))
        if new != cards { cards = new }
        let newOutline = new.flatMap(\.outline)
        if newOutline != outline { outline = newOutline }
    }

    /// The cards for `advice`, which comes with the most pressing first, given the ids of those on screen. What is slowed
    /// down has a section of its own.
    static func arranged(_ advice: [Advice], previous: [Advice.ID]) -> [Advice] {
        let ranked = advice.filter { if case .slowedDown = $0.kind { false } else { true } }
        var cards = previous.compactMap { id in ranked.first { $0.id == id } }
        for (rank, card) in ranked.enumerated() where !previous.contains(card.id) {
            let lessPressing = Set(ranked[(rank + 1)...].map(\.id))
            cards.insert(card, at: cards.firstIndex { lessPressing.contains($0.id) } ?? cards.count)
        }
        return cards
    }
}

private extension Advice {
    /// The same without what has been dealt with; nil when that leaves nothing to say.
    func without(_ ended: Set<ProcessKey>, slowed: Set<ProcessGroup.ID>) -> Advice? {
        switch kind {
        case .busyInBackground(let group, _):
            return slowed.contains(group.id) ? nil : self
        case .idleApps(let apps):
            let left = apps.filter { app in app.group.applicationKey.map { !ended.contains($0) } ?? true }
            return left.isEmpty ? nil : Advice(id: id, severity: severity, kind: .idleApps(left))
        case .leftRunning(let programs):
            let left = programs.compactMap { program -> LeftRunning? in
                let members = program.members.filter { !ended.contains($0.key) }
                return members.isEmpty ? nil : LeftRunning(group: program.group, members: members)
            }
            return left.isEmpty ? nil : Advice(id: id, severity: severity, kind: .leftRunning(left))
        case .diskNearlyFull, .memoryShort, .slowedDown:
            return self
        }
    }

    var outline: [String] {
        let rows: [String] = switch kind {
        case .memoryShort(_, let largest): largest.map(\.id)
        case .leftRunning(let programs): programs.flatMap { $0.members.map { String($0.key.pid) } }
        case .idleApps(let apps): apps.map(\.id)
        case .diskNearlyFull, .busyInBackground, .slowedDown: []
        }
        return [id] + rows
    }
}
