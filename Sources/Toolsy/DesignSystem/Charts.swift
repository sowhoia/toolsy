import AppKit
import SwiftUI

/// The `style` of a mod's chart.
enum ChartStyle: String, CaseIterable, Sendable {
    case line, area, bar
}

/// One line (or set of bars) of a chart: samples oldest first.
struct ChartSeries: Equatable {
    var label: String?
    var tint: Color
    var values: [Double]

    init(_ label: String? = nil, tint: Color = .accentColor, values: some Collection<Double>) {
        self.label = label
        self.tint = tint
        self.values = Array(values)
    }
}

/// A fixed-length history of samples, oldest first, for feeding a chart.
struct SampleHistory: Equatable {
    let capacity: Int
    private(set) var values: [Double] = []

    init(capacity: Int) {
        self.capacity = max(2, capacity)
        values.reserveCapacity(self.capacity + 1)
    }

    mutating func append(_ value: Double) {
        guard value.isFinite else { return }
        values.append(value)
        if values.count > capacity { values.removeFirst(values.count - capacity) }
    }

    mutating func removeAll() {
        values.removeAll()
    }
}

/// A line, area or bar chart of one to six series, drawn with paths (no chart framework).
///
/// The newest sample sits at the trailing edge; `capacity` samples fill the width. When a
/// series gains a sample, the plot slides by one step instead of jumping. The vertical range
/// is `min`/`max` where given and otherwise fitted to the data with some headroom. Without a `height` the plot fills
/// what it is offered. `corner` rounds its bottom corners, for a plot that reaches the edges of its tile.
struct SeriesChart: View {
    private let label: String?
    private let series: [ChartSeries]
    private let style: ChartStyle
    private let fixedMin: Double?
    private let fixedMax: Double?
    private let unit: String?
    private let capacity: Int
    private let height: CGFloat?
    private let corner: CGFloat
    private let showsReadout: Bool
    var isDecorative: Bool = false
    private let format: ((Double) -> String)?

    init(_ label: String? = nil, series: [ChartSeries], style: ChartStyle = .line, min: Double? = nil,
         max: Double? = nil, unit: String? = nil, capacity: Int = 60, height: CGFloat? = 56, corner: CGFloat = 0,
         showsReadout: Bool = true, isDecorative: Bool = false, format: ((Double) -> String)? = nil) {
        self.label = label
        self.series = series
        self.style = style
        fixedMin = min
        fixedMax = max
        self.unit = unit
        self.capacity = Swift.max(2, capacity)
        self.height = height
        self.corner = corner
        self.showsReadout = showsReadout
        self.isDecorative = isDecorative
        self.format = format
    }

