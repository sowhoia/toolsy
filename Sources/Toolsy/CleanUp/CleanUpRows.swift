import SwiftUI

/// What a click on a row of the list does.
struct CleanUpRowActions {
    var choosePlace: (_ isChosen: Bool) -> Void
    var chooseItem: (_ item: CleanUpItem, _ isChosen: Bool) -> Void
    var unfold: () -> Void
    var showAll: () -> Void
    var showInFinder: (CleanUpItem) -> Void
}

/// A place in the list: a check box, what it is, what removing it costs and its size. One with several items unfolds to
/// them; one that is a single thing is chosen by a click anywhere on it.
struct CleanUpPlaceRow: View, Equatable {
    let place: CleanUpPlace
    let selection: CleanUpModel.PlaceSelection
    /// The items on screen; none while the place is folded.
    let items: [CleanUpItemRow]
    let isUnfolded: Bool
    let actions: CleanUpRowActions

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.place == rhs.place && lhs.selection == rhs.selection && lhs.items == rhs.items && lhs.isUnfolded == rhs.isUnfolded
    }

    var body: some View {
        if place.unfolds {
            VStack(alignment: .leading, spacing: CleanUpItemRow.spacing) {
                HStack(alignment: .firstTextBaseline, spacing: CheckMark.spacing) {
                    if place.isInUse {
                        InUseMark()
                    } else {
                        CheckBox(place.title, hint: place.cost, state: state, set: actions.choosePlace)
                            .debugAnchor("cleanup-check:\(place.id)")
                            .besideRowLabel()
                    }
                    title
                }
                if isUnfolded {
                    unfolded
                        .padding(.leading, CheckMark.size + CheckMark.spacing)
                        .transition(.opacity)
                }
            }
        } else if let item = place.items.first {
            CleanUpItemRow(item: item, captions: [item.isInUse ? CleanUpItem.inUse(by: item.users) : place.cost],
                           isChosen: selection == .all, actions: actions)
                .debugAnchor("cleanup-place:\(place.id)")
        }
    }

    private var state: CheckState {
        switch selection {
        case .none: .off
        case .some: .mixed
        case .all: .on
        }
    }

    private var title: some View {
        let amount = CleanUpAmount(place.size, isAtLeast: place.isAtLeast)
        let captions = place.isInUse ? [CleanUpItem.inUse(by: place.users)] : [place.cost, place.partInUse].compactMap(\.self)
        return Button(action: actions.unfold) {
            CleanUpRowText(title: place.title, amount: amount.text, captions: captions, isUnfolded: isUnfolded)
        }
        .buttonStyle(RowButtonStyle())
        .debugAnchor("cleanup-place:\(place.id)")
        .accessibilityLabel(place.title + ", " + amount.spoken)
        .accessibilityValue(isUnfolded ? String(localized: "Expanded") : String(localized: "Collapsed"))
        .accessibilityHint(captions.joined(separator: " "))
    }

    private var unfolded: some View {
        VStack(alignment: .leading, spacing: CleanUpItemRow.spacing) {
            ForEach(Array(items.enumerated()), id: \.element.item.id) { index, row in
                row.equatable()
                    .debugAnchor("cleanup-item:\(place.id)/\(index)")
            }
            if items.count < place.items.count {
                Button(action: actions.showAll) {
                    Text("Show All (\(place.items.count))")
                        .font(.rowLabel)
                        .foregroundStyle(Color.accentColor)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(.rect)
                }
                .buttonStyle(RowButtonStyle())
                .debugAnchor("cleanup-show-all:\(place.id)")
            }
        }
    }
}

/// One thing that can be removed: a project, an app's cache, a place that is not divided. A click anywhere on it chooses it.
/// While a program uses it, it says so and has nothing to click.
struct CleanUpItemRow: View, Equatable {
    let item: CleanUpItem
    let captions: [String]
    /// Of the app it belongs to.
    var icon: NSImage?
    let isChosen: Bool
    /// Nobody can say what it is, so the user is to have a look: with a button for it, not only in the context menu.
    var offersFinder = false
    let actions: CleanUpRowActions

