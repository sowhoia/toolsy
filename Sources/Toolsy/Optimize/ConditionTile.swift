import SwiftUI

/// How the Mac is doing: in words, as three rings, and with the button that frees memory. Each part observes only what it
/// shows, so that the readings of every second renew a ring and not the tile.
struct ConditionTile: View {
    let model: MacConditionModel

    var body: some View {
        Tile {
            VStack(alignment: .leading, spacing: 14) {
                Headline(model: model)
                EqualColumns(spacing: 4) {
                    ProcessorRing(model: model)
                    MemoryRing()
                    StorageRing()
                }
                // The lines under the rings are long in some languages, and centred they can do with less of a margin.
                .padding(.horizontal, -6)
                VStack(spacing: 8) {
                    MemoryOptimizeButton()
                    MemoryOptimizerControls()
                        .padding(.bottom, -8)
                }
            }
        }
        .background { ReadingObserver(model: model) }
        .debugAnchor("condition")
    }
}

/// The headline and its sentence. They have the same height whatever they say, so that nothing below moves with them.
private struct Headline: View {
    let model: MacConditionModel

    var body: some View {
        let condition = model.condition
        HStack(alignment: .top, spacing: 10) {
            IconBadge(condition?.symbol ?? OptimizeButton.symbol, tint: condition?.tint ?? .gray, size: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(condition?.headline ?? String(localized: "Looking at the Mac…"))
                    .font(.system(size: 14, weight: .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Text(condition?.sentence ?? "")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(2, reservesSpace: true)
                    .tickingValue()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
        }
        .debugAnchor("condition-headline")
    }
}

/// Takes every reading of the Mac to the model, in a view of its own without a size, so that nothing else follows them all.
private struct ReadingObserver: View {
    let model: MacConditionModel
    @Environment(SystemMonitor.self) private var system
    @Environment(MemoryOptimizer.self) private var optimizer

    /// Changes with every reading. The history of a processor that has been full for a minute does not, but the memory's
    /// numbers do.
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

// MARK: Rings

private struct ProcessorRing: View {
    let model: MacConditionModel
    @Environment(SystemMonitor.self) private var system

    var body: some View {
        ConditionRing(title: String(localized: "Processor"), share: system.cpu?.total, tint: cpuTint(system.cpu),
                      line: model.waiting.map(MacCondition.queue) ?? "—")
    }
}

private struct MemoryRing: View {
    @Environment(SystemMonitor.self) private var system

    var body: some View {
        let memory = system.memory
        ConditionRing(title: String(localized: "Memory"), share: memory.map { Double($0.used) / Double(max($0.total, 1)) },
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

private struct StorageRing: View {
    @Environment(SystemMonitor.self) private var system

    var body: some View {
        let disk = system.storage
        ConditionRing(title: String(localized: "Startup disk"),
                      share: disk.map { Double($0.used) / Double(max($0.total, 1)) }, tint: storageTint(disk),
                      line: disk.map { String(localized: "\(Format.storage($0.available)) free") } ?? "—")
    }
}

/// A ring with its percentage, what it stands for, and the line that tells whether that is much.
private struct ConditionRing: View {
    let title: String
    /// 0...1; nil until it has been read.
    let share: Double?
    let tint: Color
    let line: String

    var body: some View {
        let percent = share.map(Format.percent) ?? "—"
        VStack(spacing: 6) {
            // In whole percents, as its text reads: anything finer would move the ring for a change nobody can see.
            RingGauge(value: ((share ?? 0) * 100).rounded(), text: percent, tint: tint, size: 56, updatesOften: true)
            VStack(spacing: 1) {
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
                // A line that has to shrink keeps its height, or its ring would stand lower than the others.
                Text(verbatim: " ")
                    .font(.caption)
                    .frame(maxWidth: .infinity)
                    .overlay {
                        Text(line)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                            .tickingValue()
                    }
            }
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue("\(percent), \(line)")
    }
}
