import SwiftUI

/// A program in a list: its icon and name, what runs it and in how many processes, a tortoise while it is slowed down, and its
/// value beside a line in proportion to it. On the Processes page a click unfolds it, in the dashboard's details it opens that page.
struct ProgramRow: View, Equatable {
    static let height: CGFloat = 26
    static let spacing: CGFloat = 2

    let row: ProcessRow
    let isSlowed: Bool
    /// Whether its details are shown under it; nil where they are on another page.
    var isUnfolded: Bool?
    let action: () -> Void

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.row.id == rhs.row.id
            && lhs.row.group.name == rhs.row.group.name
            && lhs.row.group.icon === rhs.row.group.icon
            && lhs.row.group.role == rhs.row.group.role
            && lhs.row.caption == rhs.row.caption
            && lhs.row.value == rhs.row.value
            && lhs.row.share == rhs.row.share
            && lhs.row.hasEnded == rhs.row.hasEnded
            && lhs.isSlowed == rhs.isSlowed
            && lhs.isUnfolded == rhs.isUnfolded
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                ProgramLabel(row: row, isSlowed: isSlowed)
                Spacer(minLength: 0)
                ShareLine(share: row.share)
                Text(row.value)
                    .font(.rowValue.weight(.semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .frame(width: 68, alignment: .trailing)
                    .tickingValue()
                if let isUnfolded {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.tertiary)
                        .frame(width: 8)
                        .rotationEffect(.degrees(isUnfolded ? 90 : 0))
                }
            }
            .frame(height: Self.height)
            .opacity(row.hasEnded ? 0.45 : 1)
            .contentShape(.rect)
        }
        .buttonStyle(RowButtonStyle())
        .accessibilityLabel(row.group.name)
        .accessibilityValue(accessibilityValue)
        .accessibilityHint(isUnfolded == true ? String(localized: "Hides details") : String(localized: "Shows details"))
    }

    private var accessibilityValue: String {
        guard !row.hasEnded else { return String(localized: "It no longer runs.") }
        let count = row.group.processCount
        return [row.value, row.group.interpreter, count > 1 ? String(localized: "processes: \(count)") : nil,
                isSlowed ? String(localized: "Slowed down") : nil,
                isUnfolded.map { $0 ? String(localized: "Expanded") : String(localized: "Collapsed") }]
            .compactMap(\.self).joined(separator: ", ")
    }
}

/// The same name and count in the panel and the window. Keep the ends of long names to tell helpers apart.
struct ProgramLabel: View {
    let row: ProcessRow
    let isSlowed: Bool

    var body: some View {
        HStack(spacing: 8) {
            ProgramIcon(image: row.group.icon, role: row.group.role)
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text(row.group.name)
                    .font(.rowLabel.weight(.medium))
                    .truncationMode(.middle)
                    .help(row.group.name)
                if let caption = row.caption {
                    Text(caption)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .layoutPriority(1)
                        .tickingValue()
                }
                if isSlowed {
                    Image(systemName: "tortoise.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(StatusLevel.warn.color)
                        .help(String(localized: "Slowed down"))
                        .accessibilityLabel(String(localized: "Slowed down"))
                }
            }
            .lineLimit(1)
        }
    }
}

/// The highest value sets the length of the line. The faint track keeps zero and small shares readable.
struct ShareLine: View {
    let share: Double
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let width: CGFloat = 46
        Capsule()
            .fill(Color.ink.opacity(contrast == .increased ? 0.25 : 0.12))
            .frame(width: width, height: 2)
            .overlay(alignment: .leading) {
                Capsule().fill(Color.ink.opacity(0.8)).frame(width: width * share)
            }
            .accessibilityHidden(true)
    }
}

/// An app's icon at row size, one of those `ProcessMonitor` keeps, never made here; or a quiet symbol for a program.
struct ProgramIcon: View {
    let image: NSImage?
    var role = ProcessRole.program

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
            } else {
                Image(systemName: symbol)
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: 20, height: 20)
        .accessibilityHidden(true)
    }

    private var symbol: String {
        switch role {
        case .app: "app"
        case .program: "terminal"
        case .system, .otherUser: "gearshape"
        case .toolsy: "puzzlepiece.extension"
        }
    }
}

/// Ends what a row is about. At the far end of the row and dim until pointed at, so it is not hit by accident; and it only
/// asks, in the panel's dialog.
struct RowEndButton: View {
    static let size: CGFloat = 20

    let label: String
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark.circle.fill")
                .font(.system(size: 13))
                .frame(width: Self.size, height: Self.size)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .contentShape(.focusEffect, .circle)
        .foregroundStyle(isHovered ? .primary : .secondary)
        .onHover { isHovered = $0 }
        .animation(Motion.fade, value: isHovered)
        .help(label)
        .accessibilityLabel(label)
    }
}

/// The quiet last row of a list, for the programs it does not show.
struct MoreProgramsRow: View {
    let title: String
    /// It leads to another page rather than making the list longer.
    var isLink = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Text(title)
                    .font(.rowLabel)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Image(systemName: isLink ? "chevron.right" : "chevron.down")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .frame(height: ProgramRow.height)
            .contentShape(.rect)
        }
        .buttonStyle(RowButtonStyle())
    }
}

/// A grey row standing in for a program until the first sample arrives.
struct PlaceholderRow: View {
    let index: Int

    var body: some View {
        HStack(spacing: 8) {
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .frame(width: 20, height: 20)
            Capsule()
                .frame(width: [96, 72, 112, 84, 64][index % 5], height: 8)
            Spacer(minLength: 8)
            Capsule()
                .frame(width: 44, height: 8)
        }
        .foregroundStyle(.quaternary)
        .frame(height: ProgramRow.height)
        .accessibilityHidden(true)
    }
}
