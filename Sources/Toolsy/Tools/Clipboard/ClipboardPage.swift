import SwiftUI

struct ClipboardPage: View {
    @Environment(ClipboardModel.self) private var model
    @Environment(PanelState.self) private var panel
    @Environment(HotKeys.self) private var keys
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var searching: Bool

    var body: some View {
        let entries = model.results
        let selected = entries.first(where: { $0.id == model.selection }) ?? entries.first
        VStack(spacing: Metrics.tileSpacing) {
            if !panel.isExpanded {
                PageHeader(title: PanelTab.clipboard.label, showsBack: true, onBack: {
                    if model.preview != nil || model.apps != nil { _ = model.escape() }
                    else { panel.pop() }
                }) {
                    EmptyView()
                } accessory: {
                    if model.enabled, model.apps == nil, model.preview == nil, model.draft == nil {
                        IconButton("hand.raised", label: String(localized: "Ignore an app…"), action: model.listApps)
                            .debugAnchor("clipboard-ignore")
                        if model.pauseLabel == nil {
                            IconButton("pause", label: String(localized: "Pause for 15 minutes")) { model.pause() }
                                .debugAnchor("clipboard-pause")
                        }
                    }
                    if model.apps == nil, model.preview == nil, model.draft == nil,
                       model.enabled || !model.history.entries.isEmpty { options }
                }
            }
            if model.isLoading {
                ProgressView().controlSize(.small).padding()
            } else if model.unreadable {
                InlineBanner(String(localized: "Can’t read clipboard history. Your files are unchanged. Check the folder or update Toolsy."),
                             action: .init(title: String(localized: "Retry"), perform: model.start))
            } else {
                if let error = model.saveError {
                    InlineBanner(error, action: .init(title: String(localized: "Retry"), perform: model.save))
                }
                if let error = model.error {
                    InlineBanner(error, onDismiss: { model.error = nil })
                }
                if !model.enabled {
                    welcome
                } else if let apps = model.apps {
                    ClipAppPicker(apps: apps)
                } else if !panel.isExpanded, let id = model.preview, let entry = entries.first(where: { $0.id == id }) {
                    ClipPreview(entry: entry)
                        .frame(height: min(400, panel.maxPageHeight - 64))
                } else {
                    ClipStatus(keys: keys)
                    if model.denied {
                        InlineBanner(String(localized: "Allow Toolsy in Privacy & Security, Paste from Other Apps."), kind: .warning,
                                     action: .init(title: String(localized: "Open System Settings")) { model.settings(accessibility: false) })
                    } else if model.asks {
                        InlineBanner(String(localized: "To stop macOS asking about every copy, allow Toolsy in Privacy & Security, Paste from Other Apps."),
                                     kind: .warning,
                                     action: .init(title: String(localized: "Open System Settings")) { model.settings(accessibility: false) })
                    }
                    if model.needsAccessibility {
                        InlineBanner(String(localized: "Allow Toolsy in Accessibility to paste directly. For now, items are copied."),
                                     kind: .warning, action: .init(title: String(localized: "Open System Settings")) {
                            model.settings(accessibility: true)
                        })
                    }
                    if model.draft == nil, model.turn == nil, model.pauseLabel == nil, !model.history.entries.isEmpty,
                       model.history.settings.dismissedKeyTip != true,
                       // Settings say when the keys cannot be read. An offer here would replace them unasked.
                       keys.error == nil, keys.canSuggest(.clipboard) {
                        keyTip
                    }
                    if let draft = model.draft {
                        SnippetEditor(draft: draft)
                    } else if panel.isExpanded {
                        GeometryReader { box in
                            HStack(alignment: .top, spacing: 16) {
                                list(entries, selected: selected)
                                    .frame(width: selected == nil ? nil : min(460, max(332, box.size.width * 0.42)))
                                if !model.marked.isEmpty { MarkedPreview(entries: model.markedEntries) }
                                else if let selected { ClipPreview(entry: selected).id(selected.id) }
                            }
                        }
                    } else {
                        list(entries, selected: selected)
                    }
                }
            }
        }
        .frame(maxHeight: panel.isExpanded ? .infinity : panel.maxPageHeight, alignment: .top)
        .background {
            ToolPageKeys(panel: panel, page: .clipboard, escape: model.escape) { key in
                model.press(key) { searching = true }
            }
        }
        .onChange(of: model.query) { model.selection = model.results.first?.id }
        .onChange(of: model.kind) { model.selection = model.results.first(where: { $0.id == model.selection })?.id ?? model.results.first?.id }
        .onChange(of: panel.isSearching) { if !panel.isSearching { searching = model.enabled } }
        .onChange(of: panel.isExpanded) { model.preview = nil }
        .onChange(of: model.preview) { searching = model.preview == nil }
        .onChange(of: model.apps) { searching = model.apps == nil }
        .onAppear { model.refreshAccess(); searching = model.enabled }
        .onChange(of: model.enabled) { searching = model.enabled }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.refreshAccess()
        }
    }

    private var welcome: some View {
        VStack(spacing: 16) {
            Image(systemName: "doc.on.clipboard")
                .font(.system(size: 34, weight: .medium)).accessibilityHidden(true)
            VStack(spacing: 6) {
                Text("Clipboard history").font(.system(size: 21, weight: .bold))
                Text("Find and reuse what you copy on this Mac.")
                    .font(.rowLabel)
                Text("macOS may ask for clipboard access.")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
            }
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            GlassButton(String(localized: "Keep what I copy"), kind: .prominent) { model.setEnabled(true) }
                .keyboardShortcut(.defaultAction)
                .debugAnchor("clipboard-enable")
        }
        .padding(.vertical, 38)
        .frame(maxWidth: .infinity, maxHeight: panel.isExpanded ? .infinity : nil)
        .overlay(alignment: .topTrailing) {
            if panel.isExpanded, !model.history.entries.isEmpty { options }
        }
    }

    /// The list at the pointer has no key until the user wants one, and nothing else would tell that it is there.
    private var keyTip: some View {
        let caps = HotKeyAction.clipboard.suggested.caps
        return HStack(spacing: 10) {
            HStack(spacing: 3) {
                ForEach(caps.indices, id: \.self) { index in Text(verbatim: caps[index]).shortcutLabel() }
            }
            .accessibilityElement(children: .ignore).accessibilityLabel(caps.joined())
            Text("Open it over any app").font(.system(size: 12, weight: .medium)).lineLimit(2)
            Spacer(minLength: 0)
            GlassButton(String(localized: "Turn On")) { model.error = keys.suggest(.clipboard) }
                .debugAnchor("clipboard-key")
            Button(action: model.dismissKeyTip) {
                Image(systemName: "xmark").font(.system(size: 10, weight: .bold)).frame(width: 20, height: 20)
            }
            .buttonStyle(RowButtonStyle()).foregroundStyle(.secondary).accessibilityLabel(String(localized: "Dismiss"))
        }
        .padding(.leading, Metrics.gridTilePadding).padding(.trailing, 8).padding(.vertical, 8)
        .groupSurface()
    }

    private var options: some View {
        IconMenu("slider.horizontal.3", label: String(localized: "Clipboard settings")) {
            if model.enabled {
                Button(String(localized: "New snippet"), systemImage: "plus") { model.draft = SnippetDraft() }
                if model.marked.count > 1 {
                    Button(String(localized: "Paste in turn"), systemImage: "list.number", action: model.startTurn)
                }
                Divider()
                ClipPauseMenu()
                Picker(String(localized: "Keep for"), selection: Binding(get: { model.history.settings.retention },
                                                                        set: { model.setRetention($0) })) {
                    ForEach(ClipRetention.allCases, id: \.self) { period in Text(period.name).tag(period) }
                }
                Toggle(String(localized: "Paste directly"), isOn: Binding(get: { model.history.settings.pasteDirectly },
                                                                           set: { model.setDirectPaste($0) }))
                Menu(String(localized: "Excluded apps")) {
                    Button(String(localized: "Ignore an app…"), systemImage: "plus", action: model.listApps)
                    Divider()
                    ForEach(model.history.settings.excluded.keys.sorted(), id: \.self) { id in
                        let name = model.history.settings.excluded[id] ?? id
                        Button(String(localized: "Allow \(name)")) { model.include(id) }
                    }
                }
                Divider()
                Button(String(localized: "Stop keeping copies"), systemImage: "pause.circle") { model.setEnabled(false) }
            }
            if !model.history.entries.isEmpty {
                Button(String(localized: "Clear history…"), systemImage: "trash", role: .destructive) {
                    model.askToClear(includingPins: false)
                }
                .disabled(model.history.entries.allSatisfy(\.record.pinned))
                if model.history.entries.contains(where: \.record.pinned) {
                    Button(String(localized: "Clear history and pins…"), role: .destructive) {
                        model.askToClear(includingPins: true)
                    }
                }
            }
        }
        .debugAnchor("clipboard-settings")
    }

    private func list(_ entries: [ClipEntry], selected: ClipEntry?) -> some View {
        @Bindable var model = model
        return VStack(spacing: Metrics.tileSpacing) {
            if !model.history.entries.isEmpty || !model.history.snippets.isEmpty || !model.query.isEmpty || model.kind != nil {
                HStack(spacing: 8) {
                    ProgramSearchField(query: $model.query, prompt: String(localized: "Search clipboard"))
                        .focused($searching)
                        .onSubmit { if !model.marked.isEmpty { model.copyMarked() } else if let selected { model.copy(selected) } }
                        .debugAnchor("clipboard-search")
                    if panel.isExpanded { options }
                }
                HStack(spacing: 4) {
                    filter(nil)
                    ForEach(ClipKind.allCases, id: \.self) { kind in filter(kind) }
                    Spacer(minLength: 2)
                    if !model.marked.isEmpty {
                        Text(model.marked.count.formatted()).font(.caption.bold()).monospacedDigit()
                            .accessibilityLabel(String(localized: "Selected: \(model.marked.count)"))
                    } else if model.kind == .snippets {
                        IconButton("plus", label: String(localized: "New snippet")) { model.draft = SnippetDraft() }
                            .debugAnchor("clipboard-snippet-new")
                    } else {
                        Text(entries.count.formatted()).font(.system(size: 12, weight: .medium)).monospacedDigit()
                            .foregroundStyle(.secondary)
                            .accessibilityLabel(String(localized: "Items: \(entries.count)"))
                    }
                }
                .padding(.horizontal, Metrics.gridTilePadding)
            } else if panel.isExpanded {
                options.frame(maxWidth: .infinity, alignment: .trailing)
            }
            if entries.isEmpty {
                if model.kind == .snippets && model.history.snippets.isEmpty {
                    EmptyState(String(localized: "Save text you use often"), symbol: ClipKind.snippets.symbol,
                               actionTitle: String(localized: "New snippet"), action: { model.draft = SnippetDraft() })
                        .padding(.vertical, 24)
                        .frame(maxHeight: panel.isExpanded ? .infinity : nil)
                } else if model.kind != nil || !model.query.isEmpty {
                    EmptyState(String(localized: "Nothing found"), symbol: "magnifyingglass",
                               actionTitle: String(localized: "Clear the search"), action: model.clearSearch)
                        .padding(.vertical, 24)
                        .frame(maxHeight: panel.isExpanded ? .infinity : nil)
                } else if !model.denied {
                    EmptyState(String(localized: "Waiting for your first copy"), symbol: "doc.on.doc",
                               message: String(localized: "Copy text, a link, a picture or a file to see it here."))
                        .padding(.vertical, 24)
                        .frame(maxHeight: panel.isExpanded ? .infinity : nil)
                }
            } else {
                rows(entries, selected: selected)
            }
            if !model.marked.isEmpty {
                HStack(spacing: 6) {
                    IconButton("xmark", label: String(localized: "Clear selection"), action: model.clearMarks)
                    IconButton("trash", label: String(localized: "Delete selected"), action: model.deleteMarked)
                        .debugAnchor("clipboard-delete-marked")
                    Spacer(minLength: 0)
                    if model.marked.count > 1 {
                        GlassButton(String(localized: "Paste in turn"), action: model.startTurn)
                            .debugAnchor("clipboard-turn")
                    }
                    GlassButton(String(localized: "Copy lines"), kind: .prominent, action: model.copyMarked)
                        .disabled(model.recognising != nil)
                        .debugAnchor("clipboard-copy-marked")
                }
                .padding(.horizontal, 3)
            } else if model.removed != nil {
                HStack {
                    if model.removedCount == 1 { Text("Entry deleted").font(.rowLabel) }
                    else { Text("Deleted: \(Int(model.removedCount))").font(.rowLabel) }
                    Spacer()
                    GlassButton(String(localized: "Undo"), icon: "arrow.uturn.backward", action: model.undoDelete)
                        .debugAnchor("clipboard-undo")
                }
                .padding(.horizontal, Metrics.gridTilePadding)
            } else if let selected, selected.record.snippet != nil {
                HStack(spacing: 8) {
                    let i = model.history.snippets.firstIndex(where: { $0.id == selected.id }) ?? 0
                    IconButton("arrow.up", label: String(localized: "Move up")) { model.moveSnippet(selected, by: -1) }
                        .disabled(i == 0)
                    IconButton("arrow.down", label: String(localized: "Move down")) { model.moveSnippet(selected, by: 1) }
                        .disabled(i + 1 == model.history.snippets.count)
                    Spacer()
                    GlassButton(String(localized: "Edit snippet"), icon: "pencil") { model.draft = SnippetDraft(selected) }
                        .debugAnchor("clipboard-snippet-edit")
                    if !panel.isExpanded {
                        IconMenu("ellipsis", label: String(localized: "Actions")) { ClipMenu(entry: selected) }
                    }
                }
                .padding(.horizontal, 5)
            } else if let selected, !panel.isExpanded {
                HStack(spacing: 6) {
                    Text(model.pastes ? String(localized: "↩ Paste") : String(localized: "↩ Copy"))
                    if selected.payload.string != nil { Text("⇧↩ Plain text") }
                    Spacer(minLength: 0)
                    IconButton("eye", label: String(localized: "Show preview") + "  ⌘Y") {
                        model.selection = selected.id
                        model.preview = selected.id
                    }
                    .debugAnchor("clipboard-preview")
                    IconButton(selected.record.pinned ? "pin.slash" : "pin",
                               label: selected.record.pinned ? String(localized: "Unpin") : String(localized: "Pin")) {
                        model.togglePin(selected)
                    }
                    .debugAnchor("clipboard-pin")
                    IconMenu("ellipsis", label: String(localized: "Actions")) { ClipMenu(entry: selected) }
                        .debugAnchor("clipboard-actions")
                }
                .font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                .padding(.leading, Metrics.gridTilePadding).padding(.trailing, 5)
            }
        }
    }

    private func filter(_ kind: ClipKind?) -> some View {
        let label = kind?.name ?? String(localized: "All")
        return Button {
            withAnimation(Motion.resolve(Motion.snappy, reduceMotion: reduceMotion)) {
                model.kind = model.kind == kind ? nil : kind
            }
        } label: {
            Group {
                if let kind {
                    SymbolImage(kind.symbol, renderingMode: .monochrome).font(.system(size: 13, weight: .medium))
                } else {
                    Text(label).font(.tileTitle).lineLimit(1).fixedSize().padding(.horizontal, 7)
                }
            }
            .frame(minWidth: panel.isExpanded ? 32 : 34, minHeight: 28)
        }
        .buttonStyle(WorkspaceRowStyle(selected: model.kind == kind))
        .accessibilityLabel(label)
        .accessibilityAddTraits(model.kind == kind ? .isSelected : [])
        .help(label)
        .debugAnchor("clipboard-filter:\(kind?.rawValue ?? "all")")
    }

    private func rows(_ entries: [ClipEntry], selected: ClipEntry?) -> some View {
        ScrollViewReader { reader in
            ScrollView {
                LazyVStack(spacing: 1) {
                    ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                        ClipboardEntryRow(entry: entry, index: index,
                                          selected: model.marked.isEmpty ? selected?.id == entry.id : model.marked.contains(entry.id))
                            .id(entry.id)
                    }
                }
                .padding(5)
            }
            .scrollIndicators(panel.isExpanded ? .automatic : .hidden)
            .scrollBounceBehavior(.basedOnSize)
            .clipShape(.rect(cornerRadius: Metrics.tileRadius))
            .onAppear { if let selected { reader.scrollTo(selected.id) } }
            .onChange(of: selected?.id) { _, id in
                if let id { reader.scrollTo(id) }
            }
            .onChange(of: model.copied) { _, id in
                if let id { reader.scrollTo(id) }
            }
            .debugAnchor("clipboard-list")
        }
        .frame(idealHeight: panel.isExpanded ? nil : min(CGFloat(entries.count) * 52 + 10, max(90, panel.maxPageHeight - 170)),
               maxHeight: panel.isExpanded ? .infinity : nil)
        .groupSurface()
    }
}

