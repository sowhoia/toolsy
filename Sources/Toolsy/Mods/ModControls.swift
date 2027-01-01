import SwiftUI
import ToolsyEngine
import ToolsyShared

/// A mod's controls (`ui` or a widget's `detail`), rendered as MOD_FORMAT.md "Interface" specifies:
/// top-level sections become tiles; the controls between them stand on the panel.
struct ModControls: View {
    let mod: Mod
    private let controls: [ModControl]
    private let blocks: [ModInterface.Block]

    init(mod: Mod, controls: [ModControl]) {
        self.mod = mod
        self.controls = controls
        blocks = ModInterface.blocks(of: controls)
    }

    init(mod: Mod) {
        self.init(mod: mod, controls: mod.manifest.ui)
    }

    var body: some View {
        ForEach(blocks) { block in
            switch block {
            case .section(let index):
                ModControlView(mod: mod, control: controls[index], path: [index])
            case .group(let indices):
                ControlGroupRows(mod: mod, controls: controls, indices: indices)
            }
        }
    }
}

/// Top-level controls between sections, shown as one untitled group while any of them is visible.
private struct ControlGroupRows: View {
    let mod: Mod
    let controls: [ModControl]
    let indices: [Int]
    private let isAlwaysVisible: Bool

    init(mod: Mod, controls: [ModControl], indices: [Int]) {
        self.mod = mod
        self.controls = controls
        self.indices = indices
        isAlwaysVisible = indices.contains(where: { controls[$0].isAlwaysVisible })
    }

    var body: some View {
        if isAlwaysVisible || indices.contains(where: { mod.isVisible(controls[$0]) }) {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(indices, id: \.self) { index in
                    ModControlView(mod: mod, control: controls[index], path: [index])
                }
            }
            .padding(.horizontal, Metrics.gridTilePadding)
            .padding(.bottom, 6)
        }
    }
}

extension ModControl {
    /// Whether this control is unconditionally visible regardless of `mod.state`: it has no `when`,
    /// and a row or section has at least one unconditionally visible child.
    var isAlwaysVisible: Bool {
        guard when == nil else { return false }
        switch kind {
        case .row(let row): return row.children.contains(where: \.isAlwaysVisible)
        case .section(let section): return section.children.contains(where: \.isAlwaysVisible)
        default: return true
        }
    }
}

extension Mod {
    /// Whether `control` is shown: its `when` holds, and a row or section has something visible inside.
    func isVisible(_ control: ModControl) -> Bool {
        if let when = control.when, !evaluate(when) { return false }
        switch control.kind {
        case .row(let row):
            return row.children.contains(where: \.isAlwaysVisible) || row.children.contains(where: isVisible)
        case .section(let section):
            return section.children.contains(where: \.isAlwaysVisible) || section.children.contains(where: isVisible)
        default:
            return true
        }
    }
}

/// One control of a mod and, for sections and rows, everything inside it. `path` is its index path
/// in `controls`, which names it for the debug script.
struct ModControlView: View {
    let mod: Mod
    let control: ModControl
    let path: [Int]
    var inRow = false
    @Environment(\.modControlPlace) private var place

    var body: some View {
        if control.isAlwaysVisible || mod.isVisible(control) {
            content
                .disabled(control.disabled.map(mod.evaluate) ?? false)
                .modifier(ControlHelp(text: control.help))
                .debugAnchor("\(mod.id)/\(path.map(String.init).joined(separator: "."))")
        }
    }

