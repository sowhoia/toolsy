import SwiftUI
import UniformTypeIdentifiers

struct ClipMark: View {
    let entry: ClipEntry
    var size: CGFloat = 28
    @Environment(ClipboardModel.self) private var model

    var body: some View {
        Group {
            if let colour = entry.payload.colour {
                let shape = RoundedRectangle(cornerRadius: size * 0.29)
                shape.fill(Tint.color(colour.hex))
                    .overlay(shape.strokeBorder(Color.primary.opacity(0.2)))
            } else if case .picture(let data, _) = entry.payload {
                ClipImage(id: entry.id, data: data, thumbnail: true)
                    .clipShape(.rect(cornerRadius: size * 0.22))
            } else if case .files(let files) = entry.payload, let file = files.first, let icon = model.fileIcon(file) {
                Image(nsImage: icon).resizable().interpolation(.high)
            } else {
                SymbolImage(entry.kind.symbol, renderingMode: .monochrome)
                    .font(.system(size: size * 0.68, weight: .medium))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

private struct ClipImage: View {
    let id: UUID
    let data: Data
    var thumbnail = false
    @State private var image: CGImage?

    var body: some View {
        GeometryReader { box in
            if let image {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .aspectRatio(contentMode: thumbnail ? .fill : .fit)
                    .frame(width: box.size.width, height: box.size.height)
                    .clipped()
            } else {
                Image(systemName: "photo")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: id) {
            let result = await Task.detached { [data, thumbnail] () -> CGImage? in
                guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
                let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                               kCGImageSourceCreateThumbnailWithTransform: true,
                                               kCGImageSourceShouldCacheImmediately: true,
                                               kCGImageSourceThumbnailMaxPixelSize: thumbnail ? 96 : 2400]
                return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
            }.value
            if !Task.isCancelled { image = result }
        }
    }
}

struct ClipboardEntryRow: View {
    let entry: ClipEntry
    let index: Int
    let selected: Bool
    @Environment(ClipboardModel.self) private var model
    @Environment(PanelState.self) private var panel

    private func when(_ now: Date) -> String {
        let date = entry.record.date
        if now.timeIntervalSince(date) < 60 { return String(localized: "Just now") }
        if Calendar.current.isDateInYesterday(date) { return String(localized: "Yesterday") }
        return date.formatted(Date.RelativeFormatStyle(presentation: .named, unitsStyle: .abbreviated,
                                                       capitalizationContext: .beginningOfSentence))
    }

    var body: some View {
        let copied = model.copied == entry.id
        Button {
            let event = NSApp.currentEvent
            if let flags = event?.modifierFlags, flags.contains(.command) || flags.contains(.shift) {
                model.mark(entry, range: flags.contains(.shift))
                return
            }
            model.selection = entry.id
            model.clearMarks()
            let plain = event?.modifierFlags.contains(.option) == true
            if !panel.isExpanded || plain || (event?.type == .leftMouseUp && event?.clickCount == 2) {
                model.copy(entry, as: plain ? entry.payload.string : nil)
            }
        } label: {
            HStack(spacing: 11) {
                ClipMark(entry: entry)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 5) {
                        if entry.record.snippet != nil {
                            Image(systemName: ClipKind.snippets.symbol).font(.caption2).accessibilityLabel(ClipKind.snippets.name)
                        }
                        if entry.record.pinned {
                            Image(systemName: "pin.fill").font(.system(size: 10)).accessibilityLabel(String(localized: "Pinned"))
                        }
                        Text(verbatim: entry.title)
                            .font(.system(size: 13, weight: .medium))
                            .truncationMode(entry.kind == .files ? .middle : .tail)
                    }
                    HStack(spacing: 5) {
                        if copied {
                            Label(String(localized: "Copied"), systemImage: "checkmark")
                        } else if model.recognising == entry.id {
                            Text("Reading text…")
                        } else if entry.record.snippet != nil {
                            Text(verbatim: entry.payload.title)
                        } else {
                            if let icon = model.icon(entry.record.source) {
                                Image(nsImage: icon).resizable().frame(width: 14, height: 14).accessibilityHidden(true)
                            }
                            Text(verbatim: entry.record.source.name)
                            Text(verbatim: "·").accessibilityHidden(true)
                            if panel.isVisible {
                                TimelineView(.everyMinute) { tick in
                                    Text(when(tick.date)).monospacedDigit().tickingValue()
                                }
                            } else {
                                Text(when(.now)).monospacedDigit()
                            }
                            if entry.kind == .picture {
                                Text(verbatim: "·").accessibilityHidden(true)
                                Text(Format.briefStorage(Int64(entry.bytes))).monospacedDigit()
                            }
                        }
                    }
                    .font(.system(size: 11))
                    .tileSecondary()
                }
                Spacer(minLength: 0)
                if let order = model.marked.firstIndex(of: entry.id) {
                    Text((order + 1).formatted()).font(.caption.bold().monospacedDigit())
                        .accessibilityLabel(String(localized: "Selection order: \(Int(order + 1))"))
                } else if panel.isExpanded, index < 9 {
                    Text(verbatim: "⌥⌘\(index + 1)").font(.system(size: 11, weight: .medium)).monospacedDigit()
                        .tileSecondary().accessibilityHidden(true)
                } else if !panel.isExpanded {
                    Color.clear.frame(width: 22)
                }
            }
            .lineLimit(1)
            .padding(.horizontal, 10)
            .frame(height: 51)
            .contentShape(.rect)
        }
        .buttonStyle(WorkspaceRowStyle(selected: selected))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityHint(panel.isExpanded ? String(localized: "Show preview") : String(localized: "Copy"))
        .contextMenu { ClipMenu(entry: entry) }
        .modifier(ClipDrag(entry: entry))
        .modifier(ClipRowShortcut(index: index, selected: selected, enabled: !panel.isExpanded && model.marked.isEmpty) {
            model.selection = entry.id
            model.preview = entry.id
        })
        .debugAnchor("clipboard-row:\(index)")
    }
}

/// Keep the eye outside the copy button. Revealing it must not move the text under the pointer.
struct ClipRowShortcut: ViewModifier {
    let index: Int
    let selected: Bool
    var enabled = true
    let preview: () -> Void
    @State private var hovered = false

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .trailing) {
                if enabled {
                    Group {
                        if hovered {
                            Button(action: preview) {
                                Image(systemName: "eye").font(.system(size: 13, weight: .medium))
                                    .frame(width: 28, height: 28).contentShape(.rect)
                            }
                            .buttonStyle(RowButtonStyle())
                            .accessibilityLabel(String(localized: "Show preview"))
                            .help(String(localized: "Show preview") + "  ⌘Y")
                        } else if index < 9 {
                            Text(verbatim: "⌘\(index + 1)").font(.system(size: 11, weight: .medium)).monospacedDigit()
                                .tileSecondary().frame(width: 28).allowsHitTesting(false).accessibilityHidden(true)
                        }
                    }
                    .onTile(.choice(selected))
                    .padding(.trailing, 6)
                }
            }
            .onHover { hovered = $0 }
    }
}

