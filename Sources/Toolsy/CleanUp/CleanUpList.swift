import AppKit
import SwiftUI

/// What a scan has found, by kind, to choose from. Places appear while the scan goes on; what the user points at or has
/// unfolded stays where it is meanwhile.
struct CleanUpList: View {
    @Environment(CleanUpModel.self) private var model
    @Environment(PanelState.self) private var panel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The model's, in the order of the list, once it has appeared. Kept here so that the panel grows smoothly as places come.
    @State private var shown: [CleanUpSection]?
    /// Where the pointer came to be over the list. One that merely lies where the list appears points at nothing.
    @State private var pointer: CGPoint?
    @State private var isPointedAt = false
    @State private var unfolded: Set<CleanUpPlace.ID> = []
    @State private var shownInFull: Set<CleanUpPlace.ID> = []

    var body: some View {
        let sections = shown ?? arranged()
        // Said once, where it is needed first.
        let withUse = sections.first { $0.places.contains { !$0.users.isEmpty } }?.id
        VStack(spacing: Metrics.tileSpacing) {
            ForEach(sections) { section in
                SectionGroup(section.title, footer: section.id == withUse
                    ? String(localized: "What a program is using can’t be removed. Quit it and scan again.") : nil) {
                    ForEach(section.places) { place in
                        row(place, in: section.id)
                    }
                }
                .transition(.opacity)
            }
        }
        .onContinuousHover { phase in
            switch phase {
            case .active(let point):
                if pointer == nil { pointer = point } else if pointer != point, !isPointedAt { isPointedAt = true }
            case .ended:
                pointer = nil
                isPointedAt = false
            }
        }
        .onChange(of: model.sections, initial: true) { update() }
        .onChange(of: isHeld) { update() }
    }

    /// The user is at the list. A panel that closes under the pointer does not tell the views in it that the pointer left.
    private var isHeld: Bool {
        isPointedAt && panel.isVisible || !unfolded.isEmpty
    }

    private func arranged(keeping places: [CleanUpPlace.ID] = []) -> [CleanUpSection] {
        model.sections.map { CleanUpSection(id: $0.id, places: CleanUpOrder.arranged($0.places, keeping: places)) }
    }

    private func update() {
        let before = (shown ?? []).flatMap { $0.places.map(\.id) }
        let updated = arranged(keeping: isHeld ? before : [])
        // There from the start, or only with other numbers: nothing moves.
        if shown == nil || updated.flatMap({ $0.places.map(\.id) }) == before {
            shown = updated
        } else {
            animate { shown = updated }
        }
    }

    private func row(_ place: CleanUpPlace, in kind: CleanUpSection.Kind) -> some View {
        let isUnfolded = unfolded.contains(place.id)
        let actions = CleanUpRowActions(
            choosePlace: { model.setSelected($0, place) },
            chooseItem: { model.setSelected($1, $0) },
            unfold: { animate { unfolded.formSymmetricDifference([place.id]) } },
            showAll: { animate { _ = shownInFull.insert(place.id) } },
            showInFinder: { item in
                if let url = model.url(of: item) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            }
        )
        return CleanUpPlaceRow(place: place, selection: model.selection(of: place),
                               items: isUnfolded ? items(of: place, in: kind, actions: actions) : [],
                               isUnfolded: isUnfolded, actions: actions)
            .equatable()
    }

    private func items(of place: CleanUpPlace, in kind: CleanUpSection.Kind, actions: CleanUpRowActions) -> [CleanUpItemRow] {
        let ambiguous = place.ambiguousTitles
        return place.shownItems(all: shownInFull.contains(place.id)).map { item in
            CleanUpItemRow(item: item, captions: item.captions(cost: place.cost, showsDetail: ambiguous.contains(item.title)),
                           icon: model.icon(of: item), isChosen: model.isSelected(item),
                           offersFinder: kind == .apps && item.appPath == nil, actions: actions)
        }
    }

    private func animate(_ change: () -> Void) {
        withAnimation(Motion.resolve(Motion.gentle, reduceMotion: reduceMotion), change)
    }
}
