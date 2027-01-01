import SwiftUI

/// The bar at each place shows its share of the group's size, including what is in use.
struct CleanUpWorkspaceSection: View {
    let section: CleanUpSection
    let isSearching: Bool
    let row: (CleanUpPlace) -> CleanUpPlaceRow

    var body: some View {
        let bytes = section.size
        let amount = CleanUpAmount(in: section.places)
        WorkspaceCard {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    SymbolImage(section.id.symbol, renderingMode: .monochrome)
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    Text(section.title)
                        .font(.system(size: 16, weight: .semibold))
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Text(amount.text)
                        .font(.system(size: 16, weight: .semibold).monospacedDigit())
                        .fixedSize()
                        .accessibilityLabel(amount.spoken)
                }
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isHeader)
                ForEach(section.places) { place in
                    Hairline()
                    CleanUpWorkspacePlace(row: row(place), total: bytes, isSearching: isSearching)
                        .equatable()
                }
                if section.places.contains(where: { !$0.users.isEmpty }) {
                    CleanUpNoteLines(notes: [String(localized: "What a program is using can’t be removed. Quit it and scan again.")])
                }
            }
        }
    }
}

private struct CleanUpWorkspacePlace: View, Equatable {
    let row: CleanUpPlaceRow
    let total: Int64
    let isSearching: Bool
    @Environment(CleanUpModel.self) private var model

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.row == rhs.row && lhs.total == rhs.total && lhs.isSearching == rhs.isSearching
    }

    private var place: CleanUpPlace { row.place }

    var body: some View {
        let hasDetails = place.unfolds || isSearching && place.items.first?.detail != nil
        VStack(alignment: .leading, spacing: CleanUpItemRow.spacing) {
            if hasDetails {
                HStack(alignment: .firstTextBaseline, spacing: CheckMark.spacing) {
                    if place.isInUse {
                        lock
                    } else {
                        CheckBox(place.title, hint: place.cost, state: row.selection.checkState, set: row.actions.choosePlace)
                            .besideRowLabel()
                            .debugAnchor("cleanup-check:\(place.id)")
                    }
                    disclosure
                }
            } else {
                row
            }
            if total > place.size {
                LevelBar(fraction: Double(place.size) / Double(total), tint: .ink.opacity(0.65), height: 3)
                    .padding(.leading, CheckMark.size + CheckMark.spacing)
                    .accessibilityHidden(true)
            }
            if hasDetails && (isSearching || row.isUnfolded) {
                contents
                    .padding(.leading, CheckMark.size + CheckMark.spacing)
                    .transition(.opacity)
            }
        }
    }

    @ViewBuilder private var disclosure: some View {
        let amount = CleanUpAmount(place.size, isAtLeast: place.isAtLeast)
        let title = String(localized: "\(place.title) (\(place.items.count))")
        let captions = place.isInUse ? [CleanUpItem.inUse(by: place.users)] : [place.cost, place.partInUse].compactMap(\.self)
        if isSearching {
            label(title, amount: amount, captions: captions)
                .accessibilityElement(children: .combine)
                .debugAnchor("cleanup-place:\(place.id)")
        } else {
            Button(action: row.actions.unfold) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(row.isUnfolded ? 90 : 0))
                    label(title, amount: amount, captions: captions)
                }
                .contentShape(.rect)
            }
            .buttonStyle(RowButtonStyle())
            .accessibilityLabel(title + ", " + amount.spoken)
            .accessibilityValue(row.isUnfolded ? String(localized: "Expanded") : String(localized: "Collapsed"))
            .accessibilityHint(captions.joined(separator: " "))
            .debugAnchor("cleanup-place:\(place.id)")
        }
    }

    private var contents: some View {
        let items = isSearching ? place.items : row.items.map(\.item)
        return LazyVStack(alignment: .leading, spacing: CleanUpItemRow.spacing) {
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    itemRow(isSearching ? match(item) : row.items[index])
                        .debugAnchor("cleanup-item:\(place.id)/\(index)")
                    Button { row.actions.showInFinder(item) } label: {
                        Image(systemName: "magnifyingglass.circle.fill")
                            .font(.system(size: 15))
                            .foregroundStyle(.secondary)
                            .frame(width: 24, height: 24)
                            .contentShape(.rect)
                    }
                    .buttonStyle(RowButtonStyle())
                    .help(String(localized: "Show “\(item.title)” in Finder"))
                    .accessibilityLabel(String(localized: "Show “\(item.title)” in Finder"))
                }
            }
            if items.count < place.items.count {
                Button(String(localized: "Show All (\(place.items.count))"), action: row.actions.showAll)
                    .buttonStyle(RowButtonStyle())
                    .fontWeight(.medium)
                    .debugAnchor("cleanup-show-all:\(place.id)")
            }
        }
    }

    /// A broad query can match hundreds of apps. Only the rows in view need their icons and formatted dates.
    private func match(_ item: CleanUpItem) -> CleanUpItemRow {
        CleanUpItemRow(item: item, captions: item.captions(cost: place.cost, showsDetail: true),
                       icon: model.icon(of: item), isChosen: model.isSelected(item), actions: row.actions)
    }

    private func itemRow(_ itemRow: CleanUpItemRow) -> some View {
        let item = itemRow.item
        let amount = CleanUpAmount(item.size, isAtLeast: item.isAtLeast)
        let title = item.title + ", " + amount.spoken
        let hint = itemRow.captions.joined(separator: " ")
        let text = label(item.title, amount: amount, captions: itemRow.captions, icon: itemRow.icon)
        return Group {
            if item.isInUse {
                HStack(alignment: .firstTextBaseline, spacing: CheckMark.spacing) {
                    lock
                    text
                }
                .accessibilityElement(children: .combine)
            } else {
                CheckRow(title, hint: hint, isOn: itemRow.isChosen, set: { row.actions.chooseItem(item, $0) }) { text }
            }
        }
        .contextMenu {
            Button(String(localized: "Show in Finder")) { row.actions.showInFinder(item) }
        }
        .help([item.detail, "~/" + item.id.path.text].compactMap(\.self).joined(separator: "\n"))
    }

    private func label(_ title: String, amount: CleanUpAmount, captions: [String], icon: NSImage? = nil) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            if let icon {
                Image(nsImage: icon)
                    .resizable()
                    .frame(width: CheckMark.size, height: CheckMark.size)
                    .besideRowLabel()
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.rowLabel)
                ForEach(captions, id: \.self) { caption in
                    Text(caption)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .multilineTextAlignment(.leading)
            Spacer(minLength: 0)
            Text(amount.text)
                .font(.rowValue)
                .fixedSize()
                .accessibilityLabel(amount.spoken)
        }
    }

    private var lock: some View {
        Image(systemName: "lock.fill")
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
            .frame(width: CheckMark.size, height: CheckMark.size)
            .besideRowLabel()
            .accessibilityHidden(true)
    }
}