private struct ClipDrag: ViewModifier {
    let entry: ClipEntry
    @Environment(ClipboardModel.self) private var model

    @ViewBuilder
    func body(content: Content) -> some View {
        if model.isSimulated {
            content
        } else if case .files(let files) = entry.payload {
            content.gesture(DragGesture(minimumDistance: 5).onChanged { _ in
                guard let event = NSApp.currentEvent, event.type == .leftMouseDragged,
                      let view = event.window?.contentView else { return }
                let point = view.convert(event.locationInWindow, from: nil)
                let items = files.map { url in
                    let item = NSDraggingItem(pasteboardWriter: url as NSURL)
                    item.setDraggingFrame(NSRect(origin: point, size: NSSize(width: 32, height: 32)),
                                          contents: NSWorkspace.shared.icon(forFile: url.path))
                    return item
                }
                view.beginDraggingSession(with: items, event: event, source: Source.shared)
            })
        } else {
            content.onDrag {
                let provider = NSItemProvider()
                switch entry.payload {
                case .text(let text, let rtf, let html):
                    provider.registerObject(text as NSString, visibility: .all)
                    if let rtf { provider.registerDataRepresentation(for: .rtf) { done in done(rtf, nil); return nil } }
                    if let html { provider.registerDataRepresentation(for: .html) { done in done(html, nil); return nil } }
                    if let link = entry.payload.link { provider.registerObject(link as NSURL, visibility: .all) }
                case .picture(let data, let format):
                    provider.registerDataRepresentation(for: format.type) { done in done(data, nil); return nil }
                case .files: break
                }
                return provider
            }
        }
    }

