import SwiftUI

/// One choice of a picker (a mod's picker option).
struct PickerOption<Value: Hashable>: Identifiable {
    var value: Value
    var label: String
    var icon: String?

    var id: Value { value }
}

/// The iOS 26 segmented control: the selected segment rests on a raised piece of glass; when another
/// segment is chosen the selection lifts into a lens of clear glass that magnifies the labels it
/// passes over, travels and settles. The selection can also be dragged. Arrow keys move it when the
/// control has keyboard focus.
struct SegmentedPicker<Value: Hashable>: View {
    @Binding private var selection: Value
    private let options: [PickerOption<Value>]
    private let label: String
    private let showsOnlyIcons: Bool

    /// With `showsOnlyIcons` the segments show their icons, and VoiceOver and the tooltip the labels.
    init(selection: Binding<Value>, options: [PickerOption<Value>], label: String, showsOnlyIcons: Bool = false) {
        _selection = selection
        self.options = options
        self.label = label
        self.showsOnlyIcons = showsOnlyIcons
    }

    private static var height: CGFloat { Metrics.controlHeight }
    private static var padding: CGFloat { 2 }
    /// How far the lens reaches past the selected segment on each side.
    private static var lensGrowth: CGSize { CGSize(width: 5, height: 4) }

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var colorScheme
    @State private var width: CGFloat = 0
    @State private var hovered: Int?
    @State private var isLifted = false
    /// The centre of the selection while it is dragged; nil while it rests on its segment.
    @State private var dragX: CGFloat?
    /// Whether the current press started on the selection, which can then be dragged.
    @State private var grabbedSelection = false
    @State private var isPressed = false
    @GestureState private var gestureIsActive = false
    @State private var stretch: CGFloat = 0
    @State private var settling: Task<Void, Never>?

    /// Nil when the bound value is none of the options (a mod's state may hold anything).
    private var selectedIndex: Int? { options.firstIndex { $0.value == selection } }
    private var segmentWidth: CGFloat { max(0, (width - 2 * Self.padding) / CGFloat(max(options.count, 1))) }

    var body: some View {
        ZStack(alignment: .topLeading) {
            Capsule().fill(Color.ink.opacity(0.085))
            if contrast == .increased {
                Capsule().strokeBorder(Color.ink.opacity(0.5), lineWidth: 1)
            }
            if let hovered, hovered != selectedIndex, !isPressed {
                Capsule()
                    .fill(Color.primary.opacity(0.06))
                    .frame(width: segmentWidth, height: Self.height - 2 * Self.padding)
                    .offset(x: segmentFrame(hovered).minX, y: Self.padding)
                    .transition(.opacity)
            }
            // At rest the selection is a raised piece of glass under its label.
            if let selectedIndex {
                let isHovered = hovered == selectedIndex
                Capsule()
                    .fill(Color.white.opacity(colorScheme == .light ? (isHovered ? 1 : 0.9) : (isHovered ? 0.23 : 0.16)))
                    .overlay { Capsule().strokeBorder(Color.ink.opacity(contrast == .increased ? 0.6 : 0.08), lineWidth: 1) }
                    .frame(width: segmentWidth, height: Self.height - 2 * Self.padding)
                    .offset(x: segmentFrame(selectedIndex).minX, y: Self.padding)
                    .opacity(isLifted ? 0 : 1)
            }
            LensedScene(lens: lensFrame, lift: isLifted ? 1 : 0, magnification: 1.16) {
                labels
            }
        }
        // Labels still have the previous segment width during a resize. Measure the available
        // width independently so the old labels cannot keep the whole window from shrinking.
        .frame(minWidth: 0, maxWidth: .infinity)
        .frame(height: Self.height)
        .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { width = $0 }
        .contentShape(.capsule)
        .gesture(gesture, isEnabled: isEnabled)
        .onContinuousHover { phase in
            guard isEnabled else {
                if hovered != nil { hovered = nil }
                return
            }
            let next: Int? = switch phase {
            case .active(let point): index(at: point.x)
            case .ended: nil
            }
            if next != hovered { hovered = next }
        }
        .opacity(isEnabled ? 1 : 0.45)
        .help(showsOnlyIcons ? hovered.map { options[$0].label } ?? label : "")
        .animation(Motion.resolve(Motion.travel, reduceMotion: reduceMotion), value: selection)
        .animation(Motion.fade, value: hovered)
        .onChange(of: gestureIsActive) { _, active in
            if !active, isPressed {
                isPressed = false
                travel(to: selectedIndex)
            }
        }
        .onDisappear {
            // Comes back at rest, whatever it was doing when it went away.
            settling?.cancel()
            isPressed = false
            isLifted = false
            dragX = nil
            stretch = 0
        }
        .focusable(isEnabled, interactions: .activate)
        .contentShape(.focusEffect, .capsule)
        .onKeyPress(keys: [.leftArrow, .rightArrow]) { press in
            guard !options.isEmpty else { return .ignored }
            let forward = press.key == .rightArrow
            let current = selectedIndex ?? (forward ? -1 : options.count)
            travel(to: min(max(current + (forward ? 1 : -1), 0), options.count - 1))
            return .handled
        }
        .accessibilityRepresentation {
            Picker(label, selection: $selection) {
                ForEach(options) { Text($0.label).tag($0.value) }
            }
            .pickerStyle(.segmented)
        }
    }