struct ClipPauseMenu: View {
    @Environment(ClipboardModel.self) private var model

    var body: some View {
        if model.pauseLabel == nil {
            Button(String(localized: "Pause for 15 minutes"), systemImage: "pause") { model.pause() }
            Button(String(localized: "Pause until I resume")) { model.pause(until: .distantFuture) }
        } else {
            Button(String(localized: "Resume"), systemImage: "play", action: model.resume)
        }
    }
}

struct ClipStatus: View {
    var keys: HotKeys?
    @Environment(ClipboardModel.self) private var model

    var body: some View {
        if let label = model.pauseLabel {
            HStack(spacing: 8) {
                Image(systemName: "pause.fill").font(.caption)
                Text(label).font(.rowLabel).monospacedDigit()
                Spacer(minLength: 0)
                GlassButton(String(localized: "Resume"), action: model.resume)
                    .debugAnchor("clipboard-resume")
            }
            .padding(.leading, Metrics.gridTilePadding).padding(.trailing, 8).padding(.vertical, 7)
            .groupSurface()
        }
        if let turn = model.turn {
            VStack(spacing: 7) {
                HStack(spacing: 7) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(turn.progress).font(.rowLabel).monospacedDigit()
                        if let next = model.nextInTurn {
                            Text("Next: \(next.title)").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    Spacer(minLength: 0)
                    if let keys, !keys.refused.contains(.pasteNext), let key = keys.bindings[.pasteNext] {
                        Text(verbatim: key.caps.joined()).font(.caption).foregroundStyle(.secondary)
                    }
                    GlassButton(model.pastes ? String(localized: "Paste") : String(localized: "Copy"), action: model.pasteNext)
                        .debugAnchor("clipboard-next")
                    IconButton("xmark", label: String(localized: "End turn"), action: model.endTurn)
                        .debugAnchor("clipboard-end")
                }
                if let keys, keys.error == nil, keys.canSuggest(.pasteNext) {
                    let caps = HotKeyAction.pasteNext.suggested.caps
                    HStack(spacing: 10) {
                        HStack(spacing: 3) {
                            ForEach(caps.indices, id: \.self) { index in Text(verbatim: caps[index]).shortcutLabel() }
                        }
                        .accessibilityElement(children: .ignore).accessibilityLabel(caps.joined())
                        Text("Paste next").font(.system(size: 12, weight: .medium)).lineLimit(2)
                        Spacer(minLength: 0)
                        GlassButton(String(localized: "Turn On")) { model.error = keys.suggest(.pasteNext) }
                            .debugAnchor("clipboard-turn-key")
                    }
                }
            }
            .padding(.leading, Metrics.gridTilePadding).padding(.trailing, 8).padding(.vertical, 7)
            .groupSurface()
        }
    }
}