    private final class Source: NSObject, NSDraggingSource {
        static let shared = Source()
        func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
            .copy
        }
    }
}

struct ClipMenu: View {
    let entry: ClipEntry
    @Environment(ClipboardModel.self) private var model
    @Environment(ShelfModel.self) private var shelf
    @Environment(NotesModel.self) private var notes
    @Environment(PanelState.self) private var panel

    var body: some View {
        if model.marked.count > 1, model.marked.contains(entry.id) {
            Button(String(localized: "Paste in turn"), systemImage: "list.number", action: model.startTurn)
            Divider()
        }
        Button(String(localized: "Copy"), systemImage: "doc.on.doc") { model.copy(entry, paste: false) }
        if let text = entry.payload.string {
            Button(String(localized: "Copy as plain text"), systemImage: "textformat") {
                model.copy(entry, as: text, paste: false)
            }
            Menu(String(localized: "Transform")) {
                ForEach(ClipTransform.allCases, id: \.self) { transform in
                    Button(transform.name) { model.transform(entry, using: transform) }
                }
            }
        }
        Button(entry.record.pinned ? String(localized: "Unpin") : String(localized: "Pin"),
               systemImage: entry.record.pinned ? "pin.slash" : "pin") { model.togglePin(entry) }
        Button(entry.record.snippet == nil ? String(localized: "Save as snippet…") : String(localized: "Edit snippet"),
               systemImage: ClipKind.snippets.symbol) { model.draft = SnippetDraft(entry) }
        Divider()
        if let url = entry.payload.link {
            Button(String(localized: "Open link"), systemImage: "arrow.up.right.square") { model.open(url) }
        }
        switch entry.payload {
        case .picture(let data, let format):
            Button(String(localized: "Copy text from picture"), systemImage: "text.viewfinder") { model.recognise(entry) }
                .disabled(model.recognising != nil)
            Button(String(localized: "Save picture…"), systemImage: "square.and.arrow.down") {
                model.savePicture(data, format: format)
            }
        case .text(let text, _, _):
            Button(String(localized: "Make a note"), systemImage: "note.text") { notes.add(text) }
        case .files(let files):
            Button(String(localized: "Show in Finder"), systemImage: "folder") { model.reveal(files) }
        }
        Button(String(localized: "Put on the shelf"), systemImage: "tray") {
            switch entry.payload {
            case .picture(let data, let format): shelf.add(data, named: String(localized: "Picture") + "." + format.rawValue)
            case .text(let text, _, _): shelf.add(Data(text.utf8), named: ToolKind.clipboard.name + ".txt")
            case .files(let files): shelf.add(files)
            }
            panel.push(.shelf)
        }
        Divider()
        if entry.record.snippet == nil, model.history.settings.excluded[entry.record.source.id] == nil {
            Button(String(localized: "Never keep from this app"), systemImage: "hand.raised") { model.exclude(entry.record.source) }
        }
        Button(String(localized: "Delete"), systemImage: "trash", role: .destructive) { model.delete(entry) }
    }
}

