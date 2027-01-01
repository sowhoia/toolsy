import SwiftUI
import ToolsyEngine
import ToolsyShared

/// A mod's quick controls along the bottom of its tile (MOD_FORMAT.md, "Quick controls"): buttons, toggles and pickers
/// side by side, in the mod's colour.
struct ModQuickRow: View {
    let mod: Mod
    let controls: [(index: Int, control: ModControl)]

    var body: some View {
        FittedRow {
            ForEach(controls, id: \.index) { item in
                ModQuickControl(mod: mod, control: item.control, place: .tile)
                    .debugAnchor("quick:\(mod.id)/\(item.index)")
                    .collapseOrder(ModQuickControl.collapseOrder(of: item.control))
            }
        }
        .frame(height: Metrics.controlHeight)
    }
}

/// One quick control. On a tile a toggle is a chip whose check fills in the mod's colour while it is on, so it never
/// reads as a prominent button beside it. Where a button or a toggle has no room for its text it is its symbol alone.
struct ModQuickControl: View {
    enum Place {
        /// Among others in the row of a tile, or alone at the end of a wide one.
        case tile
        /// Across a tile of one column.
        case column
        /// At the end of a compact row or in the corner of a small tile: a switch, or a round button.
        case end
    }

    let mod: Mod
    let control: ModControl
    let place: Place
    @Environment(ModsModel.self) private var model
    @Environment(\.modTint) private var tint
    @State private var copied = CopyFeedback()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Which control gives up its text first: what a button does its symbol tells best, a toggle's text says what is on,
    /// and a picker has to show the choice.
    static func collapseOrder(of control: ModControl) -> Int? {
        switch control.kind {
        case .button(let button): button.icon == nil ? nil : 0
        case .toggle(let toggle): toggle.icon == nil ? nil : 1
        default: nil
        }
    }

    var body: some View {
        content
            .disabled(control.disabled.map(mod.evaluate) ?? false)
            .modifier(ControlHelp(text: control.help))
    }

    @ViewBuilder
    private var content: some View {
        switch control.kind {
        case .button(let button):
            let label = mod.render(button.label)
            let icon = copied.isShowing ? "checkmark" : button.icon
            let kind = ButtonKind(rawValue: button.style.rawValue) ?? .normal
            let isBusy = button.command.map(mod.runningCommands.contains) ?? false
            let press = { model.press(button, of: mod) { copied.copy($0) } }
            Group {
                if place == .end, let icon {
                    SymbolButton(symbol: icon, label: label, kind: kind, tint: tint, isBusy: isBusy, action: press)
                } else {
                    let full = GlassButton(copied.isShowing ? String(localized: "Copied") : label, icon: icon, kind: kind, tint: tint,
                                           isBusy: isBusy, fillsWidth: place != .end, action: press)
                    if let icon, place != .end {
                        ViewThatFits(in: .horizontal) {
                            full
                            SymbolButton(symbol: icon, label: label, kind: kind, tint: tint, isBusy: isBusy, fillsWidth: place == .column,
                                         action: press)
                        }
                    } else {
                        full
                    }
                }
            }
            // Nothing to copy yet: copying would only empty the pasteboard.
            .disabled(button.copy.map { mod.render($0).isEmpty } ?? false)
            .animation(Motion.resolve(Motion.snappy, reduceMotion: reduceMotion), value: copied.isShowing)
        case .toggle(let toggle):
            let label = mod.render(toggle.label)
            let isOn = ModInterface.isOn(mod.state[toggle.bind])
            if place == .end {
                GlassSwitch(isOn: Binding(get: { isOn }, set: { set(toggle, $0) }), tint: tint, label: label)
            } else {
                ToggleChip(label: label, symbol: toggle.icon, isOn: isOn, tint: tint, fillsWidth: place == .column) { set(toggle, !isOn) }
                    // A narrow chip has no room for its text; the tooltip has all of it.
                    .help(control.help.flatMap { $0.isEmpty ? nil : $0 } ?? label)
            }
        case .picker(let picker):
            let options = ModInterface.options(of: picker, state: mod.state)
            let label = picker.label.map(mod.render) ?? ""
            MenuPicker(
                selection: Binding(get: { mod.state[picker.bind] ?? .null },
                                   set: { model.setValue($0, for: picker.bind, command: picker.command, of: mod) }),
                options: options.map { PickerOption(value: $0.value, label: $0.label, icon: $0.icon) },
                label: label,
                fillsWidth: place != .end,
                icon: picker.icon
            )
            // The capsule shows the choice; what is chosen is said by its tooltip.
            .help(control.help ?? label)
            .disabled(options.isEmpty)
        default:
            EmptyView()
        }
    }

    private func set(_ toggle: ModControl.Toggle, _ isOn: Bool) {
        model.setValue(.bool(isOn), for: toggle.bind, command: toggle.command, of: mod)
    }
}

