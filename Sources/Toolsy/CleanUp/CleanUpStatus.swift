import SwiftUI

/// The two readings use the same files as the scale. A file in use is still listed, but cannot add to either amount.
struct CleanUpBreakdown {
    struct Part: Equatable {
        var available: Int64 = 0
        var selected: Int64 = 0
    }

    let parts: [Part]
    let available: CleanUpAmount
    let selected: CleanUpAmount
    let selectedBytes: Int64

    init(_ sections: [CleanUpSection], selection: Set<CleanUpItem.ID>) {
        var partial = false, selectedPartial = false
        parts = sections.map { section in
            var part = Part()
            for place in section.places {
                for item in place.items where !item.isInUse {
                    part.available += item.size
                    partial = partial || item.isAtLeast
                    if selection.contains(item.id) {
                        part.selected += item.size
                        selectedPartial = selectedPartial || item.isAtLeast
                    }
                }
            }
            return part
        }.filter { $0.available > 0 }
        selectedBytes = parts.reduce(0) { $0 + $1.selected }
        selected = CleanUpAmount(selectedBytes, isAtLeast: selectedPartial)
        available = CleanUpAmount(parts.reduce(0) { $0 + $1.available }, isAtLeast: partial)
    }
}

/// How much would go, out of everything the scan found. A scan in progress reports only what it knows so far.
struct CleanUpSummary: View {
    @Environment(CleanUpModel.self) private var model
    @Environment(PanelState.self) private var panel

