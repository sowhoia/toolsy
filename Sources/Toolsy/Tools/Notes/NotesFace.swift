import SwiftUI

struct NotesFace: View {
    let span: TileSpan
    var isLive = false
    @Environment(NotesModel.self) private var notes
    @State private var draft = ""
    @FocusState private var focused: Bool

    var body: some View {
        Group {
            if span.columns == 1 && span.rows == 1 {
                ToolPlate(title: String(localized: "New note"), symbol: "square.and.pencil",
                          note: String(localized: "Notes: \(notes.notes.count)"), span: span)
                    .overlay { if isLive { hitArea(String(localized: "New note")) { notes.add("") } } }
            } else {
                let note = span.rows > 1 ? notes.notes.first : notes.notes.max { $0.edited < $1.edited }
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 5) {
                        Image(systemName: note?.pinned == true ? "pin.fill" : "note.text")
                        Text(PanelTab.notes.label).lineLimit(1)
                        Spacer(minLength: 0)
                        if span.columns > 1 { Text(verbatim: "\(notes.notes.count)").monospacedDigit() }
                    }
                    .font(.tileTitle).tileSecondary().allowsHitTesting(false)
                    if let note {
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Text(note.title)
                                .font(.system(size: span.columns > 1 ? 15 : 13, weight: .semibold))
                                .lineLimit(span.rows > 1 ? 2 : 1)
                                .layoutPriority(1)
                            if span.columns >= 3 && span.rows == 1 {
                                Text(note.preview).font(.system(size: 12)).lineLimit(1).tileSecondary()
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .overlay { if isLive { hitArea(note.title) { notes.open(note.id) } } }
                        .debugAnchor("notes-tile-title")
                        if span.rows > 1 { excerpt(note) }
                    }
                    Spacer(minLength: 0)
                    if span.columns > 1 && span.rows == 1 {
                        jot
                    } else if let note, span.rows > 1 {
                        Text(note.edited, format: .dateTime.day().month().hour().minute())
                            .font(.caption).monospacedDigit().tileSecondary().lineLimit(1).allowsHitTesting(false)
                    } else if note == nil {
                        Text("New note").font(.tileTitle)
                            .overlay { if isLive { hitArea(String(localized: "New note")) { notes.add("") } } }
                    }
                }
                .padding(Metrics.gridTilePadding)
                .frame(maxWidth: .infinity, minHeight: span.minHeight, maxHeight: .infinity, alignment: .topLeading)
            }
        }
        .allowsHitTesting(isLive)
    }

    private func hitArea(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Color.clear.contentShape(.rect) }
            .buttonStyle(RowButtonStyle())
            .accessibilityLabel(title)
    }

    private var jot: some View {
        HStack(spacing: 6) {
            Image(systemName: "plus").font(.caption).foregroundStyle(.secondary)
            if isLive {
                TextField(String(localized: "Quick note"), text: $draft, prompt: Text(verbatim: ""))
                    .textFieldStyle(.plain).tint(.ink).focused($focused)
                    .placeholder(String(localized: "Quick note"), shown: draft.isEmpty)
                    .onSubmit {
                        guard !draft.trimmingCharacters(in: .whitespaces).isEmpty else { return }
                        notes.add(draft)
                        // Nothing is added to notes that cannot be read.
                        if notes.readError == nil { draft = "" }
                    }
                    .debugAnchor("notes-jot")
            } else { Text("Quick note").foregroundStyle(.secondary) }
            if focused { Image(systemName: "return").font(.caption) }
        }
        .font(.rowLabel)
        .padding(.vertical, 3)
        .overlay(alignment: .top) { Hairline() }
    }

    @ViewBuilder private func excerpt(_ note: Note) -> some View {
        let tasks = note.tasks
        if tasks.isEmpty {
            Text(note.preview).font(.rowLabel).tileSecondary().lineLimit(5).allowsHitTesting(false)
        } else {
            if span.columns > 1, tasks.count <= 3, !note.preview.isEmpty, note.preview != tasks.first?.label {
                Text(note.preview).font(.system(size: 12)).tileSecondary().lineLimit(1).allowsHitTesting(false)
            }
            ForEach(tasks.prefix(span.columns == 1 ? 3 : 4)) { task in
                HStack(spacing: 6) {
                    CheckBox(task.label, state: task.done ? .on : .off) { _ in
                        if isLive { notes.toggle(task, in: note) }
                    }
                    .debugAnchor("notes-task:\(task.id)")
                    Text(task.label).font(.system(size: 12)).lineLimit(1)
                        .strikethrough(task.done).opacity(task.done ? 0.65 : 1)
                        .allowsHitTesting(false)
                }
                .frame(height: 21)
            }
        }
    }
}