    var body: some View {
        let readouts = (showsReadout || !isDecorative) ? makeReadouts() : []
        VStack(alignment: .leading, spacing: 6) {
            if label != nil || showsReadout {
                header(readouts: readouts)
            }
            plot
                .frame(maxHeight: .infinity)
                .frame(height: height)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityHidden(isDecorative)
        .accessibilityLabel(isDecorative ? "" : (label ?? String(localized: "Chart")))
        .accessibilityValue(isDecorative ? "" : readouts.map { [$0.label, $0.text].compactMap { $0 }.joined(separator: " ") }.joined(separator: ", "))
    }

    private func header(readouts: [(label: String?, tint: Color, text: String)]) -> some View {
        HStack(spacing: 10) {
            if let label {
                Text(label).font(.tileTitle).foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            if showsReadout {
                ForEach(Array(readouts.enumerated()), id: \.offset) { _, readout in
                    HStack(spacing: 4) {
                        if series.count > 1 {
                            Circle().fill(readout.tint).frame(width: 6, height: 6)
                        }
                        if let seriesLabel = readout.label, series.count > 1 {
                            Text(seriesLabel).foregroundStyle(.secondary)
                        }
                        Text(readout.text)
                            .monospacedDigit()
                            .tickingValue()
                    }
                    .font(.system(size: 11, weight: .medium))
                    .lineLimit(1)
                }
            }
        }
    }

    private func makeReadouts() -> [(label: String?, tint: Color, text: String)] {
        series.map { item in
            (item.label, item.tint, item.values.last.map(text) ?? "—")
        }
    }

    private func text(_ value: Double) -> String {
        format?(value) ?? formatNumber(value, unit: unit)
    }

    private var plot: some View {
        ZStack(alignment: .bottom) {
            // Bars stand on a row of ticks of their own, where there is no sample yet too, and a tile has its edge.
            if style != .bar, corner == 0 { Hairline().opacity(0.6) }
            PlotLayers(series: series, style: style, capacity: capacity, fixedMin: fixedMin, fixedMax: fixedMax, corner: corner)
                // A chart is only looked at: clicks belong to the tile or row it sits in.
                .allowsHitTesting(false)
            if !isDecorative, series.allSatisfy(\.values.isEmpty) {
                Text("No data yet")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }
}

// MARK: Plot

/// What a plot draws: the samples of every series, oldest first, and where they go.
struct PlotData: Equatable {
    var values: [[Double]] = []
    /// Per series, the sample that just left the plot on the left, drawn while it slides out.
    var carried: [Double?] = []
    var style = ChartStyle.line
    var capacity = 2
    var fixedMin: Double?
    var fixedMax: Double?

    /// Whether `new` is `old` plus one sample at the end (and possibly minus the oldest): the plot
    /// then slides by one step. Anything else is other data and is drawn in place.
    static func isAppend(_ old: [Double], _ new: [Double]) -> Bool {
        if new.count == old.count + 1 { return new.dropLast().elementsEqual(old) }
        if new.count == old.count, !new.isEmpty { return new.dropLast().elementsEqual(old.dropFirst()) }
        return false
    }

    /// Takes new samples. Returns whether they continue the old ones by one step; the samples that
    /// dropped out on the left are then carried, so the lines do not end short while they slide.
    mutating func advance(to new: [[Double]]) -> Bool {
        defer { values = new }
        guard let before = values.first, let after = new.first, Self.isAppend(before, after) else {
            carried = []
            return false
        }
        carried = values.map { before.count == after.count ? $0.first : nil }
        return true
    }

    /// The vertical range: `fixedMin`/`fixedMax` where given, otherwise fitted with some headroom.
    var range: ClosedRange<Double> {
        let fixedLow = fixedMin.flatMap { $0.isFinite ? $0 : nil }
        let fixedHigh = fixedMax.flatMap { $0.isFinite ? $0 : nil }
        var minValue: Double?
        var maxValue: Double?
        if fixedLow == nil || fixedHigh == nil {
            for series in values {
                for sample in series where sample.isFinite {
                    if let current = minValue {
                        if sample < current { minValue = sample }
                    } else {
                        minValue = sample
                    }
                    if let current = maxValue {
                        if sample > current { maxValue = sample }
                    } else {
                        maxValue = sample
                    }
                }
            }
            for sample in carried {
                guard let sample, sample.isFinite else { continue }
                if let current = minValue {
                    if sample < current { minValue = sample }
                } else {
                    minValue = sample
                }
                if let current = maxValue {
                    if sample > current { maxValue = sample }
                } else {
                    maxValue = sample
                }
            }
        }
        var low = fixedLow ?? minValue ?? 0
        var high = fixedHigh ?? maxValue ?? 1
        if high <= low {
            let pad = Swift.max(abs(high) * 0.1, 1)
            if fixedLow == nil, (low - pad).isFinite { low -= pad }
            if fixedHigh == nil || high <= low {
                let candidate = low + 2 * pad
                if candidate.isFinite { high = candidate }
            }
        } else {
            let span = high - low
            if span.isFinite {
                let pad = span * 0.12
                if fixedLow == nil, (low - pad).isFinite {
                    low = (low >= 0 && low - pad < 0) ? 0 : low - pad
                }
                if fixedHigh == nil, (high + pad).isFinite {
                    high += pad
                }
            }
        }
        // Bars need a baseline inside the range.
        if style == .bar, fixedLow == nil, low > 0 { low = 0 }
        guard low.isFinite, high.isFinite, low <= high else { return 0...1 }
        return low...high
    }

    /// The distance between two samples in a plot `width` wide: bars occupy slots, lines end exactly on
    /// the edges.
    func step(width: CGFloat) -> CGFloat {
        width / CGFloat(style == .bar ? capacity : capacity - 1)
    }

    /// Where the samples of series `index` go in `rect`: the newest at the trailing edge, older ones one
    /// step left each, the carried sample one step before the first.
    func points(ofSeries index: Int, in rect: CGRect) -> [CGPoint] {
        points(ofSeries: index, in: rect, range: range)
    }

    /// Same as `points(ofSeries:in:)`, reusing a precomputed vertical `range`.
    func points(ofSeries index: Int, in rect: CGRect, range: ClosedRange<Double>) -> [CGPoint] {
        guard values.indices.contains(index) else { return [] }
        let samples = values[index]
        let step = step(width: rect.width)
        let span = Swift.max(range.upperBound - range.lowerBound, .ulpOfOne)
        guard range.lowerBound.isFinite, span.isFinite else { return [] }
        let barOffset: CGFloat = style == .bar ? step / 2 : 0
        func point(_ position: Int, _ value: Double) -> CGPoint? {
            guard value.isFinite else { return nil }
            let fraction = (value - range.lowerBound) / span
            guard fraction.isFinite else { return nil }
            return CGPoint(x: rect.maxX - CGFloat(samples.count - 1 - position) * step - barOffset,
                           y: rect.maxY - CGFloat(fraction) * rect.height)
        }
        let carriedSample = index < carried.count ? carried[index] : nil
        var result: [CGPoint] = []
        result.reserveCapacity(samples.count + (carriedSample == nil ? 0 : 1))
        if let carriedSample, let pt = point(-1, carriedSample) {
            result.append(pt)
        }
        for i in samples.indices {
            if let pt = point(i, samples[i]) {
                result.append(pt)
            }
        }
        return result
    }

    /// The line through the samples of a series; `closed` down to the bottom edge for the area under it.
    func line(ofSeries index: Int, in rect: CGRect, closed: Bool = false) -> CGPath {
        line(from: points(ofSeries: index, in: rect, range: range), in: rect, closed: closed)
    }

    /// Builds a line path from precomputed `points`; `closed` adds the baseline edges for an area fill.
    func line(from points: [CGPoint], in rect: CGRect, closed: Bool = false) -> CGMutablePath {
        let path = CGMutablePath()
        guard let first = points.first, let last = points.last else { return path }
        path.addCurve(through: points)
        if closed {
            path.addLine(to: CGPoint(x: last.x, y: rect.maxY))
            path.addLine(to: CGPoint(x: first.x, y: rect.maxY))
            path.closeSubpath()
        }
        return path
    }

    /// One bar per sample; the series of a chart stand side by side within a step.
    func bars(ofSeries index: Int, in rect: CGRect) -> CGPath {
        let range = range
        return bars(ofSeries: index, from: points(ofSeries: index, in: rect, range: range), in: rect, range: range)
    }

    /// A tick two points high for each step of the plot, as wide as the bars of one step together.
    func feet(in rect: CGRect) -> CGPath {
        let step = step(width: rect.width), width = barsWidth(step: step)
        let path = CGMutablePath()
        for index in 0..<capacity {
            path.addRect(CGRect(x: rect.minX + (CGFloat(index) + 0.5) * step - width / 2, y: rect.maxY - 2, width: width, height: 2))
        }
        return path
    }

    /// The bars of one series are the ticks of a gauge, each as tall as its sample; two or more need the room.
    private func barsWidth(step: CGFloat) -> CGFloat {
        values.count > 1 ? step * 0.72 : step * (TickScale.tick / (TickScale.tick + TickScale.gap))
    }

    /// Builds bar paths from precomputed `points` and `range`.
    func bars(ofSeries index: Int, from points: [CGPoint], in rect: CGRect, range: ClosedRange<Double>) -> CGPath {
        let step = step(width: rect.width), slots = CGFloat(values.count)
        let groupWidth = barsWidth(step: step)
        let width = Swift.max(1, groupWidth / slots - (slots > 1 ? 1 : 0))
        let zero = Swift.min(Swift.max(0, range.lowerBound), range.upperBound)
        let baseline = rect.maxY - CGFloat((zero - range.lowerBound) / Swift.max(range.upperBound - range.lowerBound, .ulpOfOne)) * rect.height
        let path = CGMutablePath()
        for point in points {
            let bar = CGRect(x: point.x - groupWidth / 2 + CGFloat(index) * (groupWidth / slots), y: Swift.min(point.y, baseline),
                             width: width, height: Swift.max(abs(baseline - point.y), 1))
            let corner = Swift.min(2, width / 2, bar.height / 2)
            path.addRoundedRect(in: bar, cornerWidth: corner, cornerHeight: corner)
        }
        return path
    }
}

extension CGMutablePath {
    /// A smooth line through points from left to right that never swings past them (a monotone cubic): between two
    /// samples it stays between their values, so it shows no peak that was not measured.
    func addCurve(through points: [CGPoint]) {
        guard let first = points.first else { return }
        move(to: first)
        guard points.count > 2 else { return addLines(between: points) }
        let slopes = zip(points, points.dropFirst()).map { ($1.y - $0.y) / Swift.max($1.x - $0.x, .ulpOfOne) }
        func tangent(_ index: Int) -> CGFloat {
            guard index > 0 else { return slopes[0] }
            guard index < slopes.count else { return slopes[slopes.count - 1] }
            let before = slopes[index - 1], after = slopes[index]
            return before * after > 0 ? 2 * before * after / (before + after) : 0
        }
        for index in slopes.indices {
            let from = points[index], to = points[index + 1], third = (to.x - from.x) / 3
            addCurve(to: to, control1: CGPoint(x: from.x + third, y: from.y + tangent(index) * third),
                     control2: CGPoint(x: to.x - third, y: to.y - tangent(index + 1) * third))
        }
    }
}

/// The plot of a `SeriesChart` as Core Animation layers, so that the slide of an arriving sample is run
/// by the render server. SwiftUI would drive it from this process, a transaction per frame: with two
/// sparklines sliding for half of every second, the open panel never came to rest.
private struct PlotLayers: NSViewRepresentable, Equatable {
    let series: [ChartSeries]
    let style: ChartStyle
    let capacity: Int
    let fixedMin: Double?
    let fixedMax: Double?
    let corner: CGFloat

    func makeNSView(context: Context) -> PlotView {
        PlotView()
    }

    func updateNSView(_ view: PlotView, context: Context) {
        let moves = !context.environment.accessibilityReduceMotion
        view.corner = corner
        view.show(series.map(\.values), tints: series.map { NSColor($0.tint) }, style: style, capacity: capacity,
                  fixedMin: fixedMin, fixedMax: fixedMax, slides: moves)
        if moves { view.trace(openedAt: context.environment.panelOpenedAt) }
    }
}

private final class PlotView: NSView {
    /// The layers of one series: the line or bars, and the gradient under an area's line.
    private struct Marks {
        let shape = CAShapeLayer()
        let area = CAGradientLayer()
        let areaShape = CAShapeLayer()

        init() {
            shape.lineWidth = 1.75
            shape.lineCap = .round
            shape.lineJoin = .round
            area.mask = areaShape
        }
    }

    private var data = PlotData()
    private var tints: [NSColor] = []
    private var marks: [Marks] = []
    private var lastDrawnSize: CGSize = .zero
    private var slideGeneration: UInt64 = 0
    /// Holds every mark and slides as a whole. It reaches one step beyond the view's leading edge,
    /// where the carried samples are drawn until they have slid out.
    private let canvas = CALayer()
    /// The foot of every bar there is room for, under a bar chart; it stays while the bars slide.
    private let feet = CAShapeLayer()
    /// The radius of the bottom corners.
    var corner: CGFloat = 0 {
        didSet { if corner != oldValue { layer?.cornerRadius = corner } }
    }
    /// The opening of the panel the lines were last traced for, and whether they still have to be.
    private var openedAt: TimeInterval = 0
    private var isDue = false

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = true
        layer?.cornerCurve = .continuous
        // The view is flipped, so its bottom is where y is greatest.
        layer?.maskedCorners = [.layerMinXMaxYCorner, .layerMaxXMaxYCorner]
        layer?.addSublayer(feet)
        layer?.addSublayer(canvas)
    }

    required init?(coder: NSCoder) {
        fatalError("not used from a nib")
    }

    // Top-left origin, like the SwiftUI views around it.
    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    func show(_ values: [[Double]], tints: [NSColor], style: ChartStyle, capacity: Int, fixedMin: Double?, fixedMax: Double?,
              slides: Bool) {
        let valuesChanged = values != data.values
        let styleOrCapacityChanged = style != data.style || capacity != data.capacity
        guard valuesChanged || styleOrCapacityChanged || fixedMin != data.fixedMin
                || fixedMax != data.fixedMax || tints != self.tints else { return }
        var next = data
        next.style = style
        next.capacity = capacity
        next.fixedMin = fixedMin
        next.fixedMax = fixedMax
        let continues: Bool
        if valuesChanged {
            continues = next.advance(to: values)
        } else {
            continues = false
            if styleOrCapacityChanged {
                next.carried = []
            }
        }
        let animatesSlide = continues && slides && bounds.width > 0
        let stepBefore = data.step(width: bounds.width)
        if !animatesSlide {
            canvas.removeAnimation(forKey: "slide")
            if !next.carried.isEmpty {
                next.carried = []
            }
        }
        data = next
        self.tints = tints
        slideGeneration &+= 1
        let gen = slideGeneration
        draw()
        trace()
        if animatesSlide {
            CATransaction.begin()
            CATransaction.setCompletionBlock { [weak self] in
                guard let self, self.slideGeneration == gen, !self.data.carried.isEmpty else { return }
                let rangeBefore = self.data.range
                self.data.carried = []
                if self.data.range != rangeBefore {
                    self.draw()
                }
            }
            let slide = CABasicAnimation(keyPath: "transform")
            slide.fromValue = NSValue(caTransform3D: arrival(from: stepBefore))
            slide.toValue = NSValue(caTransform3D: CATransform3DIdentity)
            slide.duration = 0.55
            slide.timingFunction = CAMediaTimingFunction(name: .easeOut)
            canvas.add(slide, forKey: "slide")
            CATransaction.commit()
        }
    }

    /// Where the canvas was before the newest sample came: one step further right, and wider when the plot shows one
    /// sample more than it did (`TileChart`).
    private func arrival(from stepBefore: CGFloat) -> CATransform3D {
        let step = data.step(width: bounds.width)
        let scale = step > 0 && stepBefore > 0 ? stepBefore / step : 1
        // The trailing edge goes one old step out of the view; everything else keeps its distance to it, scaled.
        let centre = canvas.position.x
        let shift = bounds.width + stepBefore - scale * bounds.width - centre * (1 - scale)
        return CATransform3DConcat(CATransform3DMakeScale(scale, 1, 1), CATransform3DMakeTranslation(shift, 0, 0))
    }

    override func layout() {
        super.layout()
        guard bounds.size != lastDrawnSize, !bounds.isEmpty else { return }
        canvas.removeAnimation(forKey: "slide")
        draw()
        trace()
    }

    /// Draws the lines from their start to their end once for the panel's opening at `openedAt`, as soon as there are any.
    func trace(openedAt: TimeInterval) {
        guard openedAt != self.openedAt else { return }
        self.openedAt = openedAt
        isDue = CACurrentMediaTime() - openedAt < 0.6
        trace()
    }

    private func trace() {
        guard isDue, !bounds.isEmpty, data.values.contains(where: { $0.count > 1 }) else { return }
        isDue = false
        guard data.style != .bar else { return }
        for mark in marks {
            let line = CABasicAnimation(keyPath: "strokeEnd")
            line.fromValue = 0
            line.toValue = 1
            line.duration = 0.9
            line.timingFunction = CAMediaTimingFunction(controlPoints: 0.16, 1, 0.3, 1)
            mark.shape.add(line, forKey: "trace")
            let area = CABasicAnimation(keyPath: "opacity")
            area.fromValue = 0
            area.toValue = 1
            area.duration = 0.7
            mark.area.add(area, forKey: "trace")
        }
    }

    // Colours are resolved for the appearance, shapes rendered for the screen's scale.
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        draw()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        draw()
    }

    private func draw() {
        // Layers that back no view animate every change by themselves; these changes are the data.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        lastDrawnSize = bounds.size

        while marks.count < data.values.count {
            let added = Marks()
            canvas.addSublayer(added.area)
            canvas.addSublayer(added.shape)
            marks.append(added)
        }
        for removed in marks.dropFirst(data.values.count) {
            removed.area.removeFromSuperlayer()
            removed.shape.removeFromSuperlayer()
        }
        marks.removeLast(marks.count - data.values.count)

        let range = data.range
        let step = bounds.width > 0 ? data.step(width: bounds.width) : 0
        canvas.frame = CGRect(x: -step, y: 0, width: bounds.width + step, height: bounds.height)
        let rect = CGRect(x: step, y: 0, width: bounds.width, height: bounds.height)
        let scale = window?.backingScaleFactor ?? 2
        feet.isHidden = data.style != .bar
        feet.frame = bounds
        feet.contentsScale = scale
        if data.style == .bar { feet.path = data.feet(in: bounds) }
        effectiveAppearance.performAsCurrentDrawingAppearance {
            feet.fillColor = NSColor.labelColor.withAlphaComponent(0.16).cgColor
            for (index, mark) in marks.enumerated() {
                let tint = index < tints.count ? tints[index] : .controlAccentColor
                mark.shape.frame = canvas.bounds
                mark.shape.contentsScale = scale
                mark.area.frame = canvas.bounds
                mark.area.contentsScale = scale
                mark.areaShape.frame = canvas.bounds
                mark.areaShape.contentsScale = scale
                mark.area.isHidden = data.style != .area
                let points = data.points(ofSeries: index, in: rect, range: range)
                switch data.style {
                case .bar:
                    mark.shape.path = data.bars(ofSeries: index, from: points, in: rect, range: range)
                    mark.shape.fillColor = tint.cgColor
                    mark.shape.strokeColor = nil
                case .line, .area:
                    let linePath = data.line(from: points, in: rect)
                    mark.shape.path = linePath
                    mark.shape.fillColor = nil
                    mark.shape.strokeColor = tint.cgColor
                    if data.style == .area {
                        let strength = data.values.count > 1 ? 0.34 : 0.48
                        mark.area.colors = [tint.withAlphaComponent(strength).cgColor, tint.withAlphaComponent(0.03).cgColor]
                        if let first = points.first, let last = points.last, let areaPath = linePath.mutableCopy() {
                            areaPath.addLine(to: CGPoint(x: last.x, y: rect.maxY))
                            areaPath.addLine(to: CGPoint(x: first.x, y: rect.maxY))
                            areaPath.closeSubpath()
                            mark.areaShape.path = areaPath
                        } else {
                            mark.areaShape.path = linePath
                        }
                    }
                }
            }
        }
    }
}
