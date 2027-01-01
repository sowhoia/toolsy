import SwiftUI

/// The condition and its scale lead to Mac Health. Each reading below leads to the tool that explains it.
struct WorkspaceOverview: View {
    @Environment(SystemMonitor.self) private var system
    @Environment(PanelState.self) private var panel
    @Environment(SubscriptionStore.self) private var subscriptions
    @Environment(DashboardStore.self) private var dashboard
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let addSubscription: () -> Void

    var body: some View {
        VStack(spacing: Metrics.tileSpacing) {
            PageSwitcher()
            ZStack(alignment: .top) {
                Group {
                    if dashboard.isHome {
                        overview
                    } else {
                        GeometryReader { proxy in
                            let columns = max(3, min(6, Int(proxy.size.width / 176)))
                            PageScaffold(nil) {
                                DashboardView(page: dashboard.current, shape: GridShape(columns: columns, fills: true))
                            }
                        }
                    }
                }
                .id(dashboard.page)
                .transition(DashboardTransition(store: dashboard, reduceMotion: reduceMotion))
            }
            .clipped()
        }
    }

    private var overview: some View {
        GeometryReader { proxy in
            let side = min(452, max(274, proxy.size.width * 0.33))
            let main = max(0, proxy.size.width - side - 16)
            let height = min(424, max(270, proxy.size.height * 0.45))
            ScrollView {
                VStack(spacing: 16) {
                    UpdateBanner()
                    WorkspaceCondition()
                    HStack(spacing: 16) {
                        WorkspaceActivity(compact: main < 500)
                            .frame(width: main)
                        WorkspaceHealth()
                            .frame(width: side)
                    }
                    .frame(height: height)
                    HStack(alignment: .top, spacing: 16) {
                        ProcessesPage(by: .cpu, showing: nil, overview: true)
                            .frame(width: main)
                        VStack(spacing: 16) {
                            summary(.subscriptions) { SubscriptionsSummary(add: addSubscription) }
                            summary(.protection) { ProtectionSummary() }
                        }
                        .frame(width: side)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, 2)
            }
            .debugAnchor("scroll")
        }
        .onAppear { system.startShowing(system.availableMetrics) }
        .onDisappear { system.stopShowing(system.availableMetrics) }
    }

    private func summary(_ tab: PanelTab, @ViewBuilder content: () -> some View) -> some View {
        let canAdd = tab == .subscriptions && subscriptions.readError == nil && !subscriptions.subscriptions.isEmpty
        return WorkspaceCard {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 16) {
                    Button { panel.select(tab) } label: { WorkspaceHeading(tab: tab) }
                        .buttonStyle(RowButtonStyle())
                        .debugAnchor("overview:\(tab.name)")
                    if canAdd {
                        IconButton("plus", label: String(localized: "Add Subscription"), action: addSubscription)
                            .keyboardShortcut("n", modifiers: .command)
                            .debugAnchor("overview-add-subscription")
                    }
                }
                .frame(height: 30)
                content().frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            }
        }
    }
}

struct WorkspaceHeading: View {
    let tab: PanelTab

    var body: some View {
        HStack(spacing: 10) {
            Text(tab.label).accessibilityAddTraits(.isHeader)
            Spacer(minLength: 4)
            Image(systemName: "chevron.right")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.tertiary)
        }
        .font(.system(size: 17, weight: .bold))
        .frame(height: 24)
        .contentShape(.rect)
    }
}

private struct WorkspaceCondition: View {
    @Environment(MacConditionModel.self) private var condition
    @Environment(PanelState.self) private var panel

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 16) {
                Button { panel.select(.mac) } label: {
                    ConditionHeadline(model: condition, isLarge: true)
                        .contentShape(.rect)
                }
                .buttonStyle(RowButtonStyle())
                .accessibilityHint(PanelTab.mac.label)
                .debugAnchor("overview:optimize")
                if case .diskNearlyFull = condition.condition {
                    GlassButton(PanelTab.cleanUp.label, icon: PanelTab.cleanUp.symbol, kind: .prominent) {
                        panel.select(.cleanUp)
                    }
                    .fixedSize()
                    .padding(.top, 8)
                }
            }
            ConditionScale()
        }
        .padding(.horizontal, Metrics.gridTilePadding)
        .background { ConditionObserver(model: condition) }
    }
}

private struct WorkspaceHealth: View {
    @Environment(SystemMonitor.self) private var system
    @Environment(PanelState.self) private var panel

    var body: some View {
        WorkspaceCard {
            VStack(alignment: .leading, spacing: 0) {
                // Every Mac has these two, so they keep their places until they have been read.
                let memory = system.memory
                level(.memory, title: String(localized: "Memory"), value: memory.map { Format.memory($0.used) } ?? "—",
                      note: memory.map { String(localized: "of \(Format.memory($0.total))") },
                      fraction: memory.map { Double($0.used) / Double(max($0.total, 1)) } ?? 0, tint: memoryTint(memory?.pressure)) {
                    panel.push(.processes(by: .memory))
                }
                let storage = system.storage
                let used = storage.map { Double($0.used) / Double(max($0.total, 1)) }
                level(.storage, title: String(localized: "Startup disk"), value: used.map(Format.percent) ?? "—",
                      note: storage.map { String(localized: "\(Format.storage($0.available)) free") },
                      fraction: used ?? 0, tint: storageTint(storage)) { panel.select(.cleanUp) }
                if let battery = system.battery {
                    let charge = Double(battery.percent) / 100
                    level(.battery, title: String(localized: "Battery"), value: Format.percent(charge),
                          fraction: charge, tint: batteryTint(battery)) { panel.select(.mac) }
                }
            }
        }
    }

    private func level(_ metric: SystemMetric, title: String, value: String, note: String? = nil,
                       fraction: Double, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(title).font(.tileTitle).foregroundStyle(.secondary)
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Readout(text: value, size: 28)
                    if let note {
                        Text(note).font(.callout.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                LevelBar(fraction: fraction, tint: tint, height: 4)
                    .padding(.top, 2)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .contentShape(.rect)
        }
        .buttonStyle(RowButtonStyle())
        .accessibilityLabel(title)
        .accessibilityValue([value, note].compactMap(\.self).joined(separator: " "))
        .debugAnchor("overview:\(metric.rawValue)")
    }
}