    /// Between rows, so that their highlights do not touch.
    static let spacing: CGFloat = 12

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.item == rhs.item && lhs.captions == rhs.captions && lhs.icon === rhs.icon && lhs.isChosen == rhs.isChosen
            && lhs.offersFinder == rhs.offersFinder
    }

    var body: some View {
        row
            .overlay(alignment: .bottomTrailing) {
                if offersFinder {
                    FinderButton(title: item.title) { actions.showInFinder(item) }
                        // Its symbol stands in the corner of the row, in line with the size and the last caption.
                        .padding([.bottom, .trailing], -FinderButton.reach)
                }
            }
            .contextMenu {
                Button(String(localized: "Show in Finder")) { actions.showInFinder(item) }
            }
            .help(place)
    }

    /// Where it is, exactly; for a project's build products, where the project is as well.
    private var place: String {
        [item.detail, "~/" + item.id.path.text].compactMap(\.self).joined(separator: "\n")
    }

    @ViewBuilder
    private var row: some View {
        let amount = CleanUpAmount(item.size, isAtLeast: item.isAtLeast)
        if item.isInUse {
            HStack(alignment: .firstTextBaseline, spacing: CheckMark.spacing) {
                InUseMark()
                text(amount)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(item.title + ", " + amount.spoken)
            .accessibilityValue(captions.joined(separator: " "))
            .accessibilityAction(named: Text("Show in Finder")) { actions.showInFinder(item) }
        } else {
            CheckRow(item.title + ", " + amount.spoken, hint: captions.joined(separator: " "), isOn: isChosen) {
                actions.chooseItem(item, $0)
            } content: {
                text(amount)
            }
            .accessibilityAction(named: Text("Show in Finder")) { actions.showInFinder(item) }
        }
    }

    private func text(_ amount: CleanUpAmount) -> some View {
        CleanUpRowText(title: item.title, amount: amount.text, captions: captions, icon: icon,
                       captionInset: offersFinder ? FinderButton.size : 0)
    }
}

/// What a row says: title and size on the first line, the rest of what there is to know below.
private struct CleanUpRowText: View {
    let title: String
    let amount: String
    let captions: [String]
    var icon: NSImage?
    /// Nil for a row that does not unfold.
    var isUnfolded: Bool?
    /// Room the lines below the title leave at their end.
    var captionInset: CGFloat = 0

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            if let icon {
                Image(nsImage: icon)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: CheckMark.size, height: CheckMark.size)
                    .besideRowLabel()
            }
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(title)
                        .font(.rowLabel)
                        .lineLimit(2)
                        .truncationMode(.middle)
                    if let isUnfolded {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.tertiary)
                            .rotationEffect(.degrees(isUnfolded ? 90 : 0))
                    }
                    Spacer(minLength: 8)
                    Text(amount)
                        .font(.rowValue)
                        .foregroundStyle(.secondary)
                        .fixedSize()
                }
                ForEach(captions, id: \.self) { caption in
                    Text(caption)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.trailing, captionInset)
                }
            }
        }
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(.rect)
    }
}

/// Stands where the check box would be, for something a program is using.
private struct InUseMark: View {
    var body: some View {
        Image(systemName: "lock.fill")
            .font(.system(size: 11))
            .foregroundStyle(.tertiary)
            .frame(width: CheckMark.size, height: CheckMark.size)
            .besideRowLabel()
            .accessibilityHidden(true)
    }
}

/// Small and quiet, at the end of the row, as the one in Safari's list of downloads.
private struct FinderButton: View {
    let title: String
    let action: () -> Void
    @State private var isHovered = false

    static let size: CGFloat = 20
    /// How far around its symbol a click counts.
    static let reach = (size - symbolSize) / 2
    private static let symbolSize: CGFloat = 13

    var body: some View {
        Button(action: action) {
            Image(systemName: "magnifyingglass.circle.fill")
                .font(.system(size: Self.symbolSize))
                .frame(width: Self.size, height: Self.size)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .foregroundStyle(isHovered ? .secondary : .tertiary)
        .onHover { isHovered = $0 }
        .animation(Motion.fade, value: isHovered)
        .help(String(localized: "Show “\(title)” in Finder"))
        .accessibilityLabel(String(localized: "Show “\(title)” in Finder"))
    }
}
