import SwiftUI
import UniformTypeIdentifiers

struct NotesPage: View {
    @Environment(NotesModel.self) private var notes
    @Environment(PanelState.self) private var panel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var searching: Bool

    private var compactEditor: Bool { !panel.isExpanded && notes.isEditing && notes.current != nil }
    private var height: CGFloat { max(170, panel.maxPageHeight - Metrics.headerHeight - Metrics.tileSpacing) }

    var body: some View {
        VStack(spacing: Metrics.tileSpacing) {
            if !panel.isExpanded {
                PageHeader(title: PanelTab.notes.label, showsBack: true, onBack: back) {
                    EmptyView()
                } accessory: {
                    if compactEditor, let note = notes.current { controls(note) }
                    else if !notes.notes.isEmpty { newNote }
                }
            }
            if let problem = notes.readError {
                InlineBanner(problem, action: .init(title: String(localized: "Retry"), perform: notes.load))
            } else {
                if let problem = notes.error { InlineBanner(problem, onDismiss: { notes.error = nil }) }
                if notes.removed != nil, !compactEditor {
                    HStack {
                        Text("Note deleted").font(.rowLabel)
                        Spacer()
                        GlassButton(String(localized: "Undo"), icon: "arrow.uturn.backward", action: notes.undoDelete)
                            .debugAnchor("notes-undo")
                    }
                    .padding(.horizontal, Metrics.gridTilePadding)
                }
                if notes.notes.isEmpty {
                    VStack(spacing: 4) {
                        EmptyState(String(localized: "Keep a thought here"), symbol: "note.text",
                                   message: String(localized: "Notes are saved automatically on this Mac."))
                        newNote
                    }
                    .padding(.vertical, 36)
                    .frame(maxHeight: panel.isExpanded ? .infinity : nil)
                } else if panel.isExpanded {
                    GeometryReader { geometry in
                        HStack(alignment: .top, spacing: 16) {
                            list.frame(width: min(400, max(276, geometry.size.width * 0.36)))
                            if let note = notes.current ?? notes.results.first {
                                editor(note)
                            } else {
                                EmptyState(String(localized: "No matching notes"), symbol: "magnifyingglass",
                                           actionTitle: String(localized: "Clear the search")) { notes.query = "" }
                                    .frame(maxHeight: .infinity)
                            }
                        }
                    }
                } else if let note = notes.current, compactEditor {
                    editor(note).frame(height: min(height, max(286, contentHeight + 94)))
                } else {
                    list
                }
            }
        }
        .frame(maxHeight: panel.isExpanded ? .infinity : height + Metrics.headerHeight + Metrics.tileSpacing, alignment: .top)
        .animation(Motion.resolve(Motion.snappy, reduceMotion: reduceMotion), value: compactEditor)
        .background { ToolPageKeys(panel: panel, page: .notes, escape: escape, press: press) }
        .onChange(of: notes.query) {
            if !notes.query.isEmpty || !notes.isEditing { notes.selected = notes.results.first?.id }
        }
        .onChange(of: searching) { if searching && panel.isExpanded { notes.endEditing() } }
        .onChange(of: notes.focusRequest) { searching = false }
        .onDisappear { notes.save() }
    }

    private var newNote: some View {
        GlassButton(String(localized: "New note"), icon: "square.and.pencil", kind: .prominent) { notes.add("") }
            .keyboardShortcut("n", modifiers: .command)
            .debugAnchor("notes-new")
    }