    @ViewBuilder
    private var content: some View {
        switch control.kind {
        case .section(let section):
            SectionControl(mod: mod, section: section, path: path)
        case .row(let row):
            EqualColumns(spacing: 8) {
                ForEach(row.children.indices, id: \.self) { index in
                    ModControlView(mod: mod, control: row.children[index], path: path + [index], inRow: true)
                }
            }
        case .divider:
            if !inRow { SectionBreak() }
        case .toggle(let toggle): ToggleControl(mod: mod, toggle: toggle)
        case .slider(let slider): SliderControl(mod: mod, slider: slider)
        case .stepper(let stepper): StepperControl(mod: mod, stepper: stepper)
        case .picker(let picker): PickerControl(mod: mod, picker: picker)
        case .input(let input): InputControl(mod: mod, input: input)
        case .button(let button): ButtonControl(mod: mod, button: button)
        case .value(let value): ValueControl(mod: mod, value: value)
        case .stat(let stat): StatControl(mod: mod, stat: stat)
        case .text(let text): TextControl(mod: mod, text: text, isHeadline: place == .page && path == [0] && text.style == .title)
        case .gauge(let gauge): GaugeControl(mod: mod, gauge: gauge)
        case .chart(let chart): ChartControl(mod: mod, chart: chart)
        case .list(let list): ListControl(mod: mod, list: list)
        }
    }
}

/// A control's `help`: its tooltip, and the hint VoiceOver reads after its label.
struct ControlHelp: ViewModifier {
    let text: String?

    func body(content: Content) -> some View {
        if let text, !text.isEmpty {
            content
                .help(text)
                .accessibilityHint(text)
        } else {
            content
        }
    }
}

/// A section: a tile of its own at the top level, a captioned group of rows inside another section. A
/// collapsible one folds by its title; folded, its controls are not rendered, so they cost nothing.
private struct SectionControl: View {
    let mod: Mod
    let section: ModControl.Section
    let path: [Int]
    @Environment(ModsModel.self) private var model
    @Environment(\.modControlPlace) private var place

    var body: some View {
        let title = section.title.map(mod.render)
        let footer = section.footer.map(mod.render)
        let group = SectionContents(title: title, footer: footer, isExpanded: isExpanded, isNested: path.count > 1) { rows }
        if path.count == 1 {
            group
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, Metrics.gridTilePadding)
                .padding(.vertical, 10)
                .groupSurface()
        } else {
            group
        }
    }

    private var isExpanded: Binding<Bool>? {
        guard section.collapsible else { return nil }
        let folds = model.sectionFolds
        let key = SectionFolds.Key(modID: mod.id, place: place, path: path)
        return Binding(get: { !folds.isFolded(key, section: section) }, set: { folds.setFolded(!$0, key) })
    }

    private var rows: some View {
        ForEach(section.children.indices, id: \.self) { index in
            ModControlView(mod: mod, control: section.children[index], path: path + [index])
        }
    }
}

/// Nested groups share the enclosing tile, with a quieter heading.
private struct SectionContents<Content: View>: View {
    let title: String?
    let footer: String?
    let isExpanded: Binding<Bool>?
    let isNested: Bool
    @ViewBuilder let content: Content

    var body: some View {
        let title = title.flatMap { $0.isEmpty ? nil : $0 }
        // As in `SectionGroup`: only a title can fold the section.
        let expanded = title == nil || isExpanded?.wrappedValue != false
        VStack(alignment: .leading, spacing: 0) {
            if let title {
                Group {
                    if let isExpanded {
                        FoldableTitle(title, isExpanded: isExpanded)
                    } else {
                        Text(title)
                            .font(isNested ? .tileTitle : .system(size: 15, weight: .bold))
                            .foregroundStyle(isNested ? .secondary : .primary)
                            .padding(.vertical, isNested ? 0 : 3)
                            .accessibilityAddTraits(.isHeader)
                    }
                }
                .padding(.bottom, expanded ? 2 : 0)
            }
            if expanded {
                VStack(alignment: .leading, spacing: 0) {
                    SectionRows { content }
                    if let footer, !footer.isEmpty {
                        Text(footer)
                            .font(.system(size: 11.5))
                            .lineSpacing(1)
                            .padding(.vertical, 3)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .transition(.opacity)
            }
        }
    }
}