    var body: some View {
        let sizes = CleanUpBreakdown(model.sections, selection: model.selection)
        VStack(alignment: .leading, spacing: 9) {
            if let progress {
                CleanUpReading(amount: sizes.available, label: String(localized: "Found so far"))
                CleanUpProgress(fraction: progress.fraction, label: String(localized: "Scan progress"),
                                activity: model.wasStopped ? String(localized: "Stopping…") : progress.place ?? String(localized: "Scanning…"))
            } else {
                CleanUpReading(amount: sizes.selected, label: String(localized: "Selected for cleanup"), total: sizes.available)
                if sizes.parts.isEmpty {
                    CleanUpNoteLines(notes: [String(localized: "What a program is using can’t be removed. Quit it and scan again.")])
                } else {
                    CleanUpShares(parts: sizes.parts)
                }
                if !model.isSimulated {
                    CleanUpFreeSpace(selected: model.isOnStartupDisk ? sizes.selectedBytes : 0)
                }
                CleanUpNoteLines(notes: CleanUpNotes.about(isIncomplete: model.isIncomplete,
                                                           hasUnreadableParts: model.sections.contains { $0.places.contains(where: \.isAtLeast) },
                                                           scanned: panel.isVisible ? model.scanned : nil))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .debugAnchor("cleanup-status")
    }

    private var progress: CleanUpScanProgress? {
        switch model.phase {
        case .idle: CleanUpScanProgress()
        case .scanning(let progress): progress
        default: nil
        }
    }
}

/// The unit and the lesser of two figures share the large figure's baseline.
private struct CleanUpReading: View {
    let amount: CleanUpAmount
    let label: String
    var total: CleanUpAmount?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(label)
                .font(.tileTitle)
                .foregroundStyle(.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Readout(text: amount.text, size: 60)
                    .accessibilityLabel(amount.spoken)
                if let total {
                    Text("of \(total.text)")
                        .font(.system(size: 15, weight: .medium).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .fixedSize()
                        .accessibilityLabel(String(localized: "of \(total.spoken)"))
                }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

/// Disk space changes independently of a scan. The estimate cannot account for snapshots or concurrent writes.
private struct CleanUpFreeSpace: View {
    let selected: Int64
    @Environment(SystemMonitor.self) private var monitor

    var body: some View {
        Text(monitor.storage.map(line) ?? " ")
            .font(.system(size: 12).monospacedDigit())
            .foregroundStyle(.secondary)
            .tickingValue()
            .onAppear { monitor.startShowing([.storage]) }
            .onDisappear { monitor.stopShowing([.storage]) }
    }

    private func line(_ disk: StorageReading) -> String {
        let free = Format.storage(disk.available)
        let after = Format.storage(disk.available + min(selected, disk.used))
        guard free != after else { return String(localized: "\(free) free") }
        return String(localized: "\(free) free, about \(after) after cleanup")
    }
}

extension CleanUpSection.Kind {
    var symbol: String {
        switch self {
        case .xcode: "hammer.fill"
        case .packages: "shippingbox.fill"
        case .models: "cube.fill"
        case .apps: "square.grid.2x2.fill"
        case .logs: "doc.text.fill"
        }
    }

    /// As scripts call it.
    var name: String { "\(self)" }
}

/// Kinds keep their places on the scale while the user chooses. The unselected part of each is short and faint.
private struct CleanUpShares: View {
    let parts: [CleanUpBreakdown.Part]
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        Canvas { context, size in
            let total = parts.reduce(0) { $0 + $1.available }
            guard total > 0, size.width > 0 else { return }
            let marks = InstrumentRuler.marks
            let pitch = max(0, size.width - 2 - CGFloat(parts.count - 1) * 4) / CGFloat(marks - 1)
            var start = 0, bytes: Int64 = 0
            for (index, part) in parts.enumerated() {
                bytes += part.available
                // Even a small group keeps one tick when the others are much larger.
                let boundary = Int((Double(bytes) * Double(marks) / Double(total)).rounded())
                let remaining = parts.count - index - 1
                let end = min(max(start + 1, boundary), marks - remaining)
                let amount = Double(end - start) * Double(part.selected) / Double(part.available)
                let limit = part.selected < part.available ? end - start - 1 : end - start
                let chosen = part.selected == 0 ? 0 : max(1, min(limit, Int(amount.rounded())))
                var lit = Path(), rest = Path()
                for tick in start..<end {
                    let x = 1 + CGFloat(tick) * pitch + CGFloat(index) * 4
                    let height: CGFloat = tick % 10 == 0 ? 12 : tick % 5 == 0 ? 8 : 5
                    if tick < start + chosen {
                        lit.move(to: CGPoint(x: x, y: size.height))
                        lit.addLine(to: CGPoint(x: x, y: 12 - height))
                    } else {
                        rest.move(to: CGPoint(x: x, y: size.height))
                        rest.addLine(to: CGPoint(x: x, y: size.height - height))
                    }
                }
                let strength = index.isMultiple(of: 2) ? 1.0 : contrast == .increased ? 0.75 : 0.58
                context.stroke(lit, with: .color(.ink.opacity(strength)), lineWidth: 1.75)
                context.stroke(rest, with: .color(.ink.opacity(contrast == .increased ? 0.46 : 0.24)), lineWidth: 1.5)
                start = end
            }
        }
        .frame(height: 30)
        .accessibilityHidden(true)
    }
}

/// A custom selection matches none of these commands.
struct CleanUpChoices: View {
    let isEnabled: Bool
    var workspace: CleanUpResults?
    @Environment(CleanUpModel.self) private var model

    var body: some View {
        let scope = workspace.flatMap { $0.isFiltered ? $0 : nil }
        let current: CleanUpModel.Choice? = if !isEnabled {
            nil
        } else if let scope {
            scope.choice(in: model)
        } else {
            model.choice
        }
        HStack(spacing: 20) {
            ForEach(CleanUpModel.Choice.allCases, id: \.self) { choice in
                Button {
                    if let scope { scope.choose(choice, in: model) } else { model.choose(choice) }
                } label: {
                    Text(Self.label(choice))
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(choice == current ? .primary : .secondary)
                        .lineLimit(1)
                        .frame(height: 22)
                        .contentShape(.rect)
                }
                .buttonStyle(RowButtonStyle())
                .accessibilityAddTraits(choice == current ? .isSelected : [])
                .debugAnchor("cleanup-choose:\(choice)")
            }
        }
        .disabled(!isEnabled)
        .help(String(localized: "Recommended includes files apps can recreate or no longer need."))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(String(localized: "Choose"))
    }

    private static func label(_ choice: CleanUpModel.Choice) -> String {
        switch choice {
        case .recommended: String(localized: "Recommended")
        case .all: String(localized: "All")
        case .none: String(localized: "Clear selection")
        }
    }
}

/// The scan and removal have different units of work. The percentage always comes from the worker.
private struct CleanUpProgress: View {
    let fraction: Double
    let label: String
    let activity: String

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            GaugeFill(form: .scale, fraction: fraction, tint: .ink)
                .equatable()
                .frame(height: 30)
            HStack(spacing: 8) {
                Text(activity).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
                Text(Format.percent(fraction)).fixedSize()
            }
            .font(.system(size: 12).monospacedDigit())
            .foregroundStyle(.secondary)
            .tickingValue()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue("\(Format.percent(fraction)), \(activity)")
        .help(activity)
    }
}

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

struct CleanUpNothingFound: View {
    let wasStopped: Bool
    @Environment(CleanUpModel.self) private var model
    @Environment(SystemMonitor.self) private var monitor

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !model.isSimulated, let disk = monitor.storage {
                CleanUpReading(amount: CleanUpAmount(disk.available), label: String(localized: "Free on the disk"))
            }
            Text(wasStopped ? String(localized: "The scan was stopped") : String(localized: "Nothing to remove"))
                .font(.system(size: 17, weight: .semibold))
            if wasStopped {
                Text("Until then it had found nothing.")
                    .font(.rowLabel)
                    .foregroundStyle(.secondary)
            } else {
                CleanUpNoteLines(notes: CleanUpNotes.about(isIncomplete: model.isIncomplete, hasUnreadableParts: false,
                                                           scanned: model.scanned))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(Metrics.gridTilePadding)
        .onAppear { if !model.isSimulated { monitor.startShowing([.storage]) } }
        .onDisappear { if !model.isSimulated { monitor.stopShowing([.storage]) } }
        .debugAnchor("cleanup-status")
    }
}

/// A removal under way. It goes on without the page; stopping it lets the current item finish.
struct CleanUpRemovalStatus: View {
    var isWorkspace = false
    @Environment(CleanUpModel.self) private var model
    /// Its last state, kept for the moment the view takes to fade out when the removal is over.
    @State private var progress = CleanUpRemovalProgress(total: 0)

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            // Without the total: the percentage goes by what has had its turn, and not all of that comes free.
            CleanUpReading(amount: CleanUpAmount(progress.bytes), label: String(localized: "Removed"))
            CleanUpProgress(fraction: progress.fraction, label: String(localized: "Removal progress"),
                            activity: progress.item.map { String(localized: "Removing: \($0)") }
                                ?? String(localized: "Checking how much space is free now…"))
            Text(progress.isStopping && progress.item != nil ? String(localized: "It stops when this one is done.")
                                                             : String(localized: "You can close the panel, it goes on."))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(Metrics.gridTilePadding)
        .debugAnchor("cleanup-status")
        .onChange(of: model.phase, initial: true) { _, phase in
            guard case .removing(let current) = phase else { return }
            progress = current
        }
        GlassButton(progress.isStopping ? String(localized: "Stopping…") : String(localized: "Stop"),
                    fillsWidth: !isWorkspace, action: model.cancel)
            .keyboardShortcut(".", modifiers: .command)
            .disabled(progress.isStopping || progress.item == nil)
            .debugAnchor("cleanup-stop")
            .padding(.leading, isWorkspace ? Metrics.gridTilePadding : 0)
    }
}

/// What a removal has achieved, until the user has read it.
struct CleanUpResultStatus: View {
    @Environment(CleanUpModel.self) private var model
    @State private var showsSkipped = true
    let result: CleanUpResult
    var isWorkspace = false

    var body: some View {
        let outcome = CleanUpOutcome(result)
        VStack(alignment: .leading, spacing: 8) {
            if outcome.hasRemoved {
                CleanUpReading(amount: CleanUpAmount(result.removedBytes), label: String(localized: "Removed"))
            } else {
                Text(outcome.title)
                    .font(.pageTitle)
                    .accessibilityAddTraits(.isHeader)
            }
            ForEach(outcome.details, id: \.self) { detail in
                Text(detail)
                    .font(.rowLabel)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if outcome.hasRemoved, result.gained != nil {
                // The estimate uses Finder's available capacity. The removal measures blocks actually free on the volume.
                Text("Finder also counts space macOS can free on demand.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(Metrics.gridTilePadding)
        .debugAnchor("cleanup-status")
        if let title = outcome.skippedTitle {
            SectionGroup(title, isExpanded: $showsSkipped) {
                ForEach(outcome.skipped) { skipped in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(skipped.title)
                            .font(.rowLabel)
                            .lineLimit(isWorkspace ? nil : 2)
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
