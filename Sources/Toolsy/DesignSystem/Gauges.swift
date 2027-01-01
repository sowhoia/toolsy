import AppKit
import SwiftUI

/// How a tile shows how full something is.
enum GaugeStyle: String, Codable, CaseIterable, Sendable {
    /// A bar under the reading.
    case capsule
    /// A scale along the edge of the tile, as on a diver's watch.
    case edge
    /// A scale under the reading.
    case scale
    /// The tile itself fills up.
    case level
    /// A round dial, on a tile of two rows; a lower one shows a scale.
    case dial
}

extension EnvironmentValues {
    /// When the panel last opened, as `CACurrentMediaTime` counts: its gauges come up from nothing then, like the
    /// needles of a dashboard as the ignition is turned.
    @Entry var panelOpenedAt: TimeInterval = 0
}

private func fraction(_ value: Double, in range: ClosedRange<Double>) -> Double {
    let span = range.upperBound - range.lowerBound
    guard span > 0, value.isFinite else { return 0 }
    return min(max((value - range.lowerBound) / span, 0), 1)
}

/// A scale with label and value text: a mod's `gauge` with style `bar`.
struct BarGauge: View, Equatable {
    private let label: String?
    private let icon: String?
    private let value: Double
    private let range: ClosedRange<Double>
    private let text: String
    private let tint: Color
    private let updatesOften: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.label == rhs.label && lhs.icon == rhs.icon && lhs.value == rhs.value && lhs.range == rhs.range
            && lhs.text == rhs.text && lhs.tint == rhs.tint && lhs.updatesOften == rhs.updatesOften
    }

    /// `updatesOften` is for values fed on a schedule (a mod's service): the text then changes at once
    /// instead of rolling its digits, which redraws glyphs on the CPU for every frame of every change.
    init(_ label: String? = nil, icon: String? = nil, value: Double, in range: ClosedRange<Double> = 0...100,
         text: String, tint: Color = .ink, updatesOften: Bool = false) {
        self.label = label
        self.icon = icon
        self.value = value
        self.range = range
        self.text = text
        self.tint = tint
        self.updatesOften = updatesOften
    }

    var body: some View {
        let animatesText = !updatesOften && !reduceMotion
        VStack(alignment: .leading, spacing: 6) {
            if label != nil || !text.isEmpty {
                HStack {
                    if let label { ControlLabel(label, icon: icon) }
                    Spacer(minLength: 8)
                    Text(text)
                        .font(.rowValue)
                        .foregroundStyle(.secondary)
                        .contentTransition(animatesText ? .numericText(value: value) : .identity)
                        .animation(animatesText ? Motion.gentle : nil, value: value)
                }
            }
            LevelBar(fraction: fraction(value, in: range), tint: tint)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label ?? "")
        .accessibilityValue(text)
    }
}

/// The bare bar of a gauge.
struct LevelBar: View {
    let fraction: Double
    var tint: Color = .ink
    var height: CGFloat = 6

    var body: some View {
        GaugeFill(form: .bar, fraction: fraction, tint: tint)
            .frame(height: height)
    }
}

/// A small upright bar that fills from the bottom, such as the load of one core; at zero a dot remains.
struct LevelColumn: View {
    let fraction: Double
    var tint: Color = .ink

    var body: some View {
        GaugeFill(form: .column, fraction: fraction, tint: tint)
    }
}

