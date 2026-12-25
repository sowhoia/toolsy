import AppKit
import SwiftUI

/// One suggestion: what to do, the numbers that speak for it, and below what the card adds, such as the button that does it.
struct AdviceCard<Content: View>: View {
    private let severity: Advice.Severity
    private let symbol: String
    private let title: String
    private let text: String
    private let content: Content

    init(_ title: String, text: String, symbol: String, severity: Advice.Severity, @ViewBuilder content: () -> Content) {
        self.title = title
        self.text = text
        self.symbol = symbol
        self.severity = severity
        self.content = content()
    }

    var body: some View {
        Tile {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 10) {
                    IconBadge(symbol, tint: tint, size: 32)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title)
                            .font(.system(size: 13, weight: .semibold))
                        Text(text)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .tickingValue()
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityElement(children: .combine)
                }
                content
            }
        }
    }

    /// The cards stand in this order too, the most pressing first.
    private var tint: Color {
        switch severity {
        case .notice: .blue
        case .warning: .orange
        case .serious: .red
        }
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
