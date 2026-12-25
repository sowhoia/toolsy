import SwiftUI

/// A sentence whose amount stands out, wherever a translation puts it.
struct AmountHeadline: View {
    let sentence: String
    var amount: String?

    var body: some View {
        Text(styled)
            .font(.system(size: 13, weight: .medium))
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .tickingValue()
            // As tall as with an amount from the start.
            .frame(minHeight: 27)
            .accessibilityAddTraits(.isHeader)
    }

    private var styled: AttributedString {
        var text = AttributedString(sentence)
        guard let amount, let range = text.range(of: amount) else { return text }
        text.foregroundColor = .secondary
        text[range].foregroundColor = .primary
        text[range].font = .system(size: 22, weight: .semibold, design: .rounded).monospacedDigit()
        return text
    }
}

/// The top of the list: how far the scan is, then how much there is and how to read the list. As tall in both, so that
/// nothing moves when the scan ends.
struct CleanUpSummary: View {
    /// The user has stopped a scan on this page.
    let wasStopped: Bool
    @Environment(CleanUpModel.self) private var model
    @Environment(PanelState.self) private var panel

    var body: some View {
        let places = model.sections.flatMap(\.places)
        let bytes = places.flatMap(\.items).reduce(0) { $1.isInUse ? $0 : $0 + $1.size }
        let size = Format.storage(bytes)
        Tile {
            VStack(alignment: .leading, spacing: 6) {
                if let progress {
                    if bytes > 0 {
                        AmountHeadline(sentence: String(localized: "\(size) found so far"), amount: size)
                    } else {
                        AmountHeadline(sentence: String(localized: "Scanning…"))
                    }
                    ZStack(alignment: .topLeading) {
                        guide.hidden()
                        CleanUpScanStatus(fraction: progress.fraction,
                                          activity: wasStopped ? String(localized: "Stopping…") : progress.place)
                    }
                } else {
                    AmountHeadline(sentence: String(localized: "\(size) can be removed"), amount: size)
                    guide
                    // Written anew whenever the panel opens: the page may have waited behind it for days.
                    CleanUpNoteLines(notes: CleanUpNotes.about(isIncomplete: model.isIncomplete,
                                                               hasUnreadableParts: places.contains(where: \.isAtLeast),
                                                               scanned: panel.isVisible ? model.scanned : nil))
                }
            }
        }
        .debugAnchor("cleanup-status")
    }

    /// Nil when the scan is over.
    private var progress: CleanUpScanProgress? {
        switch model.phase {
        case .idle: CleanUpScanProgress()
        case .scanning(let progress): progress
        default: nil
        }
    }

    private var guide: some View {
        Text("Each line says what removing it costs. Toolsy ticks only what comes back by itself or nobody needs any more.")
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// How far a scan is, and what it is at.
private struct CleanUpScanStatus: View {
    let fraction: Double
    let activity: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            LevelBar(fraction: fraction)
                .padding(.top, 2)
            Text(activity ?? " ")
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .tickingValue()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(String(localized: "Scan progress"))
        .accessibilityValue([Format.percent(fraction), activity].compactMap(\.self).joined(separator: ", "))
    }
}

/// What has to be said about a result besides the result.
struct CleanUpNoteLines: View {
    let notes: [String]

    var body: some View {
        ForEach(notes, id: \.self) { note in
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Image(systemName: "info.circle")
                    .accessibilityHidden(true)
                Text(note)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }
}

/// In place of the list when there is nothing in it, with the free space: that is what the user came for.
struct CleanUpNothingFound: View {
    @Environment(CleanUpModel.self) private var model
    @Environment(SystemMonitor.self) private var monitor

    var body: some View {
        Tile {
            EmptyState(String(localized: "Nothing to remove"), symbol: "checkmark.circle", message: message)
        }
        .onAppear { monitor.startShowing([.storage]) }
        .onDisappear { monitor.stopShowing([.storage]) }
        .debugAnchor("cleanup-status")
    }

    private var message: String {
        let free = monitor.storage.map { String(localized: "Free on this Mac: \(Format.storage($0.available))") }
        let notes = CleanUpNotes.about(isIncomplete: model.isIncomplete, hasUnreadableParts: false, scanned: model.scanned)
        // The line is there from the start, so that the tile does not grow when the first reading arrives.
        return ([free ?? " "] + notes).joined(separator: "\n")
    }
}

/// A removal under way. It goes on without the page; stopping it lets the current item finish.
struct CleanUpRemovalStatus: View {
    @Environment(CleanUpModel.self) private var model
    /// Its last state, kept for the moment the view takes to fade out when the removal is over.
    @State private var progress = CleanUpRemovalProgress(total: 0)
    @State private var allBytes: Int64 = 0

    var body: some View {
        let removed = Format.storage(progress.bytes), all = Format.storage(allBytes)
        Group {
            Tile {
                VStack(alignment: .leading, spacing: 6) {
                    AmountHeadline(sentence: String(localized: "\(removed) of \(all) removed"), amount: removed)
                    LevelBar(fraction: progress.fraction)
                        .padding(.vertical, 2)
                        .accessibilityElement()
                        .accessibilityLabel(String(localized: "Removal progress"))
                        .accessibilityValue(Format.percent(progress.fraction))
                    Text(progress.item.map { String(localized: "Removing: \($0)") }
                         ?? String(localized: "Checking how much space is free now…"))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .tickingValue()
                    Text(progress.isStopping && progress.item != nil ? String(localized: "It stops when this one is done.")
                                                                     : String(localized: "You can close the panel, it goes on."))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            .debugAnchor("cleanup-status")
            GlassButton(progress.isStopping ? String(localized: "Stopping…") : String(localized: "Stop"),
                        isBusy: progress.isStopping, fillsWidth: true, action: model.cancel)
                .keyboardShortcut(".", modifiers: .command)
                .disabled(progress.item == nil)
                .debugAnchor("cleanup-stop")
        }
        .onChange(of: model.phase, initial: true) { _, phase in
            guard case .removing(let current) = phase else { return }
            progress = current
            allBytes = model.selectedBytes
        }
    }
}

/// What a removal has achieved, until the user has read it.
struct CleanUpResultStatus: View {
    @Environment(CleanUpModel.self) private var model
    @State private var showsSkipped = false
    let outcome: CleanUpOutcome

    var body: some View {
        Tile {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: outcome.hasRemoved ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(outcome.hasRemoved ? .green : .orange)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 6) {
                    AmountHeadline(sentence: outcome.title, amount: outcome.amount)
                    ForEach(outcome.details, id: \.self) { detail in
                        Text(detail)
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
        .debugAnchor("cleanup-status")
        if let title = outcome.skippedTitle {
            SectionGroup(title, isExpanded: $showsSkipped) {
                ForEach(outcome.skipped) { skipped in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(skipped.title)
                            .font(.rowLabel)
                            .lineLimit(2)
                            .truncationMode(.middle)
                        Text(skipped.reason)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityElement(children: .combine)
                }
            }
            .debugAnchor("cleanup-skipped")
        }
        GlassButton(String(localized: "Done"), kind: .prominent, fillsWidth: true, action: model.dismissResult)
            .keyboardShortcut(.defaultAction)
            .debugAnchor("cleanup-done")
    }
}
