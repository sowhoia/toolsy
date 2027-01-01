import AppKit
import SwiftUI

/// The instrument of Toolsy: one graduated scale from nothing to full that everything of the Mac which can run out is read
/// off, a needle each. The marks of the scale swell towards a needle and take its light, so that where the needles stand is
/// seen before anything is read.
///
/// The whole of it, names included, is Core Animation, so that a needle on its way to the next reading costs this process
/// nothing (see `GaugeFill`).
struct InstrumentScale: NSViewRepresentable, Equatable {
    struct Needle: Equatable {
        /// Stands under the needle.
        var name: String
        /// 0...1; nil until it has been read.
        var fraction: Double?
        /// The colour of the text for a reading that is as it should be.
        var tint: Color
    }

    let needles: [Needle]

    /// How tall the scale is, and how much the line with the names adds.
    static let height: CGFloat = 38
    static let nameHeight: CGFloat = 20

    func makeNSView(context: Context) -> InstrumentScaleView {
        InstrumentScaleView()
    }

    func updateNSView(_ view: InstrumentScaleView, context: Context) {
        let environment = context.environment
        // The view draws in the appearance of the tile it lies on, which may be the inverse of the panel's.
        view.follow(environment.colorScheme)
        view.show(needles, openedAt: environment.panelOpenedAt, animated: !environment.accessibilityReduceMotion)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: InstrumentScaleView, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 320, height: Self.height + Self.nameHeight)
    }
}

/// The geometry of the scale, apart from its drawing.
nonisolated enum InstrumentRuler {
    /// One mark for each percent, both ends included.
    static let marks = 101
    /// How many percents away a needle still lifts a mark.
    static let reach = 7.0
    /// Where a needle waits that has not been read: too far before the scale to lift any of its marks.
    static let unread = -0.2

    /// How far each mark is lifted towards its needles, from 0 to 1.
    static func lifts(_ fractions: [Double]) -> [Double] {
        (0..<marks).map { mark in
            fractions.reduce(0) { lift, fraction in
                let distance = (Double(mark) - fraction * 100) / reach
                return max(lift, exp(-distance * distance * 2))
            }
        }
    }

    /// Where the middle of each name goes for it to stand under its needle: names that would touch give way to both sides,
    /// and none leaves the scale.
    static func places(for middles: [CGFloat], widths: [CGFloat], spacing: CGFloat, in width: CGFloat) -> [CGFloat] {
        let order = order(middles)
        guard let first = order.first, let last = order.last else { return [] }
        // How far behind the first name each one stands at least. Without that every name only has to stay behind the one
        // before it, and those that do not share the middle of where they want to be.
        var rooms: [CGFloat] = [0]
        for (before, index) in zip(order, order.dropFirst()) {
            rooms.append(rooms[rooms.count - 1] + (widths[before] + widths[index]) / 2 + spacing)
        }
        var groups: [(place: CGFloat, count: CGFloat)] = []
        for (index, room) in zip(order, rooms) {
            var group = (place: middles[index] - room, count: CGFloat(1))
            while let before = groups.last, before.place > group.place {
                groups.removeLast()
                let count = before.count + group.count
                group = ((before.place * before.count + group.place * group.count) / count, count)
            }
            groups.append(group)
        }
        let least = widths[first] / 2, most = max(least, width - widths[last] / 2 - (rooms.last ?? 0))
        var places = middles
        let shared = groups.flatMap { Array(repeating: min(max($0.place, least), most), count: Int($0.count)) }
        for (position, index) in order.enumerated() { places[index] = shared[position] + rooms[position] }
        return places
    }

    /// How many heads lower than the others each needle ends, for no two heads to run into one another.
    static func levels(for places: [CGFloat], clearance: CGFloat) -> [Int] {
        var levels = places.map { _ in 0 }
        /// The last needle that ends at each level.
        var last: [CGFloat] = []
        for index in order(places) {
            let level = last.firstIndex { places[index] - $0 >= clearance } ?? last.count
            if level == last.count { last.append(places[index]) } else { last[level] = places[index] }
            levels[index] = level
        }
        return levels
    }

    /// The needles from the first on the scale to the last.
    static func order(_ places: [CGFloat]) -> [Int] {
        places.indices.sorted { (places[$0], $0) < (places[$1], $1) }
    }

    /// Fast at first, then settling: the curve every gauge of the panel comes up on.
    static func ease(_ time: Double) -> Double {
        1 - pow(1 - min(max(time, 0), 1), 4)
    }
}

final class InstrumentScaleView: NSView {
    /// What belongs to one needle: the light on the marks around it, itself, and its name.
    private final class Parts {
        let light = CAShapeLayer()
        let window = CAGradientLayer()
        let needle = CALayer()
        let head = CALayer()
        let name = CATextLayer()
        var nameWidth: CGFloat = 0

