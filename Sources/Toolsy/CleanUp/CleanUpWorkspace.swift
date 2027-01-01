import SwiftUI

struct CleanUpWorkspaceBrowser: View {
    @Environment(CleanUpModel.self) private var model
    @State private var group: CleanUpSection.Kind?
    @State private var query = ""

    var body: some View {
        let results = CleanUpResults(model.sections, query: query, group: group)
        GeometryReader { geometry in
            let sidebar = min(368, max(288, (geometry.size.width * 0.34).rounded()))
            VStack(spacing: 16) {
                HStack(spacing: 32) {
                    CleanUpSummary()
                    CleanUpWorkspaceSelection(results: results) {
                        query = ""
                        group = nil
                    }
                    .frame(width: max(310, geometry.size.width * 0.42), alignment: .trailing)
                }
                .padding(.leading, Metrics.gridTilePadding)
                .fixedSize(horizontal: false, vertical: true)
                // The places remain the primary scroll view, including when the sidebar needs to scroll too.
                VStack(spacing: 12) {
                    HStack(spacing: 12) {
                        ProgramSearchField(query: $query)
                            .frame(maxWidth: 360)
                            .debugAnchor("cleanup-search")
                        Spacer(minLength: 0)
                        Text("Showing \(results.count) of \(Int(results.total))")
                            .font(.rowValue)
                            .foregroundStyle(.secondary)
                            .fixedSize()
                            .debugAnchor("cleanup-count")
                    }
                    CleanUpList(presentation: .workspace(results))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .overlay {
                            if results.visible.isEmpty {
                                noMatches(in: results)
                            }
                        }
                }
                .padding(.leading, sidebar + 16)
                .overlay(alignment: .leading) {
                    ScrollView {
                        CleanUpWorkspaceGroups(group: $group, results: results)
                    }
                    .frame(width: sidebar)
                    .debugAnchor("cleanup-sidebar")
                }
            }
        }
        .frame(maxWidth: 1200)
    }

    private func noMatches(in results: CleanUpResults) -> some View {
        let elsewhere = results.groups.contains { !$0.places.isEmpty }
        let action = elsewhere ? String(localized: "Search All Groups") : String(localized: "Clear the search")
        return VStack(spacing: 0) {
            EmptyState(String(localized: "Nothing found"), symbol: "magnifyingglass",
                       message: elsewhere ? String(localized: "Other groups have matches.") : nil)
            GlassButton(action) {
                if elsewhere { group = nil } else { query = "" }
            }
            .debugAnchor(elsewhere ? "cleanup-search-all-groups" : "cleanup-search-clear")
        }
        .debugAnchor("cleanup-no-matches")
    }
}

/// Keep the scope of removal visible even when search narrows the list below.
private struct CleanUpWorkspaceSelection: View {
    let results: CleanUpResults
    let showAll: () -> Void
    @Environment(CleanUpModel.self) private var model

    var body: some View {
        let count = model.selectedCount
        let hidden = results.hiddenSelection(in: model)
        VStack(alignment: .trailing, spacing: 10) {
            HStack(spacing: 10) {
                CleanUpScanButton(showsTitle: true)
                CleanUpButton(isWorkspace: true)
                    .disabled(!hidden.isEmpty)
            }
            if hidden.isEmpty {
                Text("Selected items: \(count)")
                    .font(.rowValue)
                Text("Files are deleted permanently without going to the Trash.")
                    .foregroundStyle(.secondary)
            } else {
                Text("\(count) selected, \(hidden.count) hidden by filters")
                    .font(.rowValue)
                    .debugAnchor("cleanup-hidden")
                HStack(spacing: 20) {
                    Button(String(localized: "Show All"), action: showAll)
                        .debugAnchor("cleanup-clear-filters")
                    Button(String(localized: "Deselect Hidden")) { results.deselectHidden(in: model) }
                        .disabled(model.phase != .ready)
                        .debugAnchor("cleanup-deselect-hidden")
                }
                .buttonStyle(RowButtonStyle())
                .fontWeight(.medium)
            }
        }
        .font(.system(size: 12))
        .multilineTextAlignment(.trailing)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// A group button keeps the query. A checkbox changes only the matches in a group currently on screen.
private struct CleanUpWorkspaceGroups: View {
    @Binding var group: CleanUpSection.Kind?
    let results: CleanUpResults
    @Environment(CleanUpModel.self) private var model

    var body: some View {
        let places = results.visible.flatMap(\.places)
        WorkspaceCard {
            VStack(alignment: .leading, spacing: 14) {
                CleanUpChoices(isEnabled: model.phase == .ready && !places.allSatisfy(\.isInUse), workspace: results)
                if results.isFiltered {
                    Text("Select within shown results")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                Hairline()
                Button { group = nil } label: {
                    HStack {
                        Text("All groups")
                        Spacer(minLength: 4)
                        let amount = CleanUpAmount(in: results.groups.flatMap(\.places))
                        Text(amount.text)
                            .monospacedDigit()
                            .accessibilityLabel(amount.spoken)
                    }
                    .font(.system(size: 14, weight: .semibold))
                    .padding(.trailing, 22)
                    .frame(minHeight: Metrics.rowMinHeight)
                    .contentShape(.rect)
                }
                .buttonStyle(RowButtonStyle())
                .foregroundStyle(group == nil ? .primary : .secondary)
                .accessibilityAddTraits(group == nil ? .isSelected : [])
                .debugAnchor("cleanup-groups")
                ForEach(results.groups) { section in
                    CleanUpKindRow(section: section, isOpen: group == section.id, isWorkspace: true,
                                   canChoose: group == nil || group == section.id) {
                        group = section.id
                    }
                }
            }
        }
    }
}