    private var list: some View {
        @Bindable var notes = notes
        let results = notes.results
        return VStack(spacing: 8) {
            HStack(spacing: 8) {
                ProgramSearchField(query: $notes.query, prompt: panel.isExpanded ? String(localized: "Search") : String(localized: "Search notes"))
                    .focused($searching)
                    .debugAnchor("notes-search")
                if panel.isExpanded { newNote }
            }
            if results.isEmpty {
                if !panel.isExpanded {
                    EmptyState(String(localized: "No matching notes"), symbol: "magnifyingglass",
                               actionTitle: String(localized: "Clear the search")) { notes.query = "" }
                }
            } else {
                ScrollViewReader { reader in
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(Array(results.enumerated()), id: \.element.id) { index, note in
                                row(note, selected: (notes.selected ?? (panel.isExpanded ? results.first?.id : nil)) == note.id)
                                    .id(note.id)
                                    .debugAnchor("notes-row:\(index)")
                            }
                        }
                        .padding(6)
                    }
                    .scrollIndicators(.hidden)
                    .frame(height: panel.isExpanded ? nil : min(height - 40, CGFloat(results.count) * 62 + 12))
                    .groupSurface()
                    .clipShape(.rect(cornerRadius: Metrics.tileRadius))
                    .onChange(of: notes.selected) { _, id in if let id { reader.scrollTo(id) } }
                    .onChange(of: notes.query) { if let id = results.first?.id { reader.scrollTo(id, anchor: .top) } }
                }
            }
        }
    }

    private func row(_ note: Note, selected: Bool) -> some View {
        let surface = TileSurface.choice(selected)
        let open = note.tasks.filter { !$0.done }.count
        return Button { notes.open(note.id) } label: {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    if note.pinned {
                        Image(systemName: "pin.fill").font(.caption).accessibilityLabel(String(localized: "Pinned"))
                    }
                    Text(note.title).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                    Spacer(minLength: 0)
                    if open > 0 {
                        Label("\(open)", systemImage: "checklist").font(.caption).monospacedDigit()
                            .accessibilityLabel(String(localized: "Open tasks: \(Int(open))"))
                    }
                }
                HStack(spacing: 8) {
                    Text(note.edited, format: Calendar.current.isDateInToday(note.edited) ? .dateTime.hour().minute() : .dateTime.day().month())
                        .monospacedDigit().fixedSize()
                    Text(note.preview).lineLimit(1)
                }
                .font(.system(size: 12)).tileSecondary()
            }
            .frame(height: 54)
            .padding(.horizontal, 8)
            .contentShape(.rect)
            .onTile(surface)
            .background { if selected { RoundedRectangle(cornerRadius: 14).fill(Color.ink) } }
        }
        .buttonStyle(RowButtonStyle())
        .padding(.vertical, 4)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .contextMenu {
            Button(note.pinned ? String(localized: "Unpin note") : String(localized: "Pin note")) { notes.pin(note.id) }
            Button(String(localized: "Delete note"), role: .destructive) { notes.delete(note.id) }
        }
    }

    @State private var contentHeight: CGFloat = 0

    private func editor(_ note: Note) -> some View {
        let tasks = note.tasks
        let open = tasks.filter { !$0.done }.count
        return VStack(spacing: 12) {
            if panel.isExpanded {
                HStack(spacing: 8) {
                    Text(note.edited, format: .dateTime.day().month().hour().minute()).font(.caption).foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    controls(note)
                }
                Hairline()
            }
            NoteEditor(note: note, model: notes, focus: notes.isEditing ? notes.focusRequest : nil,
                       contentHeight: $contentHeight)
                .id(note.id)
                .overlay(alignment: .topLeading) {
                    if note.text.isEmpty {
                        Text("Start writing…").font(.system(size: 21, weight: .bold)).foregroundStyle(.secondary)
                            .allowsHitTesting(false)
                    }
                }
                .accessibilityActions {
                    ForEach(tasks) { task in
                        Button(task.label) { notes.toggle(task, in: note) }
                    }
                }
                .debugAnchor("notes-text")
            Hairline()
            HStack(spacing: 12) {
                Text("Characters: \(note.text.count)")
                Text("Words: \(Int(note.words))")
                Spacer(minLength: 0)
                if !tasks.isEmpty { Text("Open tasks: \(Int(open))") }
            }
            .font(.caption).monospacedDigit().foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.85)
        }
        .padding(panel.isExpanded ? 20 : Metrics.gridTilePadding)
        .groupSurface()
    }

    @ViewBuilder private func controls(_ note: Note) -> some View {
        IconButton(note.pinned ? "pin.fill" : "pin", label: note.pinned ? String(localized: "Unpin note") : String(localized: "Pin note"),
                   isOn: note.pinned) { notes.pin(note.id) }.debugAnchor("notes-pin")
        IconButton("doc.on.doc", label: String(localized: "Copy note")) {
            do { try notes.exchange.copy([note.text as NSString]) } catch { notes.error = error.localizedDescription }
        }
        .disabled(note.text.isEmpty).debugAnchor("notes-copy")
        IconButton("square.and.arrow.up", label: String(localized: "Share note")) {
            do { try notes.exchange.share([note.text]) } catch { notes.error = error.localizedDescription }
        }
        .disabled(note.text.isEmpty).debugAnchor("notes-share")
        IconMenu("ellipsis", label: String(localized: "Note actions")) {
            Button(String(localized: "Save as text…"), systemImage: "doc.plaintext") { export(note, ext: "txt") }
            Button(String(localized: "Save as Markdown…"), systemImage: "doc.richtext") { export(note, ext: "md") }
            Divider()
            Button(String(localized: "Delete note"), systemImage: "trash", role: .destructive) { notes.delete(note.id) }
        }
        .debugAnchor("notes-actions")
    }

    private func export(_ note: Note, ext: String) {
        guard !notes.isSimulated else { return }
        Task {
            let picker = NSSavePanel()
            picker.allowedContentTypes = [UTType(filenameExtension: ext) ?? .plainText]
            picker.nameFieldStringValue = String(note.title.prefix(64)).replacingOccurrences(of: "/", with: "-") + "." + ext
            picker.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
            let response = await panel.holdingOpen { await picker.begin() }
            guard response == .OK, let url = picker.url else { return }
            do {
                try await Task.detached { try ToolFile.write(Data(note.text.utf8), to: url) }.value
            } catch { notes.error = error.localizedDescription }
        }
    }

    private func back() {
        if compactEditor { notes.endEditing() } else { panel.pop() }
    }

    private func escape() -> Bool {
        if compactEditor { back(); return true }
        if !notes.query.isEmpty { notes.query = ""; return true }
        if panel.isExpanded && notes.isEditing {
            notes.endEditing()
            searching = true
            return true
        }
        if !panel.isExpanded { panel.pop(); return true }
        return false
    }

    private func press(_ key: ToolPageKeys.Key) -> Bool {
        let rows = notes.results
        let target = notes.isEditing ? notes.current : rows.first { $0.id == notes.selected } ?? rows.first
        if key.modifiers == .command {
            switch key.code {
            case 45: notes.add("")
            // While a note is being written, the same keys delete a line of it.
            case 51 where !key.inField || searching: if let target { notes.delete(target.id) }
            case 6 where !compactEditor && !notes.isEditing && notes.removed != nil: notes.undoDelete()
            default: return false
            }
            return true
        }
        guard !compactEditor, !(key.inField && !searching), key.modifiers.subtracting(.shift).isEmpty else { return false }
        let index = rows.firstIndex { $0.id == notes.selected }
        switch key.code {
        case 125, 126:
            guard !rows.isEmpty else { return false }
            let next = key.code == 125 ? (index ?? -1) + 1 : (index ?? rows.count) - 1
            notes.selected = rows[min(rows.count - 1, max(0, next))].id
        case 36, 76:
            if let target { notes.open(target.id) }
        default:
            guard !key.inField, key.text.first?.isLetter == true || key.text.first?.isNumber == true else { return false }
            notes.query += key.text
            searching = true
        }
        return true
    }
}
