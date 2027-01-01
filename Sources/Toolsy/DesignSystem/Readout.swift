import SwiftUI

/// The face the large figures of the panel are set in; the user chooses one for all of them.
enum FigureStyle: String, Codable, CaseIterable, Sendable {
    /// Wide figures, as on the face of a watch.
    case wide
    case plain, rounded, mono, serif

    /// `size` is that of the plain face. The others are set so that a reading takes about the same room in each.
    func font(_ size: CGFloat, weight: Font.Weight? = nil) -> Font {
        switch self {
        case .wide: .system(size: size * 0.86, weight: weight ?? .regular).width(.expanded).monospacedDigit()
        case .plain: .system(size: size, weight: weight ?? .semibold).monospacedDigit()
        case .rounded: .system(size: size, weight: weight ?? .semibold, design: .rounded).monospacedDigit()
        case .mono: .system(size: size * 0.88, weight: weight ?? .medium, design: .monospaced)
        case .serif: .system(size: size * 1.04, weight: weight ?? .regular, design: .serif).monospacedDigit()
        }
    }

    /// The room a face leaves before the ink of a figure, which is much for a 1 as wide as the others: a line of large
    /// figures that starts with one would stand to the right of the text above it.
    func bearing(before first: Character?, size: CGFloat) -> CGFloat {
        let isOne = first == "1"
        let share: CGFloat = switch self {
        case .wide: isOne ? 0.155 : 0.04
        case .plain: isOne ? 0.12 : 0.045
        case .rounded: isOne ? 0.11 : 0.045
        case .mono: isOne ? 0.07 : 0.055
        case .serif: isOne ? 0.1 : 0.045
        }
        return size * share
    }

    /// Large figures are set tighter than text.
    func tracking(_ size: CGFloat) -> CGFloat {
        switch self {
        case .wide: -size * 0.036
        case .plain, .rounded: -size * 0.025
        case .mono: -size * 0.06
        case .serif: -size * 0.015
        }
    }
}

extension EnvironmentValues {
    @Entry var figureStyle = FigureStyle.plain
}

/// One reading of a tile: a text whose figures are large and whose units are small, as on the dial of an instrument
/// ("11.3 GB", "1 h 5 min", "DE · 42 ms"). A text that is no reading (a mod may show any) is set plain. A `symbol` before
/// it says which of several readings it is, in the colour of its line in the chart.
struct Readout: View {
    let text: String
    var symbol: String?
    var tint: Color?
    /// The size of the figures in the plain face.
    var size: CGFloat = 26
    /// The unit goes under its figure, as on a dial.
    var isStacked = false
    @Environment(\.figureStyle) private var figures

    var body: some View {
        if let reading = Reading(text) {
            if isStacked, reading.runs.count <= 2 {
                stacked(reading)
            } else {
                line(reading)
            }
        } else {
            // A word needs no such size to be read at a glance.
            FittedText(text, size: Swift.min(size * 0.58, 19))
                .tickingValue()
        }
    }

    private func line(_ reading: Reading) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            if let symbol {
                SymbolImage(symbol)
                    .font(.system(size: max(9, size * 0.42), weight: .bold))
                    .foregroundStyle(tint ?? .secondary)
            }
            if let lead = reading.lead { small(lead) }
            Text(label(reading.runs, isClose: reading.isLong))
                .lineLimit(1)
                .minimumScaleFactor(0.45)
                .tickingValue()
                .padding(.leading, reading.isLong || symbol != nil ? 0 : -figures.bearing(before: reading.runs.first?.text.first, size: size))
        }
    }

    private func stacked(_ reading: Reading) -> some View {
        VStack(spacing: 0) {
            if let lead = reading.lead { small(lead) }
            Text(label(Array(reading.runs.prefix(1))))
                .minimumScaleFactor(0.5)
                .padding(.leading, -figures.bearing(before: reading.runs.first?.text.first, size: size))
            if reading.runs.count == 2 { small(reading.runs[1].text) }
        }
        .lineLimit(1)
        .tickingValue()
    }

    private func small(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11, weight: .semibold))
            .tileSecondary()
            .lineLimit(1)
    }

    private func label(_ runs: [Reading.Run], isClose: Bool = false) -> AttributedString {
        var label = AttributedString()
        for run in runs {
            // Thin spaces around a unit: at the figures' size the word space of "11.3 GB" would tear the reading apart.
            var piece = AttributedString(run.isFigure ? run.text : "\u{2009}\(run.text)\u{2009}")
            if run.isFigure {
                piece.font = isClose ? .system(size: size * 0.9, weight: .medium).width(.condensed).monospacedDigit() : figures.font(size)
                piece.tracking = isClose ? 0 : figures.tracking(size)
            } else {
                piece.font = figures == .wide && !isClose ? .system(size: max(size * 0.38, 10), weight: .semibold).width(.expanded)
                    : .system(size: max(size * 0.44, 11), weight: .semibold)
                piece.foregroundColor = .secondary
            }
            label += piece
        }
        return label
    }
}

