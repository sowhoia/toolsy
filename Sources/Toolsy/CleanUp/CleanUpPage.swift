import SwiftUI

/// Finds what programs have left on the disk and removes what the user chooses. Opening the page starts a scan; what goes
/// is decided here, asked about once more, and reported on with what was measured.
struct CleanUpPage: View {
    /// What is on screen. It follows the model in steps, so that the panel changes its height smoothly.
    @State private var stage = CleanUpStage.looking

    var body: some View {
        PageScaffold(String(localized: "Clean Up")) {
            CleanUpPart.Picker(selection: .caches)
            CleanUpContent(stage: stage)
        } accessory: {
            CleanUpScanButton()
        }
        .modifier(CleanUpSteadyHeight())
        .modifier(CleanUpButtonBar(isShown: stage == .list))
        .modifier(CleanUpFollowing(stage: $stage))
    }
}

/// The window keeps the totals and actions in sight while the groups and their contents scroll independently.
struct CleanUpWorkspace: View {
    @State private var stage = CleanUpStage.looking

    var body: some View {
        VStack(spacing: 16) {
            CleanUpPart.Picker(selection: .caches)
            if stage == .list {
                CleanUpWorkspaceBrowser()
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        CleanUpContent(stage: stage, isWorkspace: true)
                        if stage != .removing {
                            CleanUpScanButton(showsTitle: true)
                                .padding(.leading, Metrics.gridTilePadding)
                        }
                    }
                    .frame(maxWidth: 520, alignment: .leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .debugAnchor("scroll")
            }
        }
        .frame(maxWidth: 1200)
        .modifier(CleanUpFollowing(stage: $stage))
    }
}

/// Starts a scan when the page needs one and stops it when the page goes; keeps the page with the model, and tells
/// VoiceOver what came of it. Closing the panel stops a scan too: the model sees to that itself.
private struct CleanUpFollowing: ViewModifier {
    @Binding var stage: CleanUpStage
    @Environment(CleanUpModel.self) private var model
    @Environment(PanelState.self) private var panel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .onChange(of: current, initial: true) { old, new in
                if old == new {
                    stage = new
                } else {
                    withAnimation(Motion.resolve(Motion.gentle, reduceMotion: reduceMotion)) { stage = new }
                }
                // A scan that could not even start was never busy.
                if case .failed(let message) = new { VoiceOver.announce(message) }
            }
            .onAppear(perform: scanIfNeeded)
            .onChange(of: panel.isVisible) { scanIfNeeded() }
            .onChange(of: model.isBusy) { _, isBusy in
                guard !isBusy, panel.isVisible else { return }
                // A scan that ended because the page was left or the panel closed, by a user who is back already.
                scanIfNeeded()
                if let announcement { VoiceOver.announce(announcement) }
            }
            .onDisappear {
                // The panel has become the window or the other way round, and shows the page there.
                guard panel.currentPage != .cleanUp else { return }
                model.wasStopped = false
                if model.isScanning { model.cancel() }
                // What was on screen has been read, and is old by the time the user comes back. What ended behind a closed
                // panel has not: the page still shows the removal when the panel opens again and it hears that it is gone.
                switch stage {
                case .finished, .failed: model.dismissResult()
                default: break
                }
            }
    }

    private var current: CleanUpStage {
        CleanUpStage(model.phase, hasPlaces: !model.sections.isEmpty, wasStopped: model.wasStopped)
    }

    private func scanIfNeeded() {
        // The page of a closed panel is not told that it is gone.
        guard panel.isVisible,
              CleanUpModel.startsScan(in: model.phase, isIncomplete: model.isIncomplete,
                                      isOutdated: model.recentEstimate() == nil, wasStopped: model.wasStopped) else { return }
        model.scan()
    }

    private var announcement: String? {
        switch model.phase {
        case .ready where model.sections.isEmpty: String(localized: "Nothing to remove")
        case .ready: model.estimate.map { String(localized: "\(Format.storage($0.total)) can be removed") }
        case .finished(let result): CleanUpOutcome(result).announcement
        case .idle, .scanning, .removing, .failed: nil
        }
    }
}

/// The button in the header: scans again, and stops a scan while there is one. A scan looks up between two steps, which can
/// take seconds on a busy Mac: until then the button shows that it has been pressed.
struct CleanUpScanButton: View {
    var showsTitle = false
    @Environment(CleanUpModel.self) private var model

