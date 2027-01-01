import SwiftUI

@Observable
final class SnippetDraft {
    let original: ClipEntry?
    var name: String
    var text: String

    init(_ original: ClipEntry? = nil) {
        self.original = original
        name = original?.record.snippet ?? ""
        text = original?.payload.string ?? ""
    }

    var isText: Bool { original == nil || original?.payload.string != nil }
    var isValid: Bool { !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && (!isText || !text.isEmpty) }

    var entry: ClipEntry {
        let source = original?.record.source ?? ClipSource(id: "app.toolsy.snippet", name: ToolKind.clipboard.name)
        let pinned = original?.record.snippet != nil && original?.record.pinned == true
        let record = ClipEntry.Record(source: source, date: .now, pinned: pinned,
                                      snippet: name.trimmingCharacters(in: .whitespacesAndNewlines))
        if let original, !isText || original.payload.string == text {
            return ClipEntry(record: record, payload: original.payload)
        }
        return ClipEntry(record: record, payload: .text(text))
    }
}

struct SnippetEditor: View {
    @Environment(ClipboardModel.self) private var model
    @Environment(PanelState.self) private var panel
    @Bindable var draft: SnippetDraft
    @FocusState private var naming: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(draft.original?.record.snippet == nil ? String(localized: "New snippet") : String(localized: "Edit snippet"))
                .font(.headline)
            TextField(String(localized: "Snippet name"), text: $draft.name)
                .textFieldStyle(.plain)
                .font(.rowLabel)
                .focused($naming)
                .padding(10)
                .cellSurface()
                .debugAnchor("clipboard-snippet-name")
            if draft.isText {
                TextEditor(text: $draft.text)
                    .font(.system(size: 14))
                    .scrollContentBackground(.hidden)
                    .autocorrectionDisabled()
                    .frame(minHeight: 100, idealHeight: 155, maxHeight: panel.isExpanded ? .infinity : 195)
                    .padding(8)
                    .cellSurface()
                    .accessibilityLabel(String(localized: "Snippet text"))
                    .debugAnchor("clipboard-snippet-text")
            } else if let entry = draft.original {
                HStack {
                    ClipMark(entry: entry, size: 48)
                    Text(verbatim: entry.payload.title).font(.rowLabel).lineLimit(2)
                }
            }
            HStack {
                GlassButton(String(localized: "Cancel")) { model.draft = nil }
                Spacer()
                GlassButton(String(localized: "Save snippet"), kind: .prominent) {
                    model.saveSnippet(draft)
                }
                .disabled(!draft.isValid)
                .keyboardShortcut("s", modifiers: .command)
                .debugAnchor("clipboard-snippet-save")
            }
        }
        .padding(Metrics.gridTilePadding)
        .frame(maxWidth: 640)
        .onAppear { naming = true }
    }
}
