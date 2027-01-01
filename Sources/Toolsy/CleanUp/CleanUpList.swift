import AppKit
import SwiftUI

/// What a scan has found, to choose from: a row for each kind with its places underneath. Places
/// appear while the scan goes on; what the user points at or has unfolded stays where it is meanwhile.
struct CleanUpList: View {
    enum Presentation {
        case panel
        case workspace(CleanUpResults)
    }

    var presentation = Presentation.panel
    @Environment(CleanUpModel.self) private var model
    @Environment(PanelState.self) private var panel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The model's, in the order of the list, once it has appeared. Kept here so that the panel grows smoothly as places come.
    @State private var shown: [CleanUpSection]?
    /// Where the pointer came to be over the list. One that merely lies where the list appears points at nothing.
    @State private var pointer: CGPoint?
    @State private var isPointedAt = false
    @State private var open: CleanUpSection.Kind?
    @State private var unfolded: Set<CleanUpPlace.ID> = []
    @State private var shownInFull: Set<CleanUpPlace.ID> = []

    var body: some View {
        let sections = shown ?? arranged()
        Group {
            switch presentation {
            case .panel: kinds(sections)
            case .workspace(let results):
                let visible = results.isSearching ? results.visible : sections.filter { results.group == nil || $0.id == results.group }
                ScrollView {
                    VStack(spacing: 16) {
                        ForEach(visible) { section in
                            CleanUpWorkspaceSection(section: section, isSearching: results.isSearching) {
                                row($0, in: section.id, isSearching: results.isSearching)
                            }
                        }
                    }
                }
                .id(results.group)
                .id(results.query)
                .debugAnchor("scroll")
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

    private func kinds(_ sections: [CleanUpSection]) -> some View {
        VStack(spacing: 0) {
            ForEach(sections) { section in
                if section.id != sections.first?.id { Hairline() }
                CleanUpKindRow(section: section, isOpen: open == section.id) {
                    animate { open = open == section.id ? nil : section.id }
                }
                if open == section.id {
                    VStack(alignment: .leading, spacing: CleanUpItemRow.spacing) {
                        ForEach(section.places) { place in
                            row(place, in: section.id).equatable()
                        }
                        if section.places.contains(where: { !$0.users.isEmpty }) {
                            CleanUpNoteLines(notes: [String(localized: "What a program is using can’t be removed. Quit it and scan again.")])
                        }
                    }
                    .padding(.leading, CheckMark.size + CheckMark.spacing)
                    .padding(.trailing, 22)
                    .padding(.top, 6)
                    .padding(.bottom, 16)
                    .transition(.opacity)
                }
            }
        }
        .padding(.horizontal, Metrics.gridTilePadding)
        .padding(.vertical, 4)
        .groupSurface()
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

    private func row(_ place: CleanUpPlace, in kind: CleanUpSection.Kind, isSearching: Bool = false) -> CleanUpPlaceRow {
        // The workspace draws matches lazily, independently of the user's disclosure choices.
        let isUnfolded = !isSearching && unfolded.contains(place.id)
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

/// The checkbox chooses a whole kind. The rest of the row opens the places previewed under its name.
struct CleanUpKindRow: View {
    let section: CleanUpSection
    let isOpen: Bool
    var isWorkspace = false
    var canChoose = true
    let action: () -> Void
    @Environment(CleanUpModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let size = CleanUpAmount(in: section.places)
        let selected = CleanUpAmount(in: section.places, including: model.isSelected)
        let state = model.selection(of: section).checkState
        let caption = caption(state: state, selected: selected)
        HStack(spacing: CheckMark.spacing) {
            CheckBox(section.title, hint: size.spoken, state: state) { model.setSelected($0, section) }
                .disabled(!canChoose || model.phase != .ready || section.places.allSatisfy(\.isInUse))
                .debugAnchor("cleanup-kind-check:\(section.id.name)")
            Button(action: action) {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(section.title)
                            .font(.system(size: 13, weight: .semibold))
                            .fixedSize(horizontal: false, vertical: true)
                        Text(caption)
                            .font(.system(size: 12).monospacedDigit())
                            .foregroundStyle(.secondary)
                            .lineLimit(isWorkspace ? 2 : 1)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .multilineTextAlignment(.leading)
                    Spacer(minLength: 0)
                    if !section.places.isEmpty {
                        Text(size.text)
                            .font(.system(size: 13, weight: .semibold).monospacedDigit())
                            .fixedSize()
                    }
                    Image(systemName: "chevron.right")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(isOpen ? .primary : .secondary)
                        .frame(width: 14)
                        .rotationEffect(.degrees(isOpen && !isWorkspace ? 90 : 0))
                }
                .frame(minHeight: isWorkspace ? 46 : 58)
                .contentShape(.rect)
            }
            .buttonStyle(RowButtonStyle())
            .disabled(section.places.isEmpty)
            .accessibilityLabel(state == .mixed ? section.title : section.title + ", " + caption)
            .accessibilityValue(String(localized: "\(selected.spoken) of \(size.spoken) selected"))
            .accessibilityAddTraits(isWorkspace && isOpen ? .isSelected : [])
            .accessibilityHint(isOpen && !isWorkspace ? String(localized: "Hides details") : String(localized: "Shows details"))
            .debugAnchor("cleanup-kind:\(section.id.name)")
        }
        .background {
            if isOpen && isWorkspace {
                Color.clear.cellSurface(isSelected: true)
                    .padding(.horizontal, -10)
                    .padding(.vertical, -4)
            }
        }
        .animation(Motion.resolve(Motion.snappy, reduceMotion: reduceMotion), value: isOpen)
    }

    private func caption(state: CheckState, selected: CleanUpAmount) -> String {
        if section.places.isEmpty { return String(localized: "Nothing found") }
        if section.places.allSatisfy(\.isInUse) { return String(localized: "In use") }
        if state == .mixed { return String(localized: "\(selected.text) selected") }
        if section.places.contains(where: { $0.items.contains(where: \.isInUse) }) {
            let busy = CleanUpAmount(in: section.places, including: \.isInUse)
            return String(localized: "\(busy.text) in use")
        }
        let names = section.places.prefix(3).map(\.title).joined(separator: ", ")
        return section.places.count > 3 ? names + "…" : names
    }
}

extension CleanUpModel.PlaceSelection {
    var checkState: CheckState {
        switch self {
        case .none: .off
        case .some: .mixed
        case .all: .on
        }
    }
}
