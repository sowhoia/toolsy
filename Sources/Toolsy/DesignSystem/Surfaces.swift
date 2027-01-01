import SwiftUI

extension View {
    /// The surface of a group on the panel: a flat pane a shade lighter than what it lies on, which separates content
    /// without drawing attention to itself, or the finish a mod's tile was given. Increase Contrast adds a visible edge.
    func groupSurface(_ surface: TileSurface = TileSurface(), radius: CGFloat = Metrics.tileRadius) -> some View {
        modifier(GroupSurface(surface: surface, radius: radius))
    }

    /// The quiet surface with a wash of `tint`.
    func groupSurface(tint: Color?, radius: CGFloat = Metrics.tileRadius) -> some View {
        groupSurface(TileSurface(tint: tint), radius: radius)
    }

    /// The material of the panel itself and of layers floating above it: Liquid Glass under a ground that content is easy
    /// to read on. With `isClearing` the ground thins out towards the bottom, where the panel becomes clear glass.
    func panelGlass(radius: CGFloat = Metrics.panelRadius, isClearing: Bool = false) -> some View {
        modifier(PanelGlass(radius: radius, isClearing: isClearing))
    }

    /// A cell on a tile: a fact, a row of facts, a choice.
    func cellSurface(radius: CGFloat = Metrics.cellRadius, isSelected: Bool = false) -> some View {
        background {
            RoundedRectangle(cornerRadius: radius, style: .continuous).fill(Color.primary.opacity(isSelected ? 0.14 : 0.06))
        }
    }
}

/// How the tiles of the mods are finished; the user chooses one for all of them, and another for a mod that should
/// stand out.
enum TileFinish: String, Codable, CaseIterable, Sendable {
    /// The neutral surface of the panel. The badge of a mod that is on lights it.
    case quiet
    /// Always washed in the mod's colour.
    case tinted
    /// Filled with the mod's colour while the mod is on.
    case solid
    /// Only an edge, in the mod's colour while the mod is on.
    case outline
}

/// What a tile is made of.
struct TileSurface: Equatable {
    var finish = TileFinish.quiet
    /// A wash over the quiet surface (a selected tile), the colour of the light of a lamp, or the mod's colour of the
    /// other finishes.
    var tint: Color?
    /// The tile has a lamp in its top corner, the badge of a mod with a switch, which lights it while the mod is on.
    var hasLamp = false
    /// The mod is on.
    var isLit = false

    /// A tile that can be chosen or switched on: then it turns to ink and its texts to the panel's colour. The content has
    /// to be laid `onTile` of it.
    static func choice(_ isChosen: Bool) -> TileSurface {
        TileSurface(finish: .solid, tint: .ink, isLit: isChosen)
    }

    /// Whether the tile is filled with its colour, and its texts and controls have to be read on that.
    var isFilled: Bool { finish == .solid && isLit && tint != nil }
}

extension EnvironmentValues {
    /// The content lies on a tile filled with its own colour (`TileSurface.isFilled`).
    @Entry var tileIsFilled = false
}

extension View {
    /// Makes content readable on a tile of `surface`: on one filled with its colour the labels are black or white,
    /// whichever reads better on it, and the controls take that for their colour.
    func onTile(_ surface: TileSurface) -> some View {
        modifier(TileLabels(surface: surface))
    }

    /// The colour of the lesser texts of a tile: the secondary one, or on a tile filled with its colour, where that is
    /// too faint to read, nearly the label's.
    func tileSecondary() -> some View {
        modifier(TileSecondary())
    }
}

private struct TileSecondary: ViewModifier {
    @Environment(\.tileIsFilled) private var tileIsFilled

    func body(content: Content) -> some View {
        content.foregroundStyle(tileIsFilled ? AnyShapeStyle(Color.primary.opacity(0.9)) : AnyShapeStyle(.secondary))
    }
}

private struct TileLabels: ViewModifier {
    let surface: TileSurface
    @Environment(\.modTint) private var modTint
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        let isFilled = surface.isFilled
        // A tile has small texts on its colour, so white gives way sooner than on a button (orange and green too).
        let isDark = surface.tint?.prefersDarkLabel(in: colorScheme, above: 0.36) == true
        let label: Color = isDark ? .black : .white
        content
            .foregroundStyle(isFilled ? AnyShapeStyle(label) : AnyShapeStyle(.primary))
            .environment(\.colorScheme, isFilled ? (isDark ? .light : .dark) : colorScheme)
            .environment(\.modTint, isFilled ? label : modTint)
            .environment(\.tileIsFilled, isFilled)
    }
}

