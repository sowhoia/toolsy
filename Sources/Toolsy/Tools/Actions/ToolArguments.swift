import SwiftUI

/// The same chooser fits in the catalogue and in a tile's options. A choice is committed only by a click or Return.
struct ToolArgumentPicker: View {
    let kind: ToolKind
    /// Choosing puts a new tile on the page rather than changing one.
    var adds = false
    let onChoose: (String) -> Void
    let onCancel: () -> Void
    @Environment(PanelState.self) private var panel
    @Environment(SystemActions.self) private var actions
    @FocusState private var focused: Bool
    @State private var query = ""
    @State private var selection: String?
    @State private var entries: [ToolChoice] = []
    @State private var error: String?
    @State private var loading = true
    @State private var reload = 0
    @State private var pickingFile = false
    @State private var website = false

    private var results: [ToolChoice] {
        query.isEmpty ? entries : entries.filter { $0.matches(query) }
    }

    private var prompt: String {
        switch kind {
        case .clock: String(localized: "Search cities and countries")
        case .launch: String(localized: "Search applications")
        default: String(localized: "Search shortcuts")
        }
    }

    var body: some View {
        let choices = results
        let selected = selection ?? choices.first?.id
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                if website {
                    TextField(String(localized: "Website address"), text: $query, prompt: Text(verbatim: ""))
                        .textFieldStyle(.plain).placeholder("https://example.com", shown: query.isEmpty).font(.rowLabel).tint(.ink).focused($focused)
                        .padding(.horizontal, 12).frame(height: 32).cellSurface(radius: 16)
                        .onSubmit(chooseSite)
                        .debugAnchor("argument-address")
                } else {
                    ProgramSearchField(query: $query, prompt: prompt)
                        .focused($focused)
                        .onSubmit(chooseSelection)
                        .onKeyPress(keys: [.upArrow, .downArrow], phases: [.down, .repeat]) { key in
                            move(in: choices, down: key.key == .downArrow)
                            return .handled
                        }
                        .debugAnchor("argument-query")
                }
                GlassButton(String(localized: "Cancel"), action: cancel)
                    .debugAnchor("argument-cancel")
            }
            if website {
                let valid = ToolChoice.website(query) != nil
                if !valid && !query.isEmpty {
                    Text("Enter an HTTP or HTTPS address.").font(.rowLabel).foregroundStyle(.orange)
                }
                GlassButton(adds ? String(localized: "Add website") : String(localized: "Choose website"), icon: "globe", kind: .prominent,
                            fillsWidth: true, action: chooseSite)
                    .disabled(!valid).debugAnchor("argument-choose-website")
            } else {
                if kind == .launch {
                    HStack(spacing: 8) {
                        GlassButton(String(localized: "File or folder…"), icon: "folder", fillsWidth: true) {
                            pickingFile = true
                        }
                        .task(id: pickingFile) {
                            guard pickingFile else { return }
                            defer { pickingFile = false }
                            if let url = await actions.calls.choose(panel), !Task.isCancelled { onChoose(url.absoluteString) }
                        }
                        .debugAnchor("argument-file")
                        GlassButton(String(localized: "Website"), icon: "globe", fillsWidth: true) {
                            query = ""
                            website = true
                            focused = true
                        }
                        .debugAnchor("argument-website")
                    }
                }
                if loading {
                    ProgressView().controlSize(.small).frame(maxWidth: .infinity).padding()
                } else if let error {
                    EmptyState(error, symbol: "exclamationmark.triangle", actionTitle: String(localized: "Try again")) {
                        reload += 1
                    }
                } else if choices.isEmpty {
                    if kind == .shortcut && entries.isEmpty {
                        EmptyState(String(localized: "No shortcuts yet"), symbol: kind.symbol,
                                   message: String(localized: "Create a shortcut in Shortcuts, then try again."),
                                   actionTitle: String(localized: "Refresh")) { reload += 1 }
                    } else {
                        EmptyState(String(localized: "Nothing found"), symbol: "magnifyingglass")
                    }
                } else {
                    list(choices, selected: selected)
                }
            }
        }
        .padding(.horizontal, 5)
        .background(ToolPageKeys(panel: panel, page: panel.currentPage, escape: {
            if query.isEmpty { cancel() } else { query = ""; focused = true }
            return true
        }, press: { key in
            guard key.modifiers.isEmpty, !website else { return false }
            if focused && (key.code == 36 || key.code == 76) {
                chooseSelection()
                return true
            }
            if key.code == 125 || key.code == 126 {
                move(in: choices, down: key.code == 125)
                return true
            }
            return false
        }))
        .onChange(of: query) { selection = nil }
        .onChange(of: kind, initial: true) {
            website = false
            query = ""
            selection = nil
            focused = true
        }
        .task(id: "\(kind.rawValue)-\(reload)") { await load() }
    }

    private func list(_ choices: [ToolChoice], selected: String?) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(Array(choices.enumerated()), id: \.element.id) { index, item in
                        Button { onChoose(item.id) } label: {
                            HStack(spacing: 9) {
                                if kind == .launch, let url = URL(string: item.id) {
                                    CommandAppIcon(url: url).frame(width: 24, height: 24)
                                } else if kind == .shortcut {
                                    Image(systemName: kind.symbol).foregroundStyle(.secondary)
                                }
                                Text(item.name).font(.rowLabel.weight(.medium)).lineLimit(1)
                                if !item.detail.isEmpty {
                                    Text(item.detail).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                                }
                                Spacer(minLength: 2)
                                if kind == .clock, let zone = TimeZone(identifier: item.id) {
                                    if panel.isVisible {
                                        TimelineView(.everyMinute) { tick in
                                            Text(CityTime(zone: zone, at: tick.date).time).font(.rowValue).tickingValue()
                                        }.fixedSize()
                                    }
                                } else if item.running {
                                    Text("Running").font(.system(size: 11)).foregroundStyle(.secondary)
                                }
                                Image(systemName: "return").font(.system(size: 11)).foregroundStyle(.secondary)
                                    .opacity(selected == item.id ? 1 : 0).accessibilityHidden(true)
                            }
                            .padding(.horizontal, 8).frame(height: 32)
                            .contentShape(.rect)
                            .background { if selected == item.id { Color.clear.cellSurface(isSelected: true) } }
                        }
                        .buttonStyle(RowButtonStyle())
                        .accessibilityAddTraits(selected == item.id ? .isSelected : [])
                        .debugAnchor("argument-result:\(index)")
                        .id(item.id)
                    }
                }
                .padding(.horizontal, 8).padding(.vertical, 4)
            }
            .frame(height: min(34 * CGFloat(choices.count) + 8, panel.isExpanded ? 314 : 212))
            .onChange(of: selected) { if let selected { proxy.scrollTo(selected) } }
        }
    }

    private func load() async {
        loading = true
        error = nil
        do {
            let loaded: [ToolChoice]
            switch kind {
            case .clock: loaded = await ToolChoice.cities()
            case .launch: loaded = try await actions.calls.applications()
            case .shortcut: loaded = try await actions.listShortcuts()
            default: throw ActionError.unavailable
            }
            guard !Task.isCancelled else { return }
            entries = loaded
        } catch {
            guard !Task.isCancelled else { return }
            self.error = error.localizedDescription
        }
        loading = false
    }

    private func move(in choices: [ToolChoice], down: Bool) {
        guard !choices.isEmpty else { return }
        let index = choices.firstIndex { $0.id == selection } ?? 0
        selection = choices[(index + (down ? 1 : -1) + choices.count) % choices.count].id
    }

    private func chooseSite() {
        if let url = ToolChoice.website(query) { onChoose(url.absoluteString) }
    }

    private func chooseSelection() {
        guard !loading, error == nil else { return }
        let choices = results
        if let choice = choices.first(where: { $0.id == selection }) ?? choices.first { onChoose(choice.id) }
    }

    private func cancel() {
        if website { website = false; query = ""; focused = true }
        else { onCancel() }
    }
}
