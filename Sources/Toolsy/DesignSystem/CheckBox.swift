import SwiftUI

/// What a check box shows. `mixed` is for one that stands for several things, only some of which are chosen.
enum CheckState: Equatable, Sendable {
    case off, mixed, on

    /// What a click makes of it. As everywhere on the Mac, "some" becomes "all".
    var isOnAfterClick: Bool { self != .on }
}

/// A round check box of glass: a ring, filled with the accent colour once it is chosen. Click it, or press Space when it
/// has the keyboard focus. Its label is not drawn: it stands beside the row it belongs to, and `label` tells VoiceOver
/// what that is.
struct CheckBox: View {
    private let label: String
    private let hint: String
    private let state: CheckState
    private let set: (Bool) -> Void
    @State private var isHovered = false

    init(_ label: String, hint: String = "", state: CheckState, set: @escaping (Bool) -> Void) {
        self.label = label
        self.hint = hint
        self.state = state
        self.set = set
    }

    /// How far around the circle a click counts.
    private static let reach: CGFloat = 4

    var body: some View {
        Button { set(state.isOnAfterClick) } label: {
            CheckMark(state: state, isHovered: isHovered)
                .padding(Self.reach)
                .contentShape(.circle)
        }
        .buttonStyle(CheckBoxStyle())
        .onHover { isHovered = $0 }
        .accessibilityRepresentation { SpokenCheckBox(label: label, hint: hint, state: state, set: set) }
        .padding(-Self.reach)
    }
}

/// A row that is one big check box: a click anywhere on it chooses it. VoiceOver reads `label` and `hint` instead of the
/// content.
struct CheckRow<Content: View>: View {
    private let label: String
    private let hint: String
    private let isOn: Bool
    private let set: (Bool) -> Void
    private let content: Content

    init(_ label: String, hint: String = "", isOn: Bool, set: @escaping (Bool) -> Void, @ViewBuilder content: () -> Content) {
        self.label = label
        self.hint = hint
        self.isOn = isOn
        self.set = set
        self.content = content()
    }

    var body: some View {
        Button { set(!isOn) } label: {
            HStack(alignment: .firstTextBaseline, spacing: CheckMark.spacing) {
                CheckMark(state: isOn ? .on : .off)
                    .besideRowLabel()
                content
            }
            .contentShape(.rect)
        }
        .buttonStyle(RowButtonStyle())
        .accessibilityRepresentation { SpokenCheckBox(label: label, hint: hint, state: isOn ? .on : .off, set: set) }
    }
}

/// The circle of a check box.
struct CheckMark: View {
    let state: CheckState
    var isHovered = false

    static let size: CGFloat = 20
    /// Between the circle and what stands beside it.
    static let spacing: CGFloat = 10

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let isFilled = state != .off
        ZStack {
            Circle().fill(Color.primary.opacity(isHovered ? 0.1 : 0.03))
            Circle().strokeBorder(Color.primary.opacity(contrast == .increased ? 0.8 : isHovered ? 0.5 : 0.32),
                                  lineWidth: 1.5)
            ZStack {
                Circle().fill(Color.accentColor)
                Circle().fill(LinearGradient(colors: [.white.opacity(0.24), .white.opacity(0)],
                                             startPoint: .top, endPoint: .center))
                if contrast == .increased {
                    Circle().strokeBorder(Color.primary.opacity(0.5), lineWidth: 1)
                } else {
                    GlassRim(shape: Circle(), intensity: 0.7, lineWidth: 0.75)
                }
            }
            .opacity(isFilled ? 1 : 0)
            .brightness(isHovered ? 0.05 : 0)
            // Both symbols are always there, so that the one that goes does not turn into the other while it fades.
            symbol("checkmark", isShown: state == .on)
            symbol("minus", isShown: state == .mixed)
        }
        .frame(width: Self.size, height: Self.size)
        .animation(Motion.fade, value: state)
        .animation(Motion.fade, value: isHovered)
    }

    private func symbol(_ name: String, isShown: Bool) -> some View {
        Image(systemName: name)
            .font(.system(size: 10, weight: .bold))
            .foregroundStyle(Color.accentColor.prefersDarkLabel(in: colorScheme) ? .black : .white)
            .opacity(isShown ? 1 : 0)
    }
}

extension View {
    /// Puts something as tall as a check box in the middle of the first line of a row label beside it, however many lines
    /// follow. The row aligns by `firstTextBaseline`.
    func besideRowLabel() -> some View {
        // Half the height of a capital letter at 13 points.
        alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4.6 }
    }
}

private struct CheckBoxStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        CheckBoxBody(configuration: configuration)
    }

    private struct CheckBoxBody: View {
        let configuration: Configuration
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            configuration.label
                .scaleEffect(configuration.isPressed && !reduceMotion ? 1.12 : 1)
                .opacity(isEnabled ? 1 : 0.45)
                .animation(Motion.liquid, value: configuration.isPressed)
                .contentShape(.focusEffect, .circle)
        }
    }
}

/// What VoiceOver meets in place of the drawing: a real check box, which says "ticked", "unticked" and "mixed" in the
/// user's language.
private struct SpokenCheckBox: View {
    let label: String
    let hint: String
    let state: CheckState
    let set: (Bool) -> Void

    var body: some View {
        // A toggle is mixed when its sources differ. Setting it sets each of them, of which only one has anything to do.
        let sources: [Bool] = switch state {
        case .off: [false]
        case .mixed: [false, true]
        case .on: [true]
        }
        Toggle(label, sources: sources.map(binding), isOn: \.self)
            .accessibilityHint(hint)
    }

    private func binding(_ isOn: Bool) -> Binding<Bool> {
        Binding(get: { isOn }, set: { if $0 != isOn { set($0) } })
    }
}