private struct GroupSurface: ViewModifier {
    let surface: TileSurface
    let radius: CGFloat
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let dark = colorScheme == .dark
        let tint = surface.tint
        content
            .background {
                switch surface.finish {
                case .quiet:
                    pane(shape)
                    if surface.hasLamp {
                        lamp.clipShape(shape)
                    } else if let tint {
                        shape.fill(tint.opacity(0.18))
                    }
                case .tinted:
                    pane(shape)
                    shape.fill((tint ?? .primary).opacity(dark ? 0.2 : 0.17))
                    if surface.hasLamp { lamp.clipShape(shape) }
                case .solid:
                    pane(shape)
                    SolidLight(tint: tint ?? .accentColor, isLit: surface.isLit, radius: radius).clipShape(shape)
                case .outline:
                    shape.strokeBorder(surface.isLit ? AnyShapeStyle((tint ?? .accentColor).opacity(0.9))
                                                     : AnyShapeStyle(Color.primary.opacity(0.18)),
                                       lineWidth: surface.isLit ? 1.75 : 1)
                }
            }
            .overlay {
                Group {
                    // Barely there: what tells a tile from the panel is its shade.
                    if surface.finish != .outline {
                        shape.strokeBorder(dark ? Color.white.opacity(0.045) : .black.opacity(0.04), lineWidth: 0.75)
                    }
                    if contrast == .increased {
                        shape.strokeBorder(Color.primary.opacity(0.4), lineWidth: 1)
                    }
                }
                .allowsHitTesting(false)
            }
    }

    private var lamp: some View {
        LampLight(tint: surface.tint ?? .accentColor, isLit: surface.isLit, geometry: LampGeometry(radius: radius))
    }

    private func pane(_ shape: RoundedRectangle) -> some View {
        shape.fill(Color.white.opacity(colorScheme == .dark ? 0.075 : 0.82))
    }
}

/// Where a lamp is, from the top left corner of what it lights, and how far its light goes.
struct LampGeometry {
    var centre: CGPoint
    var reach: CGFloat

    init(centre: CGPoint, reach: CGFloat) {
        self.centre = centre
        self.reach = reach
    }

    /// On a tile with corners of `radius`, the middle of its badge.
    init(radius: CGFloat) {
        self.init(centre: CGPoint(x: radius * 1.5, y: radius * 1.5), reach: radius * 12)
    }

    /// Puts a circle as large as the light goes over the lamp of the view it is overlaid on. It is drawn `size` wide and
    /// scaled by `scale` times what it takes, so that a soft light costs no picture of its full size.
    func place(_ light: some View, size: CGFloat, scale: CGFloat) -> some View {
        light
            .frame(width: size, height: size)
            .scaleEffect(reach * 2 / size * scale)
            .offset(x: centre.x - size / 2, y: centre.y - size / 2)
    }
}

/// The light a mod's badge throws over its tile or its page while the mod is on: brightest around the badge, a rest of it
/// everywhere. It spreads from the badge as the mod is switched on and goes back into it.
struct LampLight: View {
    let tint: Color
    let isLit: Bool
    let geometry: LampGeometry
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let strength = colorScheme == .dark ? 0.5 : 0.44
        tint.opacity(isLit ? strength * 0.13 : 0)
            .overlay(alignment: .topLeading) {
                let size: CGFloat = 96
                geometry.place(
                    Circle().fill(RadialGradient(stops: [
                        .init(color: tint.opacity(strength), location: 0),
                        .init(color: tint.opacity(strength * 0.52), location: 0.24),
                        .init(color: tint.opacity(strength * 0.2), location: 0.56),
                        .init(color: tint.opacity(0), location: 1),
                    ], center: .center, startRadius: 0, endRadius: size / 2))
                    .opacity(isLit ? 1 : 0),
                    size: size, scale: isLit || reduceMotion ? 1 : 0.1
                )
            }
            .animation(Motion.resolve(Motion.light, reduceMotion: reduceMotion), value: isLit)
            // Clipped to its tile it is only drawn there: the rest would take the clicks of the tiles around it.
            .allowsHitTesting(false)
    }
}

/// A tile filled with its colour: it runs over the tile from the badge as the mod is switched on.
private struct SolidLight: View {
    let tint: Color
    let isLit: Bool
    let radius: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { proxy in
            let geometry = LampGeometry(radius: radius)
            // To the far corner of the tile, which may be as wide as the window.
            let whole = hypot(proxy.size.width, proxy.size.height) / geometry.reach
            geometry.place(Circle().fill(tint).opacity(isLit ? 1 : 0), size: geometry.reach * 2, scale: isLit || reduceMotion ? whole : 0.02)
        }
            .overlay {
                // Ink is flat: only colour is a light.
                LinearGradient(colors: [.white.opacity(0.16), .white.opacity(0)], startPoint: .top, endPoint: .bottom)
                    .opacity(isLit && tint != .ink ? 1 : 0)
            }
            .animation(Motion.resolve(Motion.light, reduceMotion: reduceMotion), value: isLit)
            .allowsHitTesting(false)
    }
}