/// A ring that fills clockwise from the top, with text in its centre: a mod's `gauge` with style `ring`.
struct RingGauge: View, Equatable {
    private let value: Double
    private let range: ClosedRange<Double>
    private let text: String
    private let tint: Color
    private let size: CGFloat
    private let label: String?
    private let updatesOften: Bool
    @Environment(\.figureStyle) private var figures
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.value == rhs.value && lhs.range == rhs.range && lhs.text == rhs.text && lhs.tint == rhs.tint
            && lhs.size == rhs.size && lhs.label == rhs.label && lhs.updatesOften == rhs.updatesOften
    }

    /// `updatesOften`: see `BarGauge`.
    init(value: Double, in range: ClosedRange<Double> = 0...100, text: String, tint: Color = .ink,
         size: CGFloat = 52, label: String? = nil, updatesOften: Bool = false) {
        self.value = value
        self.range = range
        self.text = text
        self.tint = tint
        self.size = size
        self.label = label
        self.updatesOften = updatesOften
    }

    var body: some View {
        let lineWidth = max(4, size * 0.1)
        let animatesText = !updatesOften && !reduceMotion
        VStack(spacing: 6) {
            ZStack {
                GaugeFill(form: .ring(width: lineWidth), fraction: fraction(value, in: range), tint: tint)
                Text(text)
                    .font(figures.font(size * 0.24, weight: .semibold))
                    .minimumScaleFactor(0.6)
                    .lineLimit(1)
                    .padding(lineWidth + 2)
                    .contentTransition(animatesText ? .numericText(value: value) : .identity)
                    .animation(animatesText ? Motion.gentle : nil, value: value)
            }
            .frame(width: size, height: size)
            if let label {
                Text(label).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label ?? "")
        .accessibilityValue(text)
    }
}

// MARK: Scale

/// The marks of a scale or a dial, the gauges of Toolsy: as many ticks as fit the length, evenly spaced from its first
/// point to its last, and lit whole.
nonisolated struct TickScale: Equatable {
    static let tick: CGFloat = 2
    /// The space between two ticks, before it is adjusted for them to end where the scale does.
    static let gap: CGFloat = 2.75

    let count: Int
    /// From the start of one tick to the start of the next.
    let pitch: CGFloat

    init(count: Int, pitch: CGFloat) {
        self.count = count
        self.pitch = pitch
    }

    /// A closed scale (a dial) has a gap after its last tick too.
    init(length: CGFloat, isClosed: Bool) {
        let ends = isClosed ? 0 : Self.gap
        let count = Int(((length + ends) / (Self.tick + Self.gap)).rounded())
        guard count > 1 else {
            self.init(count: 0, pitch: 0)
            return
        }
        self.init(count: count, pitch: isClosed ? length / CGFloat(count) : (length - Self.tick) / CGFloat(count - 1))
        self.isClosed = isClosed
    }

    private var isClosed = false

    /// How much of the length to draw for `fraction`: whole ticks, at least one for anything above zero, and all of
    /// them only when it is full.
    func lit(_ fraction: Double) -> CGFloat {
        guard count > 0, fraction > 0 else { return 0 }
        guard fraction < 1 else { return 1 }
        let ticks = min(max(Int((fraction * Double(count)).rounded()), 1), count - 1)
        let length = isClosed ? pitch * CGFloat(count) : pitch * CGFloat(count - 1) + Self.tick
        // Up to the middle of the gap after the last lit tick.
        return (pitch * CGFloat(ticks) - (pitch - Self.tick) / 2) / length
    }
}

// MARK: Fill

/// The track and fill of a gauge as Core Animation layers, so that the fill's way to a new value is
/// animated by the render server. SwiftUI would drive it from this process, a transaction per frame, and
/// gauges fed every second would keep the panel animating without rest.
struct GaugeFill: NSViewRepresentable, Equatable {
    enum Form: Equatable {
        /// A capsule that fills from its leading end and shows at least a dot.
        case bar
        /// A scale of ticks that lights up from its leading end.
        case scale
        /// A circle that fills clockwise from the top.
        case ring(width: CGFloat)
        /// An upright capsule that fills from the bottom and always shows at least a dot.
        case column
        /// A dial: a scale bent into a circle, lit clockwise from the top.
        case dial(tick: CGFloat)
        /// A scale along the edge of a rounded rectangle, lit clockwise from the middle of its top.
        case edge(tick: CGFloat, radius: CGFloat)
        /// A wash from the leading edge, or upright from the bottom, that ends in a bright line.
        case level(isUpright: Bool)
    }

