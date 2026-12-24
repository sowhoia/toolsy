import AppKit
import SwiftUI

/// One small bar per core, efficiency cores first when the device tree tells them apart.
struct CoreBars: View {
    let cores: [Double]
    let kinds: [CoreKind]?

    var body: some View {
        HStack(alignment: .bottom, spacing: 8) {
            if let kinds, kinds.count == cores.count {
                group(String(localized: "E"), help: String(localized: "Efficiency cores"),
                      loads: zip(kinds, cores).filter { $0.0 == .efficiency }.map(\.1))
                group(String(localized: "P"), help: String(localized: "Performance cores"),
                      loads: zip(kinds, cores).filter { $0.0 == .performance }.map(\.1))
            } else {
                group(nil, help: String(localized: "Cores"), loads: cores)
            }
        }
    }

    @ViewBuilder
    private func group(_ label: String?, help: String, loads: [Double]) -> some View {
        if !loads.isEmpty {
            let average = loads.reduce(0.0) { $0 + ($1.isFinite ? min(max($1, 0), 1) : 0) } / Double(loads.count)
            HStack(alignment: .bottom, spacing: 3) {
                if let label {
                    Text(label)
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.tertiary)
                        .padding(.trailing, 1)
                }
                CoreBarsCanvas(loads: loads, tint: Color.blue.opacity(0.85))
            }
            .help(help)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(help)
            .accessibilityValue(Format.percent(average))
        }
    }
}

/// Draws a group of upright core-load bars inside a single `NSView` (one combined track `CAShapeLayer`
/// plus one fill `CAShapeLayer` per core) so Core Animation runs smooth fill transitions on the render
/// server without creating 10–24 individual `NSViewRepresentable` views.
private struct CoreBarsCanvas: NSViewRepresentable, Equatable {
    let loads: [Double]
    let tint: Color
    var barWidth: CGFloat = 4
    var barSpacing: CGFloat = 3
    var barHeight: CGFloat = 16

    func makeNSView(context: Context) -> CoreBarsNSView {
        CoreBarsNSView()
    }

    func updateNSView(_ view: CoreBarsNSView, context: Context) {
        view.show(loads: loads, tint: NSColor(tint), barWidth: barWidth, barSpacing: barSpacing,
                  animated: !context.environment.accessibilityReduceMotion)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: CoreBarsNSView, context: Context) -> CGSize? {
        let width = loads.isEmpty ? 0 : CGFloat(loads.count) * barWidth + CGFloat(loads.count - 1) * barSpacing
        return CGSize(width: width, height: barHeight)
    }
}

private final class CoreBarsNSView: NSView {
    private let track = CAShapeLayer()
    private var fills: [CAShapeLayer] = []
    private var loads: [Double] = []
    private var tint = NSColor.controlAccentColor
    private var barWidth: CGFloat = 4
    private var barSpacing: CGFloat = 3
    private var lastLayoutSize: CGSize = .zero
    private var hasConfiguredGeometry = false
    private var hasPreviousLoads = false

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        track.fillColor = nil
        track.lineCap = .round
        layer?.addSublayer(track)
    }

    required init?(coder: NSCoder) {
        fatalError("not used from a nib")
    }

    // Top-left origin, like the SwiftUI views around it.
    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    func show(loads: [Double], tint: NSColor, barWidth: CGFloat, barSpacing: CGFloat, animated: Bool) {
        let clamped = loads.map { $0.isFinite ? Swift.min(Swift.max($0, 0), 1) : 0 }
        let countChanged = clamped.count != self.loads.count
        let loadsChanged = clamped != self.loads
        let tintChanged = tint != self.tint
        let metricsChanged = barWidth != self.barWidth || barSpacing != self.barSpacing
        let needsInitial = !hasConfiguredGeometry
        guard countChanged || loadsChanged || tintChanged || metricsChanged || needsInitial else { return }

        let shouldAnimate = animated && hasPreviousLoads && !countChanged && !metricsChanged && loadsChanged
        self.loads = clamped
        self.tint = tint
        self.barWidth = barWidth
        self.barSpacing = barSpacing
        hasPreviousLoads = true

        if countChanged || tintChanged || metricsChanged || needsInitial {
            updateGeometryAndColors()
        }
        if countChanged || loadsChanged || metricsChanged || needsInitial {
            updateFills(animated: shouldAnimate)
        }
    }

    override func layout() {
        super.layout()
        // Only here: a size the paths were rebuilt for elsewhere (a change of appearance or scale) still needs its fill.
        guard bounds.size != lastLayoutSize else { return }
        lastLayoutSize = bounds.size
        updateGeometryAndColors()
        updateFills(animated: false)
    }

    // Colours are resolved for the appearance, shapes rendered for the screen's scale.
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateGeometryAndColors()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updateGeometryAndColors()
    }

    /// Rebuilds the combined track path, per-core fill geometry, scale and colours without implicit animation.
    private func updateGeometryAndColors() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        hasConfiguredGeometry = true

        while fills.count < loads.count {
            let fill = CAShapeLayer()
            fill.fillColor = nil
            fill.lineCap = .round
            layer?.addSublayer(fill)
            fills.append(fill)
        }
        while fills.count > loads.count {
            fills.removeLast().removeFromSuperlayer()
        }

        let length = Swift.max(bounds.height - barWidth, 0)
        let bottomY = bounds.maxY - barWidth / 2
        let topY = bottomY - length

        let trackPath = CGMutablePath()
        let singleBarPath = CGMutablePath()
        singleBarPath.move(to: CGPoint(x: barWidth / 2, y: bottomY))
        singleBarPath.addLine(to: CGPoint(x: barWidth / 2, y: topY))

        let step = barWidth + barSpacing
        for index in loads.indices {
            let centerX = CGFloat(index) * step + barWidth / 2
            trackPath.move(to: CGPoint(x: centerX, y: bottomY))
            trackPath.addLine(to: CGPoint(x: centerX, y: topY))
        }

        let scale = window?.backingScaleFactor ?? 2
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let trackColor = NSColor.labelColor.withAlphaComponent(0.12).cgColor
            let fillColor = tint.cgColor

            track.frame = bounds
            track.contentsScale = scale
            track.path = trackPath
            track.lineWidth = barWidth
            track.strokeColor = trackColor

            for (index, fill) in fills.enumerated() {
                fill.frame = CGRect(x: CGFloat(index) * step, y: 0, width: barWidth, height: bounds.height)
                fill.contentsScale = scale
                fill.path = singleBarPath
                fill.lineWidth = barWidth
                fill.strokeColor = fillColor
            }
        }
    }

    /// Updates only each core's `strokeEnd` so appearance or backing-scale changes never interrupt an
    /// in-flight fill transition.
    private func updateFills(animated: Bool) {
        CATransaction.begin()
        defer { CATransaction.commit() }
        if animated {
            CATransaction.setAnimationDuration(0.45)
            CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
        } else {
            CATransaction.setDisableActions(true)
        }

        let pathLength = Swift.max(bounds.height - barWidth, 0)
        for (index, fill) in fills.enumerated() {
            let filled = bounds.height * loads[index] - barWidth
            let strokeEnd: CGFloat = pathLength > 0 ? Swift.min(Swift.max(filled, 0.01) / pathLength, 1) : 0
            if fill.strokeEnd != strokeEnd {
                fill.strokeEnd = strokeEnd
            }
        }
    }
}
