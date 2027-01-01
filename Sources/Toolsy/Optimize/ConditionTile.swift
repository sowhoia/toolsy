import SwiftUI

/// How the Mac is doing: in words, on the scale everything is read off, and in a column for each needle that leads to its
/// details; and the button that frees memory.
/// Each part observes only what it shows, so that the readings of every second renew a needle and not the rest.
struct ConditionTiles: View {
    @Environment(MacConditionModel.self) private var model
    @Environment(PanelState.self) private var panel

    var body: some View {
        VStack(spacing: Metrics.tileSpacing) {
            Tile {
                VStack(alignment: .leading, spacing: 14) {
                    ConditionHeadline(model: model)
                    ConditionScale()
                    HStack(spacing: 0) {
                        ConditionColumn(action: { panel.push(.processes(by: .cpu)) }) { ProcessorReading(model: model) }
                            .debugAnchor("condition:cpu")
                        ConditionDivider()
                        ConditionColumn(action: { panel.push(.processes(by: .memory)) }) { MemoryShareReading() }
                            .debugAnchor("condition:memory")
                        ConditionDivider()
                        ConditionColumn(action: { panel.push(.cleanUp) }) { StorageShareReading() }
                            .debugAnchor("condition:storage")
                    }
                    // The columns light up under the pointer with a margin of their own, on the edges of the text above.
                    .padding(.horizontal, -ConditionColumn<EmptyView>.margin)
                    .padding(.bottom, -4)
                }
            }
            Tile(padding: Metrics.gridTilePadding) {
                VStack(spacing: 8) {
                    if panel.isExpanded {
                        MemoryFactsGrid()
                            .padding(.bottom, 6)
                    }
                    MemoryRemedy()
                    MemoryReport()
                }
            }
        }
        .background { ConditionObserver(model: model) }
        .debugAnchor("condition")
    }
}

/// How the Mac is doing, at the top of the panel: said in large type on the glass itself, over the scale that shows why. It
/// leads to the page with the rest.
struct ConditionStrip: View {
    @Environment(MacConditionModel.self) private var model
    @Environment(SystemMonitor.self) private var system
    @Environment(PanelState.self) private var panel
    @State private var isHovered = false

    /// What the condition goes by.
    private static let metrics: Set<SystemMetric> = [.cpu, .memory, .storage]

    var body: some View {
        Button { panel.push(.optimize) } label: {
            VStack(alignment: .leading, spacing: 12) {
                ConditionHeadline(model: model, isLarge: true)
                ConditionScale()
            }
            .padding(.horizontal, Metrics.gridTilePadding)
            .padding(.vertical, 6)
            .background {
                RoundedRectangle(cornerRadius: Metrics.tileRadius, style: .continuous)
                    .fill(Color.primary.opacity(isHovered ? 0.05 : 0))
            }
            .contentShape(.rect(cornerRadius: Metrics.tileRadius))
        }
        .buttonStyle(.plain)
        .contentShape(.focusEffect, .rect(cornerRadius: Metrics.tileRadius))
        .onHover { isHovered = $0 }
        .animation(Motion.fade, value: isHovered)
        .background { ConditionObserver(model: model) }
        .onAppear { system.startShowing(Self.metrics) }
        .onDisappear { system.stopShowing(Self.metrics) }
        .debugAnchor("condition-strip")
    }
}

/// The headline and its sentence. They have the same height whatever they say, so that nothing below moves with them.
struct ConditionHeadline: View {
    let model: MacConditionModel
    /// On the glass at the top of the panel instead of in a tile.
    var isLarge = false