struct ClipPreview: View {
    let entry: ClipEntry
    var picker: ClipboardPopup?
    var back: (() -> Void)?
    @Environment(ClipboardModel.self) private var model
    @State private var counts: (characters: Int, words: Int)?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                if let back {
                    IconButton("chevron.left", label: String(localized: "Back"), action: back)
                        .debugAnchor("clipboard-preview-back")
                }
                if let icon = model.icon(entry.record.source) {
                    Image(nsImage: icon).resizable().frame(width: 30, height: 30)
                } else {
                    SymbolImage(entry.kind.symbol).font(.system(size: 20)).foregroundStyle(.secondary)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: entry.record.snippet ?? entry.record.source.name).font(.system(size: 14, weight: .semibold))
                        .lineLimit(1)
                    Text(entry.record.date.formatted(date: .abbreviated, time: .shortened)).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                IconButton(entry.record.pinned ? "pin.fill" : "pin",
                           label: entry.record.pinned ? String(localized: "Unpin") : String(localized: "Pin"),
                           isOn: entry.record.pinned) { model.togglePin(entry) }
                    .debugAnchor("clipboard-pin")
                if picker == nil {
                    IconMenu("ellipsis", label: String(localized: "Actions")) { ClipMenu(entry: entry) }
                }
            }
            Hairline()
            preview.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            Hairline()
            HStack {
                facts
                    .font(.system(size: 12)).foregroundStyle(.secondary).monospacedDigit()
                Spacer(minLength: 6)
                GlassButton(model.copied == entry.id ? String(localized: "Copied") : model.pastes
                            ? String(localized: "Paste") : String(localized: "Copy"),
                            icon: model.copied == entry.id ? "checkmark" : "doc.on.doc", kind: .prominent) {
                    model.copy(entry, fromPopup: picker != nil)
                }
                .debugAnchor("clipboard-copy")
            }
        }
        .padding(back == nil ? 20 : 12)
        .groupSurface()
        .task(id: entry.id) {
            guard let text = entry.payload.string else { return }
            let result = await Task.detached { (text.count, text.split(whereSeparator: \.isWhitespace).count) }.value
            if !Task.isCancelled { counts = result }
        }
    }

    @ViewBuilder private var facts: some View {
        switch entry.payload {
        case .text:
            if let counts {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Characters: \(Int(counts.characters))")
                    Text("Words: \(Int(counts.words))")
                }
            }
        case .picture:
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: entry.payload.dimensions ?? "")
                Text(Format.storage(Int64(entry.bytes)))
            }
        case .files(let urls): Text("Files: \(urls.count)")
        }
    }

    @ViewBuilder private var preview: some View {
        if let colour = entry.payload.colour {
            VStack(alignment: .leading, spacing: 14) {
                RoundedRectangle(cornerRadius: Metrics.innerRadius).fill(Tint.color(colour.hex))
                    .overlay(RoundedRectangle(cornerRadius: Metrics.innerRadius).strokeBorder(Color.primary.opacity(0.15)))
                ForEach([colour.hex, colour.rgb, colour.hsl], id: \.self) { code in
                    Button { model.copy(entry, as: code, paste: false, fromPopup: picker != nil) } label: {
                        HStack {
                            Text(verbatim: code).font(.system(size: 14, design: .monospaced))
                            Spacer()
                            Image(systemName: "doc.on.doc").foregroundStyle(.secondary)
                        }.contentShape(.rect)
                    }.buttonStyle(RowButtonStyle()).help(String(localized: "Copy"))
                }
            }
        } else {
            switch entry.payload {
            case .picture(let data, _):
                ClipImage(id: entry.id, data: data).accessibilityLabel(String(localized: "Picture"))
            case .text(let text, _, _):
                ScrollView {
                    Text(verbatim: text)
                        .font(.system(size: 16))
                        .lineSpacing(4)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            case .files(let files):
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 15) {
                        ForEach(Array(files.enumerated()), id: \.offset) { _, url in
                            HStack {
                                if let icon = model.fileIcon(url) {
                                    Image(nsImage: icon).resizable().frame(width: 36, height: 36)
                                } else { Image(systemName: "doc").font(.title2) }
                                VStack(alignment: .leading) {
                                    Text(verbatim: url.lastPathComponent).font(.rowLabel)
                                    let parent = url.deletingLastPathComponent()
                                    Text(verbatim: model.isSimulated ? parent.lastPathComponent : parent.path)
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                .textSelection(.enabled)
                            }
                        }
                    }
                }
            }
        }
    }
}
