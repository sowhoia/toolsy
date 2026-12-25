import SwiftUI

/// How the Mac is doing, what would help it, what is slowed down, overload protection, and the ways on to the pages with
/// the details.
struct OptimizePage: View {
    @Environment(SystemMonitor.self) private var system
    @Environment(ProcessMonitor.self) private var processes
    @Environment(ProcessControl.self) private var control
    @Environment(OverloadGuard.self) private var overload
    @Environment(AdviceModel.self) private var advice
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var condition = MacConditionModel()
    @State private var suggestions = AdviceList()

    /// What the rings show and the advice goes by.
    private static let metrics: Set<SystemMetric> = [.cpu, .memory, .storage]

    var body: some View {
        PageScaffold(String(localized: "Optimise")) {
            ConditionTile(model: condition)
            AdviceSection(list: suggestions)
            SlowedDownSection()
            OverloadProtectionSection()
            WaysOnSection()
        }
        .animation(Motion.resolve(Motion.gentle, reduceMotion: reduceMotion), value: outline)
        .background { SampleObserver(onSample: takeSample) }
        .onChange(of: AppQuitting.shared.ended, initial: true) { _, ended in suggestions.remove(ended) }
        .onChange(of: control.slowed.map(\.id), initial: true) { _, slowed in suggestions.remove(slowed: Set(slowed)) }
        .onAppear {
            // While a list of processes was on screen until now, what runs is known already, and the cards are there at
            // once. Otherwise the last sample is of another time, and the first one of now is waited for.
            if processes.isSampling { takeSample() }
            processes.start(for: .memory)
            system.startShowing(Self.metrics)
        }
        .onDisappear {
            processes.stop(for: .memory)
            system.stopShowing(Self.metrics)
        }
    }

    /// All that can come and go on the page. When any of it does, the rest glides to its new place, whoever caused it: the
    /// user, the next sample, or overload protection. None of it changes with the numbers.
    private struct Outline: Equatable {
        var cards: [String]
        var tellsOfQuitting: Bool
        var slowed: [ProcessGroup.ID]
        var isProtected: Bool
        var neverSlowed: [ProcessGroup.ID]
    }

    private var outline: Outline {
        Outline(cards: suggestions.outline, tellsOfQuitting: AppQuitting.shared.phase != .idle, slowed: control.slowed.map(\.id),
                isProtected: overload.isOn, neverSlowed: overload.protected.map(\.id))
    }

    private func takeSample() {
        guard !processes.groups.isEmpty else { return }
        AppQuitting.shared.refresh(through: control)
        #if DEBUG
        if let staged = OptimizeStage.advice?(processes.groups) { return suggestions.show(staged) }
        #endif
        advice.update(from: system)
        suggestions.show(advice.advice)
    }
}

/// Follows the samples of the processes in a view of its own without a size, so that the page does not.
private struct SampleObserver: View {
    @Environment(ProcessMonitor.self) private var processes
    let onSample: () -> Void

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onChange(of: processes.groups) { onSample() }
    }
}
