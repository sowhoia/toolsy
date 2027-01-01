import SwiftUI

struct SoundFace: View {
    let span: TileSpan
    var isLive = false
    @Environment(SystemActions.self) private var actions
    @Environment(\.tileIsFilled) private var expanded

    private var sound: Sound { actions.sound }

    var body: some View {
        Group {
            if span.columns == 1 {
                narrow
            } else if span.rows == 2 {
                GeometryReader { proxy in
                    let across = proxy.size.width >= 510
                    let layout = across ? AnyLayout(HStackLayout(spacing: 24)) : AnyLayout(VStackLayout(spacing: 9))
                    layout {
                        SoundStrip(sound: sound, direction: .output, choosesDevice: true, showsTitle: across)
                        if !across { Hairline() }
                        SoundStrip(sound: sound, direction: .input, choosesDevice: true, showsTitle: across)
                    }
                    .frame(maxHeight: .infinity)
                }
            } else if span.columns == 3 {
                HStack(spacing: 18) {
                    SoundStrip(sound: sound, direction: .output)
                    SoundStrip(sound: sound, direction: .input)
                }
            } else {
                SoundStrip(sound: sound, direction: .output)
            }
        }
        .padding(Metrics.gridTilePadding)
        .frame(maxWidth: .infinity, minHeight: span.minHeight, maxHeight: .infinity, alignment: .leading)
        .allowsHitTesting(isLive)
        .overlay(alignment: .topTrailing) {
            if let error = sound.error {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    .padding(6).help(error).accessibilityLabel(error)
            }
        }
    }

    private var narrow: some View {
        let device = sound.state.selected(.output)
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                MuteButton(sound: sound, direction: .output)
                Spacer(minLength: 2)
                Image(systemName: expanded ? "chevron.up" : "chevron.down")
                    .font(.system(size: 10, weight: .semibold)).tileSecondary()
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
            if span.rows > 1, let device, let level = device.level {
                VerticalFader(level: level, muted: device.muted == true) {
                    sound.change(.level(device.id, $0), on: .output)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .debugAnchor("sound-fader")
            } else {
                Spacer(minLength: 0)
                if span.rows > 1, let device {
                    SymbolImage(device.symbol).font(.system(size: 23))
                    Text(device.name).font(.rowLabel).lineLimit(3)
                }
            }
            if let percent = device?.percent {
                Readout(text: percent, size: 30)
                    .opacity(device?.muted == true ? 0.55 : 1)
                    .allowsHitTesting(false)
            } else {
                Text(device == nil ? String(localized: "No output") : String(localized: "Fixed volume"))
                    .font(.tileTitle).fixedSize(horizontal: false, vertical: true).allowsHitTesting(false)
            }
        }
        .help(device?.name ?? ToolKind.sound.name)
    }
}

private struct MuteButton: View {
    let sound: Sound
    let direction: SoundDirection

    var body: some View {
        let device = sound.state.selected(direction)
        let muted = device?.muted == true
        let symbol = direction == .output ? (muted ? "speaker.slash.fill" : "speaker.wave.2.fill")
            : (muted ? "mic.slash.fill" : "mic.fill")
        let label = direction == .output ? (muted ? String(localized: "Unmute output") : String(localized: "Mute output"))
            : (muted ? String(localized: "Unmute input") : String(localized: "Mute input"))
        Button {
            if let device { sound.change(.mute(device.id, !muted), on: direction) }
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 16, weight: .semibold))
                .frame(width: 25, height: 24)
                .contentShape(.rect)
        }
        .buttonStyle(RowButtonStyle())
        .disabled(device?.muted == nil)
        .accessibilityLabel(label)
        .accessibilityValue(device?.name ?? direction.title)
        .help(device?.muted == nil ? String(localized: "Mute unavailable") : label)
        .debugAnchor("sound-mute:\(direction.rawValue)")
    }
}