    var body: some View {
        let condition = model.condition
        let headline = condition?.headline ?? String(localized: "Looking at the Mac…")
        VStack(alignment: .leading, spacing: isLarge ? 6 : 4) {
            // What fits on one line is set as large as the line allows; the rest takes two.
            ViewThatFits(in: .horizontal) {
                if isLarge { line(headline, size: 36).fixedSize() }
                line(headline, size: isLarge ? 30 : 24).fixedSize()
                line(headline, size: isLarge ? 24 : 20)
                    .lineLimit(2)
                    .minimumScaleFactor(0.8)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(condition?.sentence ?? "")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .tickingValue()
        }
        .multilineTextAlignment(.leading)
        // On the glass the room of a missing line is shared by both sides; in a tile it is under the texts.
        .frame(maxWidth: .infinity, minHeight: isLarge ? 96 : 82, maxHeight: isLarge ? 96 : 82, alignment: isLarge ? .leading : .topLeading)
        .accessibilityElement(children: .combine)
        .debugAnchor("condition-headline")
    }

    private func line(_ text: String, size: CGFloat) -> some View {
        Text(text)
            .font(.system(size: size, weight: .bold))
            .tracking(-size * 0.018)
            .lineSpacing(-2)
    }
}

/// The scale with a needle for each thing of the Mac that can run out.
struct ConditionScale: View {
    @Environment(SystemMonitor.self) private var system

    var body: some View {
        let needles = [
            needle(String(localized: "CPU"), system.cpu?.total, cpuTint(system.cpu)),
            needle(String(localized: "Memory"), system.memory.map { Double($0.used) / Double(max($0.total, 1)) }, memoryTint(system.memory?.pressure)),
            needle(String(localized: "Disk"), system.storage.map { Double($0.used) / Double(max($0.total, 1)) }, storageTint(system.storage)),
        ]
        InstrumentScale(needles: needles)
            .equatable()
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(needles.map { "\($0.name) \($0.fraction.map(Format.percent) ?? "—")" }.joined(separator: ", "))
    }

    /// In whole percents: anything finer would move a needle for a change nobody can see.
    private func needle(_ name: String, _ share: Double?, _ tint: Color) -> InstrumentScale.Needle {
        InstrumentScale.Needle(name: name, fraction: share.map { ($0 * 100).rounded() / 100 }, tint: tint)
    }
}

/// Takes every reading of the Mac to the model, in a view of its own without a size, so that nothing else follows them all.
struct ConditionObserver: View {
    let model: MacConditionModel
    @Environment(SystemMonitor.self) private var system
    @Environment(MemoryOptimizer.self) private var optimizer

    /// Changes with every reading, even when the CPU remains at full load.
    private struct Tick: Equatable {
        var cpu: SampleHistory
        var memory: MemoryReading?
        var storage: StorageReading?
        var thermalState: ProcessInfo.ThermalState
    }

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onChange(of: Tick(cpu: system.cpuHistory, memory: system.memory, storage: system.storage,
                               thermalState: system.thermalState), initial: true) {
                model.update(from: system, isReclaimingMemory: optimizer.isReclaiming)
            }
    }
}

/// Stands out only when it is memory that is wrong: the page does not press a remedy for something else.
private struct MemoryRemedy: View {
    @Environment(MacConditionModel.self) private var model

    var body: some View {
        let isTheTrouble = if case .memoryShort = model.condition { true } else { false }
        MemoryOptimizeButton(isProminent: isTheTrouble)
    }
}

// MARK: What each needle says

private struct ProcessorReading: View {
    let model: MacConditionModel
    @Environment(SystemMonitor.self) private var system

    var body: some View {
        ConditionReading(title: String(localized: "Processor"), share: system.cpu?.total, tint: cpuTint(system.cpu),
                         line: model.waiting.map(MacCondition.queue) ?? "—")
    }
}

private struct MemoryShareReading: View {
    @Environment(SystemMonitor.self) private var system

    var body: some View {
        let memory = system.memory
        ConditionReading(title: String(localized: "Memory"), share: memory.map { Double($0.used) / Double(max($0.total, 1)) },
                         tint: memoryTint(memory?.pressure), line: line(memory?.pressure))
    }

    private func line(_ pressure: MemoryPressure?) -> String {
        switch pressure {
        case nil: "—"
        case .normal: String(localized: "Pressure normal")
        case .warning: String(localized: "Pressure elevated")
        case .critical: String(localized: "Pressure critical")
        }
    }
}

