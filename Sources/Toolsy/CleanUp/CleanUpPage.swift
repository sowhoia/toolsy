import SwiftUI

/// Finds what programs have left on the disk and removes what the user chooses. Opening the page starts a scan; what goes
/// is decided here, asked about once more, and reported on with what was measured.
struct CleanUpPage: View {
    /// What is on screen. It follows the model in steps, so that the panel changes its height smoothly.
    @State private var stage = CleanUpStage.looking
    /// The user has stopped a scan on this page.
    @State private var wasStopped = false

    var body: some View {
        PageScaffold(String(localized: "Clean Up")) {
            CleanUpContent(stage: stage, wasStopped: wasStopped)
        } accessory: {
            CleanUpScanButton(wasStopped: $wasStopped)
        }
        .modifier(CleanUpSteadyHeight())
        .modifier(CleanUpButtonBar(isShown: stage == .list))
        .modifier(CleanUpFollowing(stage: $stage, wasStopped: wasStopped))
    }
}

/// Starts a scan when the page needs one and stops it when the page goes; keeps the page with the model, and tells
/// VoiceOver what came of it. Closing the panel stops a scan too: the model sees to that itself.
private struct CleanUpFollowing: ViewModifier {
    @Binding var stage: CleanUpStage
    let wasStopped: Bool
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
        CleanUpStage(model.phase, hasPlaces: !model.sections.isEmpty, wasStopped: wasStopped)
    }

    private func scanIfNeeded() {
        // The page of a closed panel is not told that it is gone.
        guard panel.isVisible,
              CleanUpModel.startsScan(in: model.phase, isIncomplete: model.isIncomplete,
                                      isOutdated: model.recentEstimate() == nil, wasStopped: wasStopped) else { return }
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
private struct CleanUpScanButton: View {
    @Binding var wasStopped: Bool
    @Environment(CleanUpModel.self) private var model

    var body: some View {
        let isScanning = model.isScanning
        IconButton(isScanning ? "stop.fill" : "arrow.clockwise",
                   label: isScanning ? String(localized: "Stop") : String(localized: "Scan Again")) {
            wasStopped = isScanning
            isScanning ? model.cancel() : model.scan()
        }
        .keyboardShortcut(isScanning ? "." : "r", modifiers: .command)
        .disabled(model.isRemoving || isScanning && wasStopped)
        .debugAnchor("cleanup-scan")
    }
}

private struct CleanUpContent: View {
    let stage: CleanUpStage
    let wasStopped: Bool
    @Environment(CleanUpModel.self) private var model

    var body: some View {
        switch stage {
        case .looking, .list:
            CleanUpSummary(wasStopped: wasStopped)
            if stage == .list { CleanUpList() }
        case .nothingFound:
            CleanUpNothingFound()
        case .stopped:
            Tile {
                EmptyState(String(localized: "The scan was stopped"), symbol: "stop.circle",
                           message: String(localized: "Until then it had found nothing."))
            }
            .debugAnchor("cleanup-status")
        case .removing:
            CleanUpRemovalStatus()
        case .finished(let result):
            CleanUpResultStatus(outcome: CleanUpOutcome(result))
        case .failed(let message):
            InlineBanner(message, action: .init(title: String(localized: "Try Again"), perform: model.scan))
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
            .frame(minHeight: min(least, panel.maxHeight - 2 * Metrics.panelPadding), alignment: .top)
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

    func body(content: Content) -> some View {
        content
            .contentMargins(.bottom, isShown ? Self.height + Self.fade : 0)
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
private struct CleanUpButton: View {
    @Environment(CleanUpModel.self) private var model
    @Environment(PanelState.self) private var panel

    var body: some View {
        let text = CleanUpButtonText(isScanning: model.isScanning, selectedCount: model.selectedCount,
                                     selectedBytes: model.selectedBytes)
        GlassButton(text.title, kind: .prominent, fillsWidth: true) {
            panel.confirm(CleanUpQuestion(model.chosenPlaces).request(onConfirm: model.removeSelected))
        }
        .disabled(!text.isEnabled)
        .debugAnchor("cleanup-remove")
    }
}
