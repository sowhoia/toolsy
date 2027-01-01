import AppKit
import SwiftUI

/// One line for the reason to act, with the full explanation available before acting.
struct AdviceCard<Action: View>: View {
    let title: String
    let words: AdviceWords
    let severity: Advice.Severity
    var disclosure: (expanded: Binding<Bool>, id: String, label: String)?
    @ViewBuilder let action: Action
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 12) {
            if let disclosure {
                Button {
                    withAnimation(Motion.resolve(Motion.gentle, reduceMotion: reduceMotion)) {
                        disclosure.expanded.wrappedValue.toggle()
                    }
                } label: { label }
                .buttonStyle(RowButtonStyle())
                .accessibilityValue(disclosure.expanded.wrappedValue ? String(localized: "Expanded") : String(localized: "Collapsed"))
                .accessibilityHint(disclosure.expanded.wrappedValue
                                   ? String(localized: "Folds the section") : String(localized: "Unfolds the section"))
                .debugAnchor("fold:\(disclosure.label)")
                .debugAnchor("advice-unfold:\(disclosure.id)")
            } else {
                label
            }
            action.fixedSize()
        }
        .padding(.vertical, 3)
    }

    private var label: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text(title)
                    .font(.rowLabel.weight(.semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                if severity != .notice {
                    Circle()
                        .fill(severity == .serious ? StatusLevel.error.color : StatusLevel.warn.color)
                        .frame(width: 6, height: 6)
                        .accessibilityHidden(true)
                }
                if let disclosure {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(disclosure.expanded.wrappedValue ? 90 : 0))
                        .accessibilityHidden(true)
                }
            }
            Text(words.reason)
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .tickingValue()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .multilineTextAlignment(.leading)
        .contentShape(.rect)
        .help("\(title)\n\(words.explanation)")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title). \(words.explanation)")
    }
}

/// A row of an unfolded card: a program, a line about it, its memory, and the small button that ends it.
struct AdviceRow: View, Equatable {
    let icon: NSImage?
    let name: String
    let detail: String
    /// The detail in full, where the row has room only for a part of it.
    var help = ""
    let memory: UInt64?
    /// The process it is about. Another one of the same name is another row's business.
    let process: ProcessKey?
    /// What the button does, for its tooltip and VoiceOver.
    let action: String
    /// The program was asked to end and has not yet.
    let isEnding: Bool
    let anchor: String
    let onEnd: () -> Void

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.name == rhs.name && lhs.detail == rhs.detail && lhs.help == rhs.help && lhs.process == rhs.process
            && lhs.memory.map(Format.memory) == rhs.memory.map(Format.memory) && lhs.icon === rhs.icon
            && lhs.action == rhs.action && lhs.isEnding == rhs.isEnding && lhs.anchor == rhs.anchor
    }

    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 8) {
                ProgramIcon(image: icon)
                VStack(alignment: .leading, spacing: 0) {
                    Text(name)
                        .font(.rowLabel)
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
                Text(memory.map(Format.memory) ?? "—")
                    .font(.rowValue)
                    .foregroundStyle(.secondary)
                    .fixedSize()
                    .tickingValue()
            }
            .help(help)
            .accessibilityElement(children: .combine)
            if isEnding {
                ProgressView()
                    .controlSize(.small)
                    .frame(width: RowEndButton.size, height: RowEndButton.size)
            } else {
                RowEndButton(label: action, action: onEnd)
                    .debugAnchor(anchor)
            }
        }
        .frame(minHeight: 34)
    }
}