private struct StorageShareReading: View {
    @Environment(SystemMonitor.self) private var system

    var body: some View {
        let disk = system.storage
        ConditionReading(title: String(localized: "Startup disk"),
                         share: disk.map { Double($0.used) / Double(max($0.total, 1)) }, tint: storageTint(disk),
                         line: disk.map { String(localized: "\(Format.storage($0.available)) free") } ?? "—")
    }
}

/// One of the columns under the scale, a button.
private struct ConditionColumn<Content: View>: View {
    let action: () -> Void
    @ViewBuilder let content: Content
    @State private var isHovered = false

    static var margin: CGFloat { 8 }

    var body: some View {
        Button(action: action) {
            content
                .padding(.horizontal, Self.margin)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background {
                    RoundedRectangle(cornerRadius: Metrics.cellRadius, style: .continuous)
                        .fill(Color.primary.opacity(isHovered ? 0.08 : 0))
                }
                .contentShape(.rect(cornerRadius: Metrics.cellRadius))
        }
        .buttonStyle(.plain)
        .contentShape(.focusEffect, .rect(cornerRadius: Metrics.cellRadius))
        .onHover { isHovered = $0 }
        .animation(Motion.fade, value: isHovered)
    }
}

private struct ConditionDivider: View {
    var body: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.1))
            .frame(width: 1)
            .padding(.vertical, 8)
    }
}

/// What the needle stands for, its percentage, and the line that tells whether that is much.
private struct ConditionReading: View {
    let title: String
    /// 0...1; nil until it has been read.
    let share: Double?
    let tint: Color
    let line: String

    var body: some View {
        let percent = share.map(Format.percent) ?? "—"
        VStack(alignment: .leading, spacing: 1) {
            FittedText(title, size: 12).foregroundStyle(.secondary)
            Readout(text: percent, tint: tint, size: 26)
                .frame(height: 32)
            FittedText(line, size: 11, weight: .regular)
                .foregroundStyle(.secondary)
                .tickingValue()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue("\(percent), \(line)")
    }
}

/// What freeing memory is doing or came to, observing only `MemoryOptimizer`.
struct MemoryReport: View {
    @Environment(MemoryOptimizer.self) private var optimizer

    var body: some View {
        let message = OptimizationMessage(optimizer.phase, total: ProcessInfo.processInfo.physicalMemory)
        MacReport(message: message, anchor: "memory", onDismiss: optimizer.dismissResult)
    }
}

/// The same measured result after asking for memory back and after quitting apps.
struct MacReport: View {
    let message: OptimizationMessage
    let anchor: String
    let onDismiss: () -> Void

    var body: some View {
        Group {
            if message.tone == .about {
                Text("Clears caches without closing apps.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .help(message.title)
                    .accessibilityLabel(message.title)
            } else {
                HStack(alignment: .top, spacing: 8) {
                    VStack(alignment: .leading, spacing: 4) {
                        if message.tone == .freed {
                            Readout(text: message.title, size: 26)
                        } else {
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                if message.tone == .failed {
                                    Image(systemName: "exclamationmark.octagon.fill")
                                        .foregroundStyle(StatusLevel.error.color)
                                } else if message.tone == .partial {
                                    Image(systemName: "exclamationmark.triangle.fill")
                                        .foregroundStyle(StatusLevel.warn.color)
                                }
                                Text(message.title)
                            }
                            .font(.rowLabel.weight(.semibold))
                        }
                        if let detail = message.detail {
                            Text(detail)
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .lineSpacing(2)
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(message.title)
                    .accessibilityValue(message.detail ?? "")
                    if message.isResult {
                        RowEndButton(label: String(localized: "Dismiss"), action: onDismiss)
                            .debugAnchor("\(anchor)-dismiss")
                    }
                }
            }
        }
        // A crossfade would print the result over the progress message.
        .animation(nil, value: message)
        .onChange(of: message) { _, message in
            if let announcement = message.announcement { VoiceOver.announce(announcement) }
        }
        .debugAnchor("\(anchor)-status")
    }
}
