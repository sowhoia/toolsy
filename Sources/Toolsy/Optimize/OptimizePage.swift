import SwiftUI

/// How the Mac is doing, what would help it, what is slowed down, overload protection, and what opens at login.
struct OptimizePage: View {
    @Environment(PanelState.self) private var panel
    @Environment(SystemMonitor.self) private var system
    @Environment(ProcessMonitor.self) private var processes
    @Environment(ProcessControl.self) private var control
    @Environment(OverloadGuard.self) private var overload
    @Environment(AdviceModel.self) private var advice
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var suggestions = AdviceList()

    /// What the scale shows and the advice goes by.
    private static let metrics: Set<SystemMetric> = [.cpu, .memory, .storage]

    var body: some View {
        PageScaffold(PanelTab.mac.label) {
            PageColumns {
                ConditionTiles()
                AdviceSection(list: suggestions)
            } trailing: {
                if panel.isExpanded {
                    Tile {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(system.device.model).font(.headline)
                            DeviceLine()
                            Text(system.device.system).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    if system.availableMetrics.contains(.battery) {
                        Tile {
                            VStack(alignment: .leading, spacing: 12) {
                                Text("Battery").font(.headline)
                                BatteryMetrics()
                            }
                        }
                        .onAppear { system.startShowing([.battery]) }
                        .onDisappear { system.stopShowing([.battery]) }
                    }
                }
                SectionGroup {
                    if !control.slowed.isEmpty { SlowedDownSection() }
                    OverloadProtectionSection()
                    LoginItemsRow()
                }
            }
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

/// The way to what macOS itself settles: what opens by itself.
private struct LoginItemsRow: View {
    @Environment(LoginItem.self) private var loginItem

    var body: some View {
        ListRow(String(localized: "Login Items"), subtitle: String(localized: "What opens by itself, in System Settings")) {
            loginItem.openSystemSettings()
        }
        .debugAnchor("login-items")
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