    private var labels: some View {
        HStack(spacing: 0) {
            ForEach(options) { option in
                HStack(spacing: 4) {
                    if let icon = option.icon { SymbolImage(icon, renderingMode: .monochrome) }
                    if !showsOnlyIcons { Text(option.label).lineLimit(1).minimumScaleFactor(0.85) }
                }
                .font(.system(size: 12, weight: option.value == selection ? .semibold : .regular))
                .foregroundStyle(Color.primary.opacity(option.value == selection ? 1 : 0.8))
                .padding(.horizontal, 5)
                .frame(width: segmentWidth, height: Self.height)
            }
        }
        .padding(.horizontal, Self.padding)
    }

    private func segmentFrame(_ index: Int) -> CGRect {
        CGRect(x: Self.padding + CGFloat(index) * segmentWidth, y: Self.padding,
               width: segmentWidth, height: Self.height - 2 * Self.padding)
    }

    /// Resting, the lens is the selected segment; lifted, it is larger, follows a drag and stretches.
    private var lensFrame: CGRect {
        let rest = segmentFrame(selectedIndex ?? 0)
        guard isLifted else { return rest }
        let centre = dragX ?? rest.midX
        let width = (rest.width + 2 * Self.lensGrowth.width) * (1 + stretch)
        let height = (rest.height + 2 * Self.lensGrowth.height) * (1 - 0.3 * stretch)
        return CGRect(x: centre - width / 2, y: rest.midY - height / 2, width: width, height: height)
    }

    private func index(at x: CGFloat) -> Int? {
        guard !options.isEmpty else { return nil }
        guard segmentWidth > 0 else { return selectedIndex ?? 0 }
        return min(max(Int((x - Self.padding) / segmentWidth), 0), options.count - 1)
    }

    private var gesture: some Gesture {
        DragGesture(minimumDistance: 0)
            .updating($gestureIsActive) { _, active, _ in active = true }
            .onChanged { value in
                if !isPressed {
                    isPressed = true
                    settling?.cancel()
                    grabbedSelection = selectedIndex != nil && index(at: value.startLocation.x) == selectedIndex
                    if grabbedSelection, !reduceMotion {
                        withAnimation(Motion.liquid) { isLifted = true }
                    }
                }
                guard grabbedSelection, !reduceMotion, abs(value.translation.width) > 2 || dragX != nil else { return }
                let half = segmentWidth / 2
                withAnimation(.interactiveSpring(response: 0.18, dampingFraction: 0.86)) {
                    dragX = min(max(value.location.x, Self.padding + half), width - Self.padding - half)
                    stretch = min(abs(value.velocity.width) / 2400, 0.2)
                }
            }
            .onEnded { value in
                guard isPressed else { return }
                isPressed = false
                travel(to: index(at: dragX ?? value.location.x))
            }
    }

    /// Moves the selection to `index`: it lifts, travels (stretching on the way) and settles. Without a
    /// selection there is nothing to lift; the new one just appears.
    private func travel(to index: Int?) {
        guard let index, options.indices.contains(index) else { return }
        let moves = index != selectedIndex || dragX != nil
        if moves, selectedIndex != nil, !reduceMotion {
            settling?.cancel()
            withAnimation(Motion.liquid) { isLifted = true }
            if index != selectedIndex {
                withAnimation(.easeOut(duration: 0.12)) { stretch = 0.14 }
            }
        }
        withAnimation(Motion.resolve(Motion.travel, reduceMotion: reduceMotion)) {
            dragX = nil
            if index != selectedIndex { selection = options[index].value }
        }
        settling?.cancel()
        settling = nil
        guard isLifted || stretch != 0 else { return }
        settling = Task {
            do { try await Task.sleep(for: .milliseconds(moves ? 200 : 40)) } catch { return }  // a newer press took over
            withAnimation(Motion.liquid) {
                isLifted = false
                stretch = 0
            }
        }
    }
}

