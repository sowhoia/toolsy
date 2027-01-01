import AppKit
import SwiftUI
import ToolsyEngine
import ToolsyShared

struct ToggleControl: View {
    let mod: Mod
    let toggle: ModControl.Toggle
    @Environment(ModsModel.self) private var model

    var body: some View {
        SwitchRow(mod.render(toggle.label), icon: toggle.icon, isOn: Binding(
            get: { ModInterface.isOn(mod.state[toggle.bind]) },
            set: { model.setValue(.bool($0), for: toggle.bind, command: toggle.command, of: mod) }
        ))
    }
}

/// While dragging, the slider shows its own value; the state (and the command) follow on release, or
/// with every step for a `live` slider.
struct SliderControl: View {
    let mod: Mod
    let slider: ModControl.Slider
    @Environment(ModsModel.self) private var model
    @Environment(\.modTint) private var tint
    @State private var dragged: Double?

    var body: some View {
        let stored = ModInterface.number(mod.state[slider.bind], fallback: slider.min)
        SliderRow(
            mod.render(slider.label), icon: slider.icon,
            value: Binding(get: { dragged ?? stored }, set: { dragged = $0 }),
            in: slider.min...slider.max, step: slider.step, unit: slider.unit, tint: tint,
            onChange: slider.live ? { store($0) } : nil,
            onCommit: { value in
                dragged = nil
                // A live slider has already stored every value it passed.
                if !slider.live, value != stored { store(value) }
            }
        )
    }

    private func store(_ value: Double) {
        model.setValue(.number(value), for: slider.bind, command: slider.command, of: mod)
    }
}

struct StepperControl: View {
    let mod: Mod
    let stepper: ModControl.Stepper
    @Environment(ModsModel.self) private var model

    var body: some View {
        StepperRow(
            mod.render(stepper.label), icon: stepper.icon,
            value: Binding(
                get: { ModInterface.number(mod.state[stepper.bind], fallback: ModInterface.stepperFallback(stepper)) },
                set: { model.setValue(.number($0), for: stepper.bind, command: stepper.command, of: mod) }
            ),
            in: ModInterface.stepperRange(stepper), step: stepper.step, unit: stepper.unit
        )
    }
}

struct PickerControl: View {
    let mod: Mod
    let picker: ModControl.Picker
    @Environment(ModsModel.self) private var model

    var body: some View {
        // With `optionsFrom` the list can change under the selection: a value no longer offered simply
        // shows nothing selected until the user or a command picks one.
        let options = picker.optionsFrom != nil
            ? ModInterface.options(of: picker, state: mod.state)
            : picker.options
        PickerRow(
            picker.label.map(mod.render), icon: picker.icon,
            selection: Binding(
                get: { mod.state[picker.bind] ?? .null },
                set: { model.setValue($0, for: picker.bind, command: picker.command, of: mod) }
            ),
            options: options.map { PickerOption(value: $0.value, label: $0.label, icon: $0.icon) },
            presentation: picker.style.flatMap { PickerPresentation(rawValue: $0.rawValue) } ?? .automatic
        )
        .disabled(options.isEmpty)
    }
}

struct InputControl: View {
    let mod: Mod
    let input: ModControl.Input
    @Environment(ModsModel.self) private var model

    var body: some View {
        // The field keeps what the user is typing until it is committed; state arriving meanwhile
        // shows only once the field is no longer being edited.
        TextFieldRow(input.label.map(mod.render), icon: input.icon, placeholder: input.placeholder ?? "",
                     value: ModInterface.text(mod.state[input.bind])) { text in
            model.setValue(.string(text), for: input.bind, command: input.command, of: mod)
        }
    }
}

struct ButtonControl: View {
    let mod: Mod
    let button: ModControl.Button
    @Environment(ModsModel.self) private var model
    @Environment(\.modTint) private var tint
    @State private var copied = CopyFeedback()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let label = mod.render(button.label)
        let kind = ButtonKind(rawValue: button.style.rawValue) ?? .normal
        if let copy = button.copy {
            // Confirms in place, like a copyable value row.
            GlassButton(copied.isShowing ? String(localized: "Copied") : label, icon: copied.isShowing ? "checkmark" : button.icon,
                        kind: kind, tint: tint, fillsWidth: true) {
                model.press(button, of: mod) { copied.copy($0) }
            }
            // Nothing to copy yet: copying would only empty the pasteboard.
            .disabled(mod.render(copy).isEmpty)
            .animation(Motion.resolve(Motion.snappy, reduceMotion: reduceMotion), value: copied.isShowing)
        } else {
            GlassButton(label, icon: button.icon, kind: kind, tint: tint,
                        isBusy: button.command.map(mod.runningCommands.contains) ?? false, fillsWidth: true) {
                model.press(button, of: mod) { copied.copy($0) }
            }
        }
    }
}
