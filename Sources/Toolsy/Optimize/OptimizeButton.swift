import SwiftUI

/// The way to the Optimise page in the header of the dashboard, with a dot while something is slowed down.
struct OptimizeButton: View {
    @Environment(PanelState.self) private var panel
    @Environment(ProcessControl.self) private var control

    /// Also of the item in the menu bar icon's menu.
    static let symbol = "gauge.with.dots.needle.67percent"

    var body: some View {
        let isSlowing = !control.slowed.isEmpty
        IconButton(Self.symbol, label: String(localized: "Optimise")) { panel.push(.optimize) }
            .overlay(alignment: .topTrailing) {
                if isSlowing {
                    Circle()
                        .fill(StatusLevel.warn.color)
                        .overlay { Circle().strokeBorder(Color.black.opacity(0.25), lineWidth: 1) }
                        .frame(width: 9, height: 9)
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }
            }
            .animation(Motion.fade, value: isSlowing)
            .accessibilityValue(isSlowing ? String(localized: "Programs are slowed down") : "")
            .debugAnchor("optimize")
    }
}