/// A text cut into its figures and what stands between them.
nonisolated struct Reading: Equatable {
    struct Run: Equatable {
        var text: String
        var isFigure: Bool
    }

    /// A short word before the first figure ("DE" of "DE · 42 ms").
    var lead: String?
    /// From the first figure on.
    var runs: [Run]

    static let longestLead = 12

    /// Longer than a measured value, as an address is: such figures are set close. It goes by the text and not by the room
    /// there is, or figures that change every second would change their face too.
    var isLong: Bool { runs[0].text.count > 8 }

    /// Nil for a text that is no reading: one without a figure, or whose figure follows words and has no unit after it
    /// ("Wi-Fi 6").
    init?(_ text: String) {
        var runs = Self.runs(of: text)
        guard let first = runs.first else { return nil }
        if !first.isFigure {
            guard runs.count > 2, !runs[2].isFigure, first.text.count <= Self.longestLead else { return nil }
            lead = first.text.trimmingCharacters(in: CharacterSet(charactersIn: " ·•—–-:,|"))
            runs.removeFirst()
        }
        self.runs = runs
    }

    /// `text` cut up, without the spaces around the pieces. Marks inside a figure ("28:14", "11,3", "1 024") belong to it.
    static func runs(of text: String) -> [Run] {
        let characters = Array(text.trimmingCharacters(in: .whitespaces))
        var runs: [Run] = []
        for (index, character) in characters.enumerated() {
            let next = index + 1 < characters.count ? characters[index + 1] : nil
            let isInside = next?.isNumber == true && (runs.isEmpty ? "-−+".contains(character)
                : runs.last?.isFigure == true && (".,:/".contains(character) || character.isWhitespace))
            let isFigure = character.isNumber || isInside
            if runs.last?.isFigure == isFigure {
                runs[runs.count - 1].text.append(character)
            } else {
                runs.append(Run(text: String(character), isFigure: isFigure))
            }
        }
        return runs.compactMap { run in
            let text = run.isFigure ? run.text : run.text.trimmingCharacters(in: .whitespaces)
            return text.isEmpty ? nil : Run(text: text, isFigure: run.isFigure)
        }
    }
}

/// A line of text that grows narrower where it does not fit: its letters are set condensed before the line is made
/// smaller or cut short, so texts of different length side by side keep one size.
struct FittedText: View {
    private let text: String
    private let size: CGFloat
    private let weight: Font.Weight

    init(_ text: String, size: CGFloat, weight: Font.Weight = .semibold) {
        self.text = text
        self.size = size
        self.weight = weight
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            line(.standard).fixedSize()
            line(.condensed).fixedSize()
            line(.condensed, scale: 0.86).fixedSize()
            line(.compressed, scale: 0.86).minimumScaleFactor(0.8)
        }
    }

    private func line(_ width: Font.Width, scale: CGFloat = 1) -> some View {
        // Letters set closer look bolder, so they are set a little lighter.
        Text(text)
            .font(.system(size: size * scale, weight: width == .standard || weight != .semibold ? weight : .medium).width(width))
            .lineLimit(1)
    }
}