/// A pop-up menu of options shown as a glass capsule with the current choice.
struct MenuPicker<Value: Hashable>: View {
    @Binding private var selection: Value
    private let options: [PickerOption<Value>]
    private let label: String
    private let fillsWidth: Bool
    private let icon: String?

    /// `fillsWidth` stretches the capsule across the width it is offered, as in a row of a card's quick controls.
    init(selection: Binding<Value>, options: [PickerOption<Value>], label: String, fillsWidth: Bool = false, icon: String? = nil) {
        _selection = selection
        self.options = options
        self.label = label
        self.fillsWidth = fillsWidth
        self.icon = icon
    }

    @State private var isHovered = false
    @Environment(\.isEnabled) private var isEnabled

    private var current: PickerOption<Value>? {
        options.first { $0.value == selection }
    }

    var body: some View {
        Menu {
            Picker(label, selection: $selection) {
                ForEach(options) { option in
                    if let icon = option.icon {
                        Label(option.label, systemImage: icon).tag(option.value)
                    } else {
                        Text(option.label).tag(option.value)
                    }
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            // Where the capsule is narrow (a row of quick controls), the choice keeps its words and drops its icon.
            ViewThatFits(in: .horizontal) {
                choice(showsIcon: true)
                choice(showsIcon: false)
            }
            .font(.system(size: 12.5, weight: .medium).monospacedDigit())
            .frame(maxWidth: fillsWidth ? .infinity : nil)
            .padding(.horizontal, 12)
            .frame(height: Metrics.controlHeight)
            .background { GlassChip(shape: Capsule(), isHovered: isHovered && isEnabled) }
            .contentShape(.capsule)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .contentShape(.focusEffect, .capsule)
        .fixedSize(horizontal: !fillsWidth, vertical: true)
        .opacity(isEnabled ? 1 : 0.45)
        .onHover { isHovered = $0 }
        .animation(Motion.fade, value: isHovered)
        .accessibilityLabel(label)
        .accessibilityValue(current?.label ?? "")
    }

    private func choice(showsIcon: Bool) -> some View {
        HStack(spacing: 6) {
            if showsIcon, let symbol = current?.icon ?? icon {
                SymbolImage(symbol, renderingMode: .monochrome).foregroundStyle(.secondary)
            }
            Text(current?.label ?? "—").lineLimit(1).minimumScaleFactor(0.9)
            if fillsWidth { Spacer(minLength: 0) }
            Image(systemName: "chevron.up.chevron.down")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(.secondary)
        }
    }
}

/// How a picker row presents its options; `automatic` is segmented up to four options.
enum PickerPresentation: String, Sendable {
    case automatic, segmented, menu
}

/// A picker with its label: the `picker` control of a mod.
struct PickerRow<Value: Hashable>: View {
    private let label: String?
    private let icon: String?
    @Binding private var selection: Value
    private let options: [PickerOption<Value>]
    private let presentation: PickerPresentation

    init(_ label: String? = nil, icon: String? = nil, selection: Binding<Value>, options: [PickerOption<Value>],
         presentation: PickerPresentation = .automatic) {
        self.label = label
        self.icon = icon
        _selection = selection
        self.options = options
        self.presentation = presentation
    }

    private var isSegmented: Bool {
        switch presentation {
        case .automatic: options.count <= 4
        case .segmented: true
        case .menu: false
        }
    }

    var body: some View {
        if isSegmented {
            VStack(alignment: .leading, spacing: 8) {
                if let label { ControlLabel(label, icon: icon).accessibilityHidden(true) }
                if options.isEmpty {
                    NoOptions(label: label, fillsWidth: true)
                } else {
                    SegmentedPicker(selection: $selection, options: options, label: label ?? "")
                }
            }
        } else {
            HStack(spacing: 8) {
                if let label { ControlLabel(label, icon: icon).accessibilityHidden(true) }
                Spacer(minLength: 8)
                if options.isEmpty {
                    NoOptions(label: label)
                } else {
                    MenuPicker(selection: $selection, options: options, label: label ?? "")
                }
            }
            .frame(minHeight: Metrics.rowMinHeight)
        }
    }
}

/// What a picker shows in place of its choices while it has none (a mod's `optionsFrom` list that is
/// empty or not there yet): plainly nothing to choose, and nothing to press.
private struct NoOptions: View {
    let label: String?
    var fillsWidth = false

    var body: some View {
        Text("No options")
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
            .padding(.horizontal, fillsWidth ? 0 : 12)
            .frame(maxWidth: fillsWidth ? .infinity : nil)
            .frame(height: Metrics.controlHeight)
            .background { Capsule().fill(Color.primary.opacity(0.08)) }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(label ?? "")
            .accessibilityValue(String(localized: "No options"))
    }
}