private struct PanelGlass: ViewModifier {
    let radius: CGFloat
    let isClearing: Bool
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    /// How far above the bottom the ground begins to thin out: over the bar with the tabs and a little of the last tiles.
    private static let clearing: CGFloat = 150

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        // The glass lies behind the content rather than around it: content inside a glass effect is
        // drawn vibrant, which turns every colour of the panel pastel in Dark Mode (a green switch
        // goes mint) and dull in Light Mode. Behind it, the panel shows the system colours as they are.
        content
            .background { ground.clipShape(shape).allowsHitTesting(false) }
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

    private var ground: some View {
        let color = colorScheme == .dark ? Color(white: 0.035) : Color(white: 0.925)
        let isEven = !isClearing || reduceTransparency || contrast == .increased
        return VStack(spacing: 0) {
            color.opacity(0.95)
            LinearGradient(stops: [.init(color: color.opacity(0.95), location: 0),
                                   .init(color: color.opacity(isEven ? 0.95 : 0.72), location: 0.55),
                                   .init(color: color.opacity(isEven ? 0.95 : 0.3), location: 1)],
                           startPoint: .top, endPoint: .bottom)
                .frame(height: Self.clearing)
        }
    }
}

/// A section of the full-size window, on the same surface as a panel tile but with more room for its contents.
struct WorkspaceCard<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(20)
            .groupSurface(radius: 20)
    }
}

/// A tile: the basic group of the panel. Pass `action` for a clickable tile, `tint` for a wash of colour, `surface` for
/// the finish of a mod's tile.
struct Tile<Content: View>: View {
    private let surface: TileSurface
    private let padding: CGFloat
    private let action: (() -> Void)?
    private let content: Content

    init(tint: Color? = nil, padding: CGFloat = Metrics.tilePadding, action: (() -> Void)? = nil,
         @ViewBuilder content: () -> Content) {
        self.init(surface: TileSurface(tint: tint), padding: padding, action: action, content: content)
    }

    init(surface: TileSurface, padding: CGFloat = Metrics.tilePadding, action: (() -> Void)? = nil,
         @ViewBuilder content: () -> Content) {
        self.surface = surface
        self.padding = padding
        self.action = action
        self.content = content()
    }

    var body: some View {
        if let action {
            Button(action: action) { padded }
                .buttonStyle(TileButtonStyle(surface: surface))
        } else {
            padded.groupSurface(surface)
        }
    }

    private var padded: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension View {
    /// Makes the view the face of a tile that does `action` when it is clicked. The button lies under the face, so that
    /// controls on it keep their clicks; whatever else is on it has to let them through (`allowsHitTesting`).
    func tileButton(_ surface: TileSurface, label: String, value: String = "", hint: String, action: @escaping () -> Void) -> some View {
        modifier(ButtonBehindTile(surface: surface, label: label, value: value, hint: hint, action: action))
    }
}

private struct ButtonBehindTile: ViewModifier {
    let surface: TileSurface
    let label: String
    let value: String
    let hint: String
    let action: () -> Void
    @State private var isPressed = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .background {
                Button(action: action) { Color.clear }
                    .buttonStyle(TileButtonStyle(surface: surface, isPressed: $isPressed))
                    .accessibilityLabel(label)
                    .accessibilityValue(value)
                    .accessibilityHint(hint)
            }
            .scaleEffect(isPressed && !reduceMotion ? 0.985 : 1)
            .animation(Motion.snappy, value: isPressed)
    }
}

private struct TileButtonStyle: ButtonStyle {
    let surface: TileSurface
    /// For a button under a face, which gives under the press with it.
    var isPressed: Binding<Bool>?

    func makeBody(configuration: Configuration) -> some View {
        TileButtonBody(configuration: configuration, surface: surface, isPressed: isPressed)
    }

    private struct TileButtonBody: View {
        let configuration: Configuration
        let surface: TileSurface
        let isPressed: Binding<Bool>?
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
                .groupSurface(surface)
                .contentShape(.focusEffect, .rect(cornerRadius: Metrics.tileRadius))
                .scaleEffect(isPressed == nil && configuration.isPressed && !reduceMotion ? 0.985 : 1)
                .opacity(isEnabled ? 1 : 0.5)
                .animation(Motion.snappy, value: configuration.isPressed)
                .animation(Motion.fade, value: isHovered)
                .onHover { isHovered = $0 }
                .onChange(of: configuration.isPressed) { _, pressed in isPressed?.wrappedValue = pressed }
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

/// The title over a group of tiles.
struct SectionTitle: View {
    private let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Text(text)
            .font(.system(size: 13, weight: .semibold))
            .lineLimit(1)
            .accessibilityAddTraits(.isHeader)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, Metrics.gridTilePadding)
            .padding(.top, 8)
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