    let form: Form
    let fraction: Double
    let tint: Color

    func makeNSView(context: Context) -> GaugeFillView {
        GaugeFillView()
    }

    func updateNSView(_ view: GaugeFillView, context: Context) {
        let moves = !context.environment.accessibilityReduceMotion
        // On a tile of ink the scheme is the inverse of the panel's, which a layer would not know.
        view.follow(context.environment.colorScheme)
        view.show(form, fraction: fraction, tint: NSColor(tint), animated: moves)
        if moves { view.comeUp(openedAt: context.environment.panelOpenedAt) }
    }
}

final class GaugeFillView: NSView {
    private let track = CAShapeLayer()
    private let fill = CAShapeLayer()
    private var form = GaugeFill.Form.scale
    private var fraction: Double?
    private var tint = NSColor.controlAccentColor
    private var lastLayoutSize: CGSize = .zero
    private var pathLength: CGFloat = 0
    private var lineWidth: CGFloat = 0
    /// The ticks of a scale or a dial; none for a solid column.
    private var ticks = TickScale(count: 0, pitch: 0)
    private var hasConfiguredGeometry = false
    /// The opening of the panel the gauge last came up for, and whether it still has to: it cannot before it has a size.
    private var openedAt: TimeInterval = 0
    private var isDue = false

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        for shape in [track, fill] {
            shape.fillColor = nil
            layer?.addSublayer(shape)
        }
    }

    required init?(coder: NSCoder) {
        fatalError("not used from a nib")
    }

    // Top-left origin, like the SwiftUI views around it.
    override var isFlipped: Bool { true }

    // A gauge is only looked at: clicks belong to the row or tile it sits in.
    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    func follow(_ scheme: ColorScheme) {
        let name: NSAppearance.Name = scheme == .dark ? .darkAqua : .aqua
        if appearance?.name != name { appearance = NSAppearance(named: name) }
    }

    func show(_ form: GaugeFill.Form, fraction: Double, tint: NSColor, animated: Bool) {
        let sanitized = fraction.isFinite ? Swift.min(Swift.max(fraction, 0), 1) : 0
        let formChanged = form != self.form
        let fractionChanged = sanitized != self.fraction
        let tintChanged = tint != self.tint
        guard formChanged || fractionChanged || tintChanged else { return }
        let moves = animated && self.fraction != nil && !formChanged && fractionChanged
        let needsInitial = !hasConfiguredGeometry
        self.form = form
        self.fraction = sanitized
        self.tint = tint
        if formChanged || tintChanged || needsInitial {
            updateGeometryAndColors()
        }
        if formChanged || fractionChanged || needsInitial {
            updateFill(animated: moves)
        }
    }

    override func layout() {
        super.layout()
        // Only here: a size the paths were rebuilt for elsewhere (a change of appearance or scale) still needs its fill.
        guard bounds.size != lastLayoutSize else { return }
        lastLayoutSize = bounds.size
        updateGeometryAndColors()
        updateFill(animated: false)
        rise()
    }

    /// Lets the gauge come up from nothing once for the panel's opening at `openedAt`. One made later (a tile that was
    /// added, a page that was opened) is there at once.
    func comeUp(openedAt: TimeInterval) {
        guard openedAt != self.openedAt else { return }
        self.openedAt = openedAt
        isDue = CACurrentMediaTime() - openedAt < 0.6
        rise()
    }

    private func rise() {
        guard isDue, !bounds.isEmpty, form != .column else { return }
        isDue = false
        // The light travels fast at first and settles, so that the value can be read off it almost at once.
        func travel(_ shape: CAShapeLayer, _ keyPath: String) {
            let animation = CABasicAnimation(keyPath: keyPath)
            animation.fromValue = 0
            animation.toValue = shape.value(forKeyPath: keyPath)
            animation.duration = 0.9
            animation.timingFunction = CAMediaTimingFunction(controlPoints: 0.16, 1, 0.3, 1)
            shape.add(animation, forKey: keyPath)
        }
        travel(fill, "strokeEnd")
        if case .level = form {
            travel(track, "strokeStart")
            travel(track, "strokeEnd")
        }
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

    /// Rebuilds the track/fill paths, frames, backing scale and colours without implicit animation.
    private func updateGeometryAndColors() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        hasConfiguredGeometry = true

        let path = CGMutablePath()
        let lineWidth: CGFloat
        let length: CGFloat
        switch form {
        case .scale:
            // One line as thick as the ticks are tall, dashed into them.
            lineWidth = bounds.height
            length = bounds.width
            ticks = TickScale(length: length, isClosed: false)
            path.move(to: CGPoint(x: 0, y: bounds.midY))
            path.addLine(to: CGPoint(x: length, y: bounds.midY))
        case .bar:
            ticks = TickScale(count: 0, pitch: 0)
            lineWidth = Swift.min(bounds.height, bounds.width)
            length = Swift.max(bounds.width - lineWidth, 0)
            path.move(to: CGPoint(x: lineWidth / 2, y: bounds.midY))
            path.addLine(to: CGPoint(x: lineWidth / 2 + length, y: bounds.midY))
        case .column:
            // A line with round caps is a capsule, and its caps add a line width to it, so even the smallest value
            // shows as a full dot.
            ticks = TickScale(count: 0, pitch: 0)
            lineWidth = bounds.width
            length = Swift.max(bounds.height - lineWidth, 0)
            path.move(to: CGPoint(x: bounds.midX, y: bounds.maxY - lineWidth / 2))
            path.addLine(to: CGPoint(x: bounds.midX, y: bounds.maxY - lineWidth / 2 - length))
        case .dial(let tick), .ring(let tick):
            lineWidth = tick
            let radius = Swift.max((Swift.min(bounds.width, bounds.height) - lineWidth) / 2, 0)
            length = 2 * .pi * radius
            ticks = isSolid ? TickScale(count: 0, pitch: 0) : TickScale(length: length, isClosed: true)
            // Angles grow clockwise in a view whose origin is at the top.
            path.addArc(center: CGPoint(x: bounds.midX, y: bounds.midY), radius: radius,
                        startAngle: -.pi / 2, endAngle: 1.5 * .pi, clockwise: false)
        case .edge(let tick, let radius):
            lineWidth = tick
            let rect = bounds.insetBy(dx: tick / 2, dy: tick / 2)
            let corner = Swift.max(Swift.min(radius - tick / 2, rect.width / 2, rect.height / 2), 0)
            length = Swift.max(2 * (rect.width + rect.height) - (8 - 2 * .pi) * corner, 0)
            ticks = TickScale(length: length, isClosed: true)
            if length > 0 { path.addEdge(of: rect, corner: corner) }
        case .level(let isUpright):
            // One stroke as wide as the tile; its end is where the level is.
            ticks = TickScale(count: 0, pitch: 0)
            lineWidth = isUpright ? bounds.width : bounds.height
            length = isUpright ? bounds.height : bounds.width
            path.move(to: isUpright ? CGPoint(x: bounds.midX, y: bounds.maxY) : CGPoint(x: 0, y: bounds.midY))
            path.addLine(to: isUpright ? CGPoint(x: bounds.midX, y: 0) : CGPoint(x: bounds.maxX, y: bounds.midY))
        }
        pathLength = length
        self.lineWidth = lineWidth

        let scale = window?.backingScaleFactor ?? 2
        effectiveAppearance.performAsCurrentDrawingAppearance {
            track.frame = bounds
            track.contentsScale = scale
            track.path = path
            track.lineWidth = lineWidth
            fill.frame = bounds
            fill.contentsScale = scale
            fill.path = path
            fill.lineWidth = lineWidth
            for shape in [track, fill] {
                shape.lineCap = isSolid ? .round : .butt
                shape.lineDashPattern = ticks.count > 0
                    ? [NSNumber(value: Double(TickScale.tick)), NSNumber(value: Double(ticks.pitch - TickScale.tick))] : nil
            }
            if case .level = form {
                // The wash is the fill; the track is the line it ends in.
                // The edge can pass behind a digit or a caption anywhere on the tile.
                track.strokeColor = tint.withAlphaComponent(0.52).cgColor
                fill.strokeColor = tint.withAlphaComponent(0.18).cgColor
            } else {
                track.strokeColor = NSColor.labelColor.withAlphaComponent(0.14).cgColor
                fill.strokeColor = tint.cgColor
            }
        }
    }

    /// Updates only the fill progress and visibility so geometry/colour updates never interrupt an
    /// in-flight `strokeEnd` animation.
    private func updateFill(animated: Bool) {
        // Layers that back no view animate every change by themselves; only the fill's way to a new
        // value is meant to be seen.
        CATransaction.begin()
        defer { CATransaction.commit() }
        if animated {
            CATransaction.setAnimationDuration(0.45)
            CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
        } else {
            CATransaction.setDisableActions(true)
        }

        let fraction = fraction ?? 0
        switch form {
        case .scale, .dial, .edge:
            fill.strokeEnd = ticks.lit(fraction)
            (track.strokeStart, track.strokeEnd) = (0, 1)
        case .ring:
            fill.strokeEnd = fraction
            (track.strokeStart, track.strokeEnd) = (0, 1)
        case .bar:
            let filled = bounds.width * fraction - lineWidth
            fill.strokeEnd = pathLength > 0 ? Swift.min(Swift.max(filled, 0.01) / pathLength, 1) : 0
            (track.strokeStart, track.strokeEnd) = (0, 1)
        case .level:
            fill.strokeEnd = fraction
            track.strokeEnd = fraction
            track.strokeStart = pathLength > 0 ? Swift.max(fraction - Self.levelLine / pathLength, 0) : 0
        case .column:
            // A stroke of no length at all is not drawn, caps included.
            let filled = bounds.height * fraction - lineWidth
            fill.strokeEnd = pathLength > 0 ? Swift.min(Swift.max(filled, 0.01) / pathLength, 1) : 0
            (track.strokeStart, track.strokeEnd) = (0, 1)
        }
        fill.opacity = fraction > 0 || form == .column ? 1 : 0
    }

    /// Drawn in one stroke with round ends rather than in ticks.
    private var isSolid: Bool {
        switch form {
        case .bar, .ring, .column: true
        case .scale, .dial, .edge, .level: false
        }
    }

    /// How thick the line is that a level ends in.
    private static let levelLine: CGFloat = 2
}

extension CGMutablePath {
    /// The outline of a rounded rectangle, clockwise from the middle of its top in a view whose origin is at the top left.
    func addEdge(of rect: CGRect, corner: CGFloat) {
        move(to: CGPoint(x: rect.midX, y: rect.minY))
        addArc(tangent1End: CGPoint(x: rect.maxX, y: rect.minY), tangent2End: CGPoint(x: rect.maxX, y: rect.maxY), radius: corner)
        addArc(tangent1End: CGPoint(x: rect.maxX, y: rect.maxY), tangent2End: CGPoint(x: rect.minX, y: rect.maxY), radius: corner)
        addArc(tangent1End: CGPoint(x: rect.minX, y: rect.maxY), tangent2End: CGPoint(x: rect.minX, y: rect.minY), radius: corner)
        addArc(tangent1End: CGPoint(x: rect.minX, y: rect.minY), tangent2End: CGPoint(x: rect.maxX, y: rect.minY), radius: corner)
        addLine(to: CGPoint(x: rect.midX, y: rect.minY))
    }
}