        init() {
            light.fillColor = nil
            light.mask = window
            window.startPoint = CGPoint(x: 0, y: 0.5)
            window.endPoint = CGPoint(x: 1, y: 0.5)
            window.colors = [NSColor.clear.cgColor, NSColor.black.cgColor, NSColor.clear.cgColor]
            name.alignmentMode = .center
            name.truncationMode = .none
        }

        var layers: [CALayer] { [light, needle, head, name] }
    }

    private let marks = CAShapeLayer()
    private var parts: [Parts] = []
    private var needles: [InstrumentScale.Needle] = []
    /// Where the needles are drawn, which is behind `needles` while the view has no size.
    private var shown: [Double] = []
    /// How far under the top of the scale each needle ends.
    private var drops: [CGFloat] = []
    private var laidOutSize = CGSize.zero
    private var openedAt: TimeInterval = 0
    private var isDue = false

    private static let markWidth: CGFloat = 1.25
    private static let needleWidth: CGFloat = 2.5
    private static let headSize: CGFloat = 7
    private static let font = NSFont.systemFont(ofSize: 11, weight: .medium)

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        marks.fillColor = nil
        layer?.addSublayer(marks)
    }

    required init?(coder: NSCoder) {
        fatalError("not used from a nib")
    }

    override var isFlipped: Bool { true }

    // Only looked at: clicks belong to what the scale lies on.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func follow(_ scheme: ColorScheme) {
        let name: NSAppearance.Name = scheme == .dark ? .darkAqua : .aqua
        if appearance?.name != name { appearance = NSAppearance(named: name) }
    }

    func show(_ needles: [InstrumentScale.Needle], openedAt: TimeInterval, animated: Bool) {
        var opens = false
        if openedAt != self.openedAt {
            self.openedAt = openedAt
            opens = animated && CACurrentMediaTime() - openedAt < 0.6
            isDue = opens
        }
        guard opens || needles != self.needles else { return }
        let looksChanged = needles.map(\.tint) != self.needles.map(\.tint) || needles.map(\.name) != self.needles.map(\.name)
        self.needles = needles
        if looksChanged { dress() }
        move(animated: animated)
    }

    override func layout() {
        super.layout()
        guard bounds.size != laidOutSize else { return }
        laidOutSize = bounds.size
        dress()
        move(animated: isDue)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        dress()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        dress()
    }

    // MARK: Looks

    /// Colours, names and the parts that keep their place.
    private func dress() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        while parts.count < needles.count {
            let part = Parts()
            part.layers.forEach { layer?.addSublayer($0) }
            parts.append(part)
        }
        while parts.count > needles.count { parts.removeLast().layers.forEach { $0.removeFromSuperlayer() } }

        let scale = window?.backingScaleFactor ?? 2
        effectiveAppearance.performAsCurrentDrawingAppearance {
            marks.contentsScale = scale
            marks.lineWidth = Self.markWidth
            marks.strokeColor = NSColor.labelColor.withAlphaComponent(0.26).cgColor
            for (part, needle) in zip(parts, needles) {
                let tint = NSColor(needle.tint).cgColor
                part.light.contentsScale = scale
                part.light.lineWidth = Self.markWidth
                part.light.strokeColor = tint
                part.needle.backgroundColor = tint
                part.needle.cornerRadius = Self.needleWidth / 2
                part.head.backgroundColor = tint
                part.head.cornerRadius = Self.headSize / 2
                part.name.contentsScale = scale
                part.name.font = Self.font
                part.name.fontSize = Self.font.pointSize
                part.name.foregroundColor = NSColor.secondaryLabelColor.cgColor
                part.name.string = needle.name
                part.nameWidth = ceil((needle.name as NSString).size(withAttributes: [.font: Self.font]).width) + 2
            }
        }
    }

    // MARK: Needles

    private func move(animated: Bool) {
        guard bounds.width > 0, needles.contains(where: { $0.fraction != nil }) else { return }
        let target = needles.map { $0.fraction.map { min(max($0, 0), 1) } ?? InstrumentRuler.unread }
        let comesUp = isDue || shown.count != target.count
        // A needle that has just been read comes from the beginning of the scale, not from before it.
        let start = target.indices.map { target[$0] < 0 ? target[$0] : comesUp ? 0 : max(shown[$0], 0) }
        let duration = comesUp ? 1.1 : 0.55
        shown = target
        let dropsBefore = drops
        let moves = animated && (isDue || !comesUp) && start != target
        isDue = false

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        place(at: target)
        for (part, needle) in zip(parts, needles) {
            part.layers.forEach { $0.isHidden = needle.fraction == nil }
        }
        guard moves else { return }

        // The marks swell where the needle is on its way, not where it will be, so the way is cut into steps.
        let steps = steps(from: start, to: target)
        let times = (0...steps).map { Double($0) / Double(steps) }
        let ways = times.map { time in zip(start, target).map { $0 + ($1 - $0) * InstrumentRuler.ease(time) } }
        let paths = ways.map(path)
        run(on: marks, "path", paths, times, duration)
        let names = [namePlaces(start), namePlaces(target)]
        // Names whose needles pass one another would do so through one another, so they come up again where they belong.
        let changesOrder = InstrumentRuler.order(names[0]) != InstrumentRuler.order(names[1])
        for (index, part) in parts.enumerated() {
            run(on: part.light, "path", paths, times, duration)
            let places = ways.map { position(of: $0[index]) }
            run(on: part.window, "position.x", places, times, duration)
            run(on: part.needle, "position.x", places, times, duration)
            run(on: part.head, "position.x", places, times, duration)
            if !comesUp, dropsBefore[index] != drops[index] {
                let ends = [needleFrame(drop: dropsBefore[index]), needleFrame(drop: drops[index])]
                run(on: part.needle, "bounds.size.height", ends.map(\.height), [0, 1], duration, timing: CAMediaTimingFunction(name: .easeOut))
                run(on: part.needle, "position.y", ends.map(\.midY), [0, 1], duration, timing: CAMediaTimingFunction(name: .easeOut))
                run(on: part.head, "position.y", ends.map(\.minY), [0, 1], duration, timing: CAMediaTimingFunction(name: .easeOut))
            }
            if comesUp || changesOrder {
                // The names wait where the needles will stand.
                run(on: part.name, "opacity", [0, 0, 1], [0, 0.35, 1], duration)
            } else {
                run(on: part.name, "position.x", names.map { $0[index] }, [0, 1], duration, timing: CAMediaTimingFunction(name: .easeOut))
            }
        }
    }

    /// A needle that moves by a percent needs fewer pictures than one that crosses the scale.
    private func steps(from start: [Double], to target: [Double]) -> Int {
        let way = zip(start, target).map { abs($0 - $1) }.max() ?? 0
        return way > 0.2 ? 32 : way > 0.04 ? 14 : 6
    }

    private func run(on layer: CALayer, _ keyPath: String, _ values: [Any], _ times: [Double], _ duration: TimeInterval,
                     timing: CAMediaTimingFunction? = nil) {
        let animation = CAKeyframeAnimation(keyPath: keyPath)
        animation.values = values
        animation.keyTimes = times.map { NSNumber(value: $0) }
        animation.duration = duration
        animation.timingFunction = timing
        layer.add(animation, forKey: keyPath)
    }

    private func place(at fractions: [Double]) {
        let path = path(fractions), names = namePlaces(fractions)
        drops = InstrumentRuler.levels(for: fractions.map(position), clearance: Self.headSize + 1).map { CGFloat($0) * (Self.headSize + 1) }
        marks.frame = bounds
        marks.path = path
        for (index, part) in parts.enumerated() {
            let x = position(of: fractions[index])
            part.light.frame = bounds
            part.light.path = path
            part.window.bounds = CGRect(x: 0, y: 0, width: bounds.width * InstrumentRuler.reach * 2.4 / 100, height: bounds.height)
            part.window.position = CGPoint(x: x, y: bounds.midY)
            let needle = needleFrame(drop: drops[index])
            part.needle.bounds = CGRect(origin: .zero, size: needle.size)
            part.needle.position = CGPoint(x: x, y: needle.midY)
            part.head.bounds = CGRect(x: 0, y: 0, width: Self.headSize, height: Self.headSize)
            part.head.position = CGPoint(x: x, y: needle.minY)
            part.name.bounds = CGRect(x: 0, y: 0, width: part.nameWidth, height: 14)
            part.name.position = CGPoint(x: names[index], y: InstrumentScale.height + 12)
        }
    }

    /// From the middle of its head to the foot of the scale.
    private func needleFrame(drop: CGFloat) -> CGRect {
        let top = Self.headSize / 2 + drop
        return CGRect(x: 0, y: top, width: Self.needleWidth, height: InstrumentScale.height - top)
    }

    /// The scale ends with the view, as the texts beside it do; the head of a needle at its end reaches over it.
    private func position(of fraction: Double) -> CGFloat {
        let edge = Self.markWidth / 2
        return edge + (bounds.width - 2 * edge) * fraction
    }

    private func namePlaces(_ fractions: [Double]) -> [CGFloat] {
        InstrumentRuler.places(for: fractions.map(position), widths: parts.map(\.nameWidth), spacing: 8, in: bounds.width)
    }

    /// The marks, from the line at the foot of the scale up: tens are taller than fives, fives than the rest.
    private func path(_ fractions: [Double]) -> CGPath {
        let path = CGMutablePath(), foot = InstrumentScale.height
        for (mark, lift) in InstrumentRuler.lifts(fractions).enumerated() {
            let rest: CGFloat = mark % 10 == 0 ? 12 : mark % 5 == 0 ? 8.5 : 6
            let x = position(of: Double(mark) / Double(InstrumentRuler.marks - 1))
            path.move(to: CGPoint(x: x, y: foot))
            path.addLine(to: CGPoint(x: x, y: foot - rest - (foot - Self.headSize - 6 - rest) * lift))
        }
        return path
    }
}
