import AppKit
import SwiftUI

/// Formatting is presentation only. The string, pasteboard and undo history all keep the original task syntax.
struct NoteEditor: NSViewRepresentable {
    let note: Note
    let model: NotesModel
    let focus: Int?
    @Binding var contentHeight: CGFloat
    @Environment(\.colorScheme) private var scheme

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        let editor = Editor(frame: .zero)
        editor.isRichText = false
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.isAutomaticLinkDetectionEnabled = false
        editor.isContinuousSpellCheckingEnabled = !model.isSimulated
        editor.isGrammarCheckingEnabled = false
        editor.allowsUndo = true
        editor.drawsBackground = false
        editor.textContainer?.widthTracksTextView = true
        editor.textContainer?.lineFragmentPadding = 0
        editor.autoresizingMask = [.width]
        editor.isHorizontallyResizable = false
        editor.isVerticallyResizable = true
        editor.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        editor.setAccessibilityLabel(String(localized: "Note text"))
        editor.model = model
        editor.noteID = note.id
        editor.measured = { height in
            if contentHeight != height { contentHeight = height }
        }
        if model.isSimulated { editor.unregisterDraggedTypes() }
        scroll.documentView = editor
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let editor = scroll.documentView as? Editor else { return }
        if editor.string != note.text || editor.scheme != scheme {
            if editor.string != note.text {
                editor.string = note.text
                editor.history.removeAllActions()
            }
            editor.scheme = scheme
            editor.format()
        }
        if let focus, focus != editor.lastFocus {
            editor.lastFocus = focus
            DispatchQueue.main.async { [weak editor] in
                guard let editor, editor.model?.isEditing == true else { return }
                editor.window?.makeFirstResponder(editor)
            }
        }
    }

    final class Editor: NSTextView {
        weak var model: NotesModel?
        var noteID: UUID?
        var lastFocus: Int?
        var measured: ((CGFloat) -> Void)?
        var scheme: ColorScheme?
        private var tasks: [NoteTask] = []
        private var links: [NSTextCheckingResult] = []
        private var restyling: Task<Void, Never>?
        private static let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
        let history = UndoManager()
        override var undoManager: UndoManager? { history }

        override func becomeFirstResponder() -> Bool {
            guard super.becomeFirstResponder() else { return false }
            if let noteID, let model {
                model.selected = noteID
                model.isEditing = true
            }
            return true
        }

        override func setFrameSize(_ newSize: NSSize) {
            super.setFrameSize(newSize)
            guard let measured else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, let layoutManager, let textContainer else { return }
                measured(ceil(layoutManager.usedRect(for: textContainer).height))
            }
        }

        override func didChangeText() {
            super.didChangeText()
            if let noteID { model?.edit(noteID, text: string) }
            restyling?.cancel()
            guard !hasMarkedText(), let length = textStorage?.length else { return }
            guard length > 20_000 else { return format() }
            // Going over all of a long text for every letter would hold the letters up.
            tasks = NoteTask.parse(string)
            links = []
            restyling = Task { [weak self] in
                do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
                if let self, !hasMarkedText() { format() }
            }
        }

        func format() {
            guard let storage = textStorage else { return }
            let range = NSRange(location: 0, length: storage.length)
            let ink = NSColor(Color.ink)
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineSpacing = 5
            let font = NSFont.systemFont(ofSize: 14)
            let body: [NSAttributedString.Key: Any] = [
                .font: font, .foregroundColor: ink, .paragraphStyle: paragraph,
            ]
            insertionPointColor = ink
            selectedTextAttributes = [.backgroundColor: ink.withAlphaComponent(0.19)]
            tasks = NoteTask.parse(string)
            links = Self.detector?.matches(in: string, range: range).filter {
                ["https", "http", "mailto"].contains($0.url?.scheme?.lowercased() ?? "")
            } ?? []
            storage.beginEditing()
            storage.setAttributes(body, range: range)
            let source = string as NSString
            let first = source.lineRange(for: .init(location: 0, length: 0))
            storage.addAttribute(.font, value: NSFont.systemFont(ofSize: 21, weight: .bold), range: first)
            for link in links { storage.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: link.range) }
            for task in tasks {
                let length = task.marker.length
                let spacing = (21 - (source.substring(with: task.marker) as NSString).size(withAttributes: body).width) / CGFloat(length)
                storage.addAttributes([.foregroundColor: NSColor.clear, .kern: spacing, .font: font], range: task.marker)
                if task.done {
                    let line = source.lineRange(for: task.marker)
                    let start = NSMaxRange(task.marker)
                    storage.addAttributes([.foregroundColor: NSColor.secondaryLabelColor, .strikethroughStyle: 1],
                                          range: NSRange(location: start, length: NSMaxRange(line) - start))
                }
            }
            storage.endEditing()
            typingAttributes = body
            needsDisplay = true
            window?.invalidateCursorRects(for: self)
        }

        private func rect(for range: NSRange) -> NSRect {
            guard let layoutManager, let textContainer else { return .zero }
            let glyphs = layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            let rect = layoutManager.boundingRect(forGlyphRange: glyphs, in: textContainer)
            return rect.offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y)
        }

        override func draw(_ dirtyRect: NSRect) {
            super.draw(dirtyRect)
            for task in tasks {
                let bounds = rect(for: task.marker)
                guard bounds.intersects(dirtyRect) else { continue }
                let symbol = task.done ? "checkmark.circle.fill" : "circle"
                let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
                    .withSymbolConfiguration(.init(hierarchicalColor: NSColor(Color.ink)))
                image?.draw(in: NSRect(x: bounds.minX, y: bounds.midY - 8, width: 16, height: 16))
            }
        }

        override func resetCursorRects() {
            super.resetCursorRects()
            for task in tasks { addCursorRect(rect(for: task.marker), cursor: .pointingHand) }
            for link in links { addCursorRect(rect(for: link.range), cursor: .pointingHand) }
        }

        override func mouseDown(with event: NSEvent) {
            let point = convert(event.locationInWindow, from: nil)
            if let task = tasks.first(where: { rect(for: $0.marker).contains(point) }) {
                insertText(task.replacement, replacementRange: task.marker)
            } else if let link = links.first(where: {
                rect(for: $0.range).contains(point) && NSLocationInRange(characterIndexForInsertion(at: point), $0.range)
            }), let url = link.url, let model, !event.modifierFlags.contains(.option) {
                do { try model.exchange.open(url) } catch { model.error = error.localizedDescription }
            } else {
                super.mouseDown(with: event)
            }
        }

        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            // Every view of the window is asked, also while the search beside the editor has the insertion point.
            guard window?.firstResponder === self else { return super.performKeyEquivalent(with: event) }
            let modifiers = event.modifierFlags.intersection([.command, .shift, .option, .control])
            if modifiers == [.command, .shift], event.keyCode == 6 { history.redo(); return true }
            guard modifiers == .command else { return super.performKeyEquivalent(with: event) }
            switch event.keyCode {
            case 6: history.undo()
            case 0: selectAll(nil)
            case 7: if model?.isSimulated == false { cut(nil) }
            case 8: if model?.isSimulated == false { copy(nil) }
            case 9: if model?.isSimulated == false { pasteAsPlainText(nil) }
            default: return super.performKeyEquivalent(with: event)
            }
            return true
        }
    }
}