    var body: some View {
        let isScanning = model.isScanning
        let symbol = isScanning ? "stop.fill" : "arrow.clockwise"
        let label = isScanning ? String(localized: "Stop") : String(localized: "Scan Again")
        Group {
            if showsTitle {
                GlassButton(label, icon: symbol, action: scanOrStop)
            } else {
                IconButton(symbol, label: label, action: scanOrStop)
            }
        }
        .keyboardShortcut(isScanning ? "." : "r", modifiers: .command)
        .disabled(model.isRemoving || isScanning && model.wasStopped)
        .debugAnchor("cleanup-scan")
    }

    private func scanOrStop() {
        let isScanning = model.isScanning
        model.wasStopped = isScanning
        isScanning ? model.cancel() : model.scan()
    }
}

private struct CleanUpContent: View {
    let stage: CleanUpStage
    var isWorkspace = false
    @Environment(CleanUpModel.self) private var model

    var body: some View {
        switch stage {
        case .looking, .list:
            CleanUpSummary()
                .padding(.horizontal, Metrics.gridTilePadding)
                .padding(.vertical, 6)
            if stage == .list {
                CleanUpChoices(isEnabled: model.phase == .ready && !model.sections.flatMap(\.places).allSatisfy(\.isInUse))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, Metrics.gridTilePadding)
                CleanUpList()
                    .padding(.bottom, CleanUpButtonBar.space)
                    .transition(.opacity)
            }
        case .nothingFound, .stopped:
            CleanUpNothingFound(wasStopped: stage == .stopped)
        case .removing:
            CleanUpRemovalStatus(isWorkspace: isWorkspace)
        case .finished(let result):
            CleanUpResultStatus(result: result, isWorkspace: isWorkspace)
        case .failed(let message):
            VStack(alignment: .leading, spacing: 8) {
                Label(String(localized: "Scan failed"), systemImage: "exclamationmark.triangle")
                    .font(.system(size: 20, weight: .bold))
                    .foregroundStyle(.red)
                    .accessibilityAddTraits(.isHeader)
                Text(message)
                    .font(.rowLabel)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(Metrics.gridTilePadding)
            .debugAnchor("cleanup-status")
            if !isWorkspace {
                GlassButton(String(localized: "Try Again"), kind: .prominent, fillsWidth: true, action: model.scan)
            }
        }
    }
}

/// Keeps the panel from shrinking to a line and growing again when a list is scanned anew: the page stays as tall as it was
/// until the scan is over.
private struct CleanUpSteadyHeight: ViewModifier {
    @Environment(CleanUpModel.self) private var model
    @Environment(PanelState.self) private var panel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var last = Last()
    @State private var least: CGFloat = 0

    /// Written at every step of an animation, and nothing is drawn from it.
    private final class Last {
        var height: CGFloat = 0
    }

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGFloat.self, of: \.size.height) { [last] in last.height = $0 }
            .frame(minHeight: min(least, panel.maxPageHeight), alignment: .top)
            .onChange(of: model.isScanning) { _, isScanning in
                if isScanning {
                    least = last.height
                } else {
                    withAnimation(Motion.resolve(Motion.gentle, reduceMotion: reduceMotion)) { least = 0 }
                }
            }
    }
}

/// Keeps the button that removes at the bottom of the page, wherever the list is scrolled to: the list ends above it, and
/// fades out before it gets there.
private struct CleanUpButtonBar: ViewModifier {
    let isShown: Bool

    /// Below the button, as below the last thing on a page that does not scroll.
    private static let inset: CGFloat = 2
    private static let height = Metrics.controlHeight + inset
    private static let fade: CGFloat = 10
    static let space = height + fade

    func body(content: Content) -> some View {
        content
            .mask {
                VStack(spacing: 0) {
                    Rectangle()
                    if isShown {
                        LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                            .frame(height: Self.fade)
                        Color.clear
                            .frame(height: Self.height)
                    }
                }
            }
            .overlay(alignment: .bottom) {
                if isShown {
                    CleanUpButton()
                        .padding(.bottom, Self.inset)
                        // What is hidden behind it is not to be clicked beside it.
                        .contentShape(.rect)
                        .transition(.opacity)
                }
            }
    }
}

/// Asks, and removes what is chosen.
struct CleanUpButton: View {
    var isWorkspace = false
    @Environment(CleanUpModel.self) private var model
    @Environment(PanelState.self) private var panel

    var body: some View {
        let text = CleanUpButtonText(isScanning: model.isScanning, selectedCount: model.selectedCount,
                                     selected: CleanUpAmount(in: model.sections.flatMap(\.places), including: model.isSelected))
        GlassButton(text.title, kind: .prominent, fillsWidth: !isWorkspace) {
            panel.confirm(CleanUpQuestion(model.chosenPlaces).request(onConfirm: model.removeSelected))
        }
        .disabled(!text.isEnabled || isWorkspace && model.phase != .ready)
        .debugAnchor("cleanup-remove")
    }
}