/// A scale with a wide target for the pointer. The end marks are the limits of the thumb's travel.
private struct VerticalFader: View {
    let level: Double
    let muted: Bool
    let set: (Double) -> Void
    @State private var hovered = false
    @GestureState private var dragging = false
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { proxy in
            let travel = max(1, proxy.size.height - 12)
            let y = 6 + travel * (1 - level)
            let active = dragging || hovered
            ZStack {
                Canvas { context, size in
                    for tick in 0...20 {
                        let mark = tick.isMultiple(of: 5) ? 12.0 : 6.0
                        let position = 6 + travel * Double(tick) / 20
                        let opacity: Double = position >= y && !muted ? 0.92 : contrast == .increased ? 0.56 : 0.30
                        for x in [size.width / 2 - 11 - mark, size.width / 2 + 11] {
                            let bar = CGRect(x: x, y: position - 0.75, width: mark, height: 1.5)
                            context.fill(Path(roundedRect: bar, cornerRadius: 0.75), with: .color(.primary.opacity(opacity)))
                        }
                    }
                }
                Capsule().fill(Color.primary.opacity(contrast == .increased ? 0.4 : 0.14))
                    .frame(width: 7, height: travel + 6)
                Capsule().fill(Color.ink.opacity(muted ? 0.42 : 1))
                    .frame(width: 7, height: travel * level + 4)
                    .position(x: proxy.size.width / 2, y: y + travel * level / 2)
                Capsule().fill(Color.ink)
                    .frame(width: active ? 44 : 38, height: dragging ? 13 : 10)
                    .position(x: proxy.size.width / 2, y: y)
            }
            .contentShape(.rect)
            .gesture(DragGesture(minimumDistance: 0)
                .updating($dragging) { _, active, _ in active = true }
                .onChanged { drag in set(min(1, max(0, 1 - (drag.location.y - 6) / travel))) })
            .animation(Motion.resolve(Motion.snappy, reduceMotion: reduceMotion), value: active)
        }
        .frame(minHeight: 88)
        .onHover { hovered = $0 }
        .focusable(true, interactions: .activate)
        .contentShape(.focusEffect, .rect(cornerRadius: Metrics.innerRadius))
        .onKeyPress(keys: [.upArrow, .rightArrow, .leftArrow, .downArrow], phases: [.down, .repeat]) { key in
            set(level + (key.key == .upArrow || key.key == .rightArrow ? 0.05 : -0.05))
            return .handled
        }
        .accessibilityElement()
        .accessibilityLabel(String(localized: "Volume"))
        .accessibilityValue(level.formatted(.percent.precision(.fractionLength(0))))
        .accessibilityAdjustableAction { set(level + ($0 == .increment ? 0.05 : -0.05)) }
    }
}

private struct SoundStrip: View {
    let sound: Sound
    let direction: SoundDirection
    var choosesDevice = false
    var showsTitle = false
    var detail = false

    var body: some View {
        let device = sound.state.selected(direction)
        VStack(alignment: .leading, spacing: 4) {
            if showsTitle {
                Text(direction.title).font(.tileTitle).tileSecondary().padding(.bottom, 6)
            }
            HStack(spacing: 9) {
                MuteButton(sound: sound, direction: direction)
                if choosesDevice, let device {
                    MenuPicker(selection: Binding(get: { device.id }, set: { sound.change(.select($0), on: direction) }),
                               options: sound.state.devices(direction).map { PickerOption(value: $0.id, label: $0.name, icon: $0.symbol) },
                               label: direction.title, fillsWidth: true)
                        .debugAnchor("sound-choose:\(direction.rawValue)")
                        .help(device.name)
                } else {
                    Text(detail ? direction.title : device?.name ?? direction.title)
                        .font(.tileTitle).lineLimit(2).minimumScaleFactor(0.85)
                        .frame(maxWidth: .infinity, alignment: .leading).allowsHitTesting(false)
                }
                if !choosesDevice { percentage }
            }
            if let device, let level = device.level {
                HStack(spacing: 9) {
                    GlassSlider(value: Binding(get: { level * 100 }, set: { sound.change(.level(device.id, $0 / 100), on: direction) }),
                                in: 0...100, step: 1, unit: "%", label: direction.levelTitle)
                        .opacity(device.muted == true ? 0.6 : 1)
                        .debugAnchor("sound-level:\(direction.rawValue)")
                    if choosesDevice { percentage }
                }
            } else {
                Text(device == nil ? String(localized: "No device connected") : String(localized: "Fixed volume"))
                    .font(.system(size: 12)).tileSecondary()
                    .frame(minHeight: Metrics.controlHeight).allowsHitTesting(false)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var percentage: some View {
        if let percent = sound.state.selected(direction)?.percent {
            Text(percent).font(.rowValue.weight(.semibold)).tickingValue().fixedSize().allowsHitTesting(false)
        }
    }
}

struct SoundDetail: View {
    @Environment(SystemActions.self) private var actions
    @Environment(PanelState.self) private var panel

    var body: some View {
        VStack(spacing: 10) {
            if panel.isExpanded {
                HStack(alignment: .top, spacing: 30) {
                    devices(.output)
                    devices(.input)
                }
            } else {
                devices(.output)
                Hairline()
                devices(.input)
            }
            if let error = actions.sound.error {
                Text(error).font(.rowLabel).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
        }
        .debugAnchor("sound-detail")
    }

    private func devices(_ direction: SoundDirection) -> some View {
        let sound = actions.sound
        return VStack(spacing: 6) {
            SoundStrip(sound: sound, direction: direction, detail: true)
            ForEach(sound.state.devices(direction)) { device in
                let selected = sound.state.selected(direction)?.id == device.id
                Button {
                    sound.change(.select(device.id), on: direction)
                } label: {
                    HStack(spacing: 9) {
                        SymbolImage(device.symbol).frame(width: 25)
                        Text(device.name).frame(maxWidth: .infinity, alignment: .leading)
                        if selected { Image(systemName: "checkmark").fontWeight(.semibold) }
                    }
                    .font(.rowLabel).frame(minHeight: 24)
                    .contentShape(.rect)
                }
                .buttonStyle(RowButtonStyle())
                .accessibilityLabel(device.name).accessibilityAddTraits(selected ? .isSelected : [])
                .debugAnchor("sound-\(direction.rawValue):\(device.id)")
            }
        }
    }
}