private struct MarkedPreview: View {
    let entries: [ClipEntry]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Selected: \(entries.count)").font(.headline).monospacedDigit()
            Hairline()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                        HStack(alignment: .top, spacing: 10) {
                            Text((index + 1).formatted()).font(.caption.bold().monospacedDigit())
                                .foregroundStyle(.secondary).frame(minWidth: 16, minHeight: 22)
                            ClipMark(entry: entry, size: 22)
                            Text(verbatim: entry.payload.string ?? entry.title)
                                .font(.system(size: 14)).lineSpacing(3)
                                .frame(maxWidth: .infinity, minHeight: 22, alignment: .leading)
                        }
                        if index + 1 < entries.count { Hairline() }
                    }
                }
            }
        }
        .padding(18)
        .groupSurface()
    }
}

private struct ClipAppPicker: View {
    let apps: [ToolChoice]
    @Environment(ClipboardModel.self) private var model
    @FocusState private var focused: Bool
    @State private var query = ""
    @State private var selection = 0

    var body: some View {
        let rows = apps.filter { $0.matches(query) }
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Ignore an app").font(.headline).padding(.leading, Metrics.gridTilePadding)
                Spacer()
                GlassButton(String(localized: "Choose…")) { Task { await model.chooseApp() } }
                    .debugAnchor("clipboard-app-choose")
            }
            HStack(spacing: 8) {
                ProgramSearchField(query: $query, prompt: String(localized: "Search apps"))
                    .focused($focused)
                    .onSubmit { if rows.indices.contains(selection) { choose(rows[selection]) } }
                    .onKeyPress(keys: [.upArrow, .downArrow], phases: [.down, .repeat]) { key in
                        selection = max(0, min(rows.count - 1, selection + (key.key == .downArrow ? 1 : -1)))
                        return .handled
                    }
                    .debugAnchor("clipboard-app-search")
                GlassButton(String(localized: "Cancel")) { model.apps = nil }
                    .debugAnchor("clipboard-app-cancel")
            }
            if rows.isEmpty {
                EmptyState(String(localized: "Nothing found"), symbol: "magnifyingglass").padding(.vertical, 24)
            } else {
                ScrollViewReader { reader in
                    ScrollView {
                        LazyVStack(spacing: 1) {
                            ForEach(Array(rows.enumerated()), id: \.element.id) { i, app in
                                Button { choose(app) } label: {
                                    HStack(spacing: 10) {
                                        if let icon = model.icon(ClipSource(id: app.id, name: app.name)) {
                                            Image(nsImage: icon).resizable().frame(width: 24, height: 24)
                                        } else {
                                            Image(systemName: "app").font(.title2).frame(width: 24)
                                        }
                                        Text(verbatim: app.name).font(.rowLabel).lineLimit(1)
                                        Spacer()
                                    }
                                    .padding(.horizontal, 10).frame(height: 38).contentShape(.rect)
                                }
                                .buttonStyle(WorkspaceRowStyle(selected: selection == i))
                                .accessibilityAddTraits(selection == i ? .isSelected : [])
                                .id(i)
                                .debugAnchor("clipboard-app:\(i)")
                            }
                        }.padding(5)
                    }
                    .onChange(of: selection) { reader.scrollTo(selection) }
                    .scrollBounceBehavior(.basedOnSize)
                }
                .frame(height: min(CGFloat(rows.count) * 39 + 10, 340))
                .groupSurface()
            }
        }
        .frame(maxWidth: 480)
        .onAppear { focused = true }
        .onChange(of: query) { selection = 0 }
    }

    private func choose(_ app: ToolChoice) { model.exclude(ClipSource(id: app.id, name: app.name)) }
}