/// A toggle among a tile's quick controls: a capsule of glass with a check that fills in the mod's colour, over a wash
/// of it, while the toggle is on. Without room for its text it is its symbol, lit like the badge of a mod that is on.
private struct ToggleChip: View {
    let label: String
    let symbol: String?
    let isOn: Bool
    let tint: Color
    let fillsWidth: Bool
    let action: () -> Void
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if let symbol {
                ViewThatFits(in: .horizontal) {
                    full(isCut: false)
                    lamp(symbol)
                }
            } else {
                full(isCut: true)
            }
        }
        .animation(Motion.resolve(Motion.snappy, reduceMotion: reduceMotion), value: isOn)
        .accessibilityLabel(label)
        .accessibilityValue(isOn ? String(localized: "On") : String(localized: "Off"))
        .accessibilityAddTraits(.isToggle)
    }

    /// `isCut` for a text that has nothing to give way to and ends in "…".
    private func full(isCut: Bool) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: isOn ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(isOn ? tint : Color.secondary)
                    .contentTransition(.symbolEffect(.replace))
                    .symbolEffectsRemoved(reduceMotion)
                if isCut {
                    Text(label).lineLimit(1).minimumScaleFactor(0.75)
                } else {
                    Text(label).lineLimit(1).fixedSize()
                }
            }
            .font(.system(size: 13))
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity)
            .frame(height: Metrics.controlHeight)
        }
        .buttonStyle(ChipStyle(wash: isOn ? tint.opacity(0.16) : nil))
    }

    private func lamp(_ symbol: String) -> some View {
        Button(action: action) {
            SymbolImage(symbol, renderingMode: .monochrome)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(isOn ? (tint.prefersDarkLabel(in: colorScheme) ? .black : .white) : Color.primary)
                .frame(width: fillsWidth ? nil : ModBadge.trackWidth(for: Metrics.controlHeight), height: Metrics.controlHeight)
                .frame(maxWidth: fillsWidth ? .infinity : nil)
        }
        .buttonStyle(ChipStyle(wash: isOn ? tint : nil))
    }
}

/// The glass of a chip: lit under the pointer, swelling a little when pressed, with a wash of colour while it holds
/// something on.
private struct ChipStyle: ButtonStyle {
    let wash: Color?
    @State private var isHovered = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(.primary)
            .background {
                GlassChip(shape: Capsule(), isHovered: isHovered && isEnabled, isPressed: configuration.isPressed)
                if let wash { Capsule().fill(wash) }
            }
            .contentShape(.capsule)
            .contentShape(.focusEffect, .capsule)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 1.04 : 1)
            .opacity(isEnabled ? 1 : 0.45)
            .animation(Motion.resolve(Motion.snappy, reduceMotion: reduceMotion), value: configuration.isPressed)
            .animation(Motion.fade, value: isHovered)
            .onHover { isHovered = $0 }
    }
}

/// A mod's quick controls as the items of a context menu: a button is an item, a toggle an item ticked while on, a
/// picker a submenu of its options.
struct ModQuickMenuItems: View {
    let mod: Mod
    @Environment(ModsModel.self) private var model

    var body: some View {
        ForEach(model.shownQuickControls(of: mod), id: \.index) { item in
            QuickMenuItem(mod: mod, control: item.control)
                .disabled(item.control.disabled.map(mod.evaluate) ?? false)
        }
    }
}

private struct QuickMenuItem: View {
    let mod: Mod
    let control: ModControl
    @Environment(ModsModel.self) private var model

    var body: some View {
        switch control.kind {
        case .button(let button):
            let label = mod.render(button.label)
            Group {
                if let icon = button.icon {
                    Button(label, systemImage: icon) { press(button) }
                } else {
                    Button(label) { press(button) }
                }
            }
            .disabled(button.copy.map { mod.render($0).isEmpty } ?? false)
        case .toggle(let toggle):
            Toggle(mod.render(toggle.label), isOn: Binding(
                get: { ModInterface.isOn(mod.state[toggle.bind]) },
                set: { model.setValue(.bool($0), for: toggle.bind, command: toggle.command, of: mod) }
            ))
        case .picker(let picker):
            let options = ModInterface.options(of: picker, state: mod.state)
            Picker(picker.label.map(mod.render) ?? "", selection: Binding(
                get: { mod.state[picker.bind] ?? .null },
                set: { model.setValue($0, for: picker.bind, command: picker.command, of: mod) }
            )) {
                ForEach(options.indices, id: \.self) { index in
                    Text(options[index].label).tag(options[index].value)
                }
            }
            .disabled(options.isEmpty)
        default:
            EmptyView()
        }
    }

    private func press(_ button: ModControl.Button) {
        // A menu has no room to say "Copied"; VoiceOver hears it all the same.
        model.press(button, of: mod) { CopyFeedback().copy($0) }
    }
}
