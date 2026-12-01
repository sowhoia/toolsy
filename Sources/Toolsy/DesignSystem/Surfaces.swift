import SwiftUI

extension View {
    /// The quiet surface of a group inside the glass panel: a faint fill that separates
    /// content without competing with the material. Increase Contrast adds a visible edge.
    func groupSurface(tint: Color? = nil, radius: CGFloat = Metrics.tileRadius) -> some View {
        modifier(GroupSurface(tint: tint, radius: radius))
    }

    /// The Liquid Glass material of the panel itself and of layers floating above it.
    func panelGlass(radius: CGFloat = Metrics.panelRadius) -> some View {
        modifier(PanelGlass(radius: radius))
    }
}

private struct GroupSurface: ViewModifier {
    let tint: Color?
    let radius: CGFloat
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content
            .background {
                shape.fill(Color.primary.opacity(colorScheme == .dark ? 0.07 : 0.05))
                if let tint { shape.fill(tint.opacity(0.14)) }
            }
            .overlay {
                if contrast == .increased {
                    shape.strokeBorder(Color.primary.opacity(0.35), lineWidth: 1)
                } else {
                    GlassRim(shape: shape, intensity: 0.45)
                }
            }
    }
}

private struct PanelGlass: ViewModifier {
    let radius: CGFloat
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        // The glass lies behind the content rather than around it: content inside a glass effect is
        // drawn vibrant, which turns every colour of the panel pastel in Dark Mode (a green switch
        // goes mint) and dull in Light Mode. Behind it, the panel shows the system colours as they are.
        content
            .background {
                if #available(macOS 26, *) {
                    shape.fill(.clear).glassEffect(.regular, in: shape)
                } else {
                    // Liquid Glass is new in macOS 26; before it, a menu's material is the nearest look.
                    shape.fill(.regularMaterial)
                }
            }
            .overlay {
                if contrast == .increased {
                    shape.strokeBorder(Color.primary.opacity(0.5), lineWidth: 1)
                }
            }
    }
}

/// A tile: the basic group of the panel. Pass `action` for a clickable tile, `tint` for a
/// mod's colour.
struct Tile<Content: View>: View {
    private let tint: Color?
    private let padding: CGFloat
    private let action: (() -> Void)?
    private let content: Content

    init(tint: Color? = nil, padding: CGFloat = Metrics.tilePadding, action: (() -> Void)? = nil,
         @ViewBuilder content: () -> Content) {
        self.tint = tint
        self.padding = padding
        self.action = action
        self.content = content()
    }

    var body: some View {
        if let action {
            Button(action: action) { padded }
                .buttonStyle(TileButtonStyle(tint: tint))
        } else {
            padded.groupSurface(tint: tint)
        }
    }

    private var padded: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct TileButtonStyle: ButtonStyle {
    let tint: Color?

    func makeBody(configuration: Configuration) -> some View {
        TileButtonBody(configuration: configuration, tint: tint)
    }

    private struct TileButtonBody: View {
        let configuration: Configuration
        let tint: Color?
        @State private var isHovered = false
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            configuration.label
                .contentShape(.rect(cornerRadius: Metrics.tileRadius))
                .background {
                    RoundedRectangle(cornerRadius: Metrics.tileRadius, style: .continuous)
                        .fill(Color.primary.opacity(configuration.isPressed ? 0.08 : isHovered ? 0.045 : 0))
                }
                .groupSurface(tint: tint)
                .scaleEffect(configuration.isPressed && !reduceMotion ? 0.985 : 1)
                .opacity(isEnabled ? 1 : 0.5)
                .animation(Motion.snappy, value: configuration.isPressed)
                .animation(Motion.fade, value: isHovered)
                .onHover { isHovered = $0 }
        }
    }
}

/// A one-pixel separator between rows.
struct Hairline: View {
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        Rectangle()
            .fill(Color(nsColor: .separatorColor))
            .frame(height: 1 / displayScale)
    }
}

extension ContainerValues {
    /// Marks a row of a `SectionGroup` that separates two groups of rows; see `SectionBreak`.
    @Entry var isSectionBreak = false
}

/// A stronger separation between groups of rows inside one `SectionGroup`: a band across the tile
/// in place of a hairline (a mod's `divider`).
struct SectionBreak: View {
    var body: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.06))
            .frame(height: 6)
            .padding(.horizontal, -Metrics.tilePadding)
            .padding(.vertical, 5)
            .containerValue(\.isSectionBreak, true)
            .accessibilityHidden(true)
    }
}

/// Arranges a section's rows in a vertical stack separated by hairlines, omitting hairlines next to a
/// `SectionBreak` (which draws its own separation).
struct SectionRows<Content: View>: View {
    private let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Group(subviews: content) { rows in
                let hasBreaks = rows.contains { $0.containerValues.isSectionBreak }
                // A section break draws its own separation, so the hairlines next to it are left out.
                let afterBreak: Set<Subview.ID> = hasBreaks
                    ? Set(zip(rows.dropFirst(), rows).filter { $0.1.containerValues.isSectionBreak }.map(\.0.id))
                    : []
                ForEach(rows) { row in
                    if hasBreaks, row.containerValues.isSectionBreak {
                        row
                    } else {
                        if row.id != rows.first?.id, !afterBreak.contains(row.id) {
                            Hairline()
                        }
                        row.padding(.vertical, 7)
                    }
                }
            }
        }
    }
}

/// A titled group of rows on one tile, separated by hairlines, with an optional footer. With
/// `isExpanded` the title folds the group: folded, only the title is shown and the rows are not rendered.
struct SectionGroup<Content: View>: View {
    private let title: String?
    private let footer: String?
    private let tint: Color?
    private let isExpanded: Binding<Bool>?
    private let content: Content

    init(_ title: String? = nil, footer: String? = nil, tint: Color? = nil, isExpanded: Binding<Bool>? = nil,
         @ViewBuilder content: () -> Content) {
        self.title = title
        self.footer = footer
        self.tint = tint
        self.isExpanded = isExpanded
        self.content = content()
    }

    var body: some View {
        let title = title.flatMap { $0.isEmpty ? nil : $0 }
        // Only a title can be clicked to fold the group.
        let expanded = title == nil || isExpanded?.wrappedValue != false
        VStack(alignment: .leading, spacing: 0) {
            if let title {
                if let isExpanded {
                    // A row tall, its text where a plain title's is; folded, the tile is a header's height.
                    FoldableTitle(title, isExpanded: isExpanded)
                        .padding(.horizontal, Metrics.tilePadding)
                        .padding(.top, 6)
                        .padding(.bottom, expanded ? 0 : 6)
                } else {
                    Text(title)
                        .font(.tileTitle)
                        .foregroundStyle(.secondary)
                        .accessibilityAddTraits(.isHeader)
                        .padding(.horizontal, Metrics.tilePadding)
                        .padding(.top, 12)
                        .padding(.bottom, 2)
                }
            }
            if expanded {
                rows
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .groupSurface(tint: tint)
    }

    private var rows: some View {
        VStack(alignment: .leading, spacing: 0) {
            SectionRows { content }
                .padding(.horizontal, Metrics.tilePadding)
                .padding(.vertical, 5)
            if let footer, !footer.isEmpty {
                Text(footer)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, Metrics.tilePadding)
                    .padding(.bottom, 12)
            }
        }
    }
}
