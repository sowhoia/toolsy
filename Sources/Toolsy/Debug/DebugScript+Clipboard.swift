#if DEBUG
import AppKit

extension DebugScript.Runner {
    /// clipboard sample | many | empty | denied | off | search [text] | select <index> | copy <index>
    /// clipboard delete <index> | pin <index> | undo | clear | status
    /// clipboard popup | find [text] | pick <index> | capture <name> operates on the non-key quick picker.
    /// clipboard snippets | edit <index> | mark <index> | range <index> | join | delete-marked | recognise <index>
    /// Indices start at zero in the filtered list. Only the stand's private Clipboard folder is used.
    func clipboard(_ rest: String) async throws {
        let model = app.toolbox.clipboard
        guard model.isSimulated else { throw ScriptError("clipboard needs scratch data") }
        try await waitFor("clipboard history") { !model.isLoading }
        let parts = rest.split(separator: " ", maxSplits: 1).map(String.init)
        let argument = parts.count == 2 ? parts[1] : ""
        switch parts.first {
        case "popup": model.togglePopup()
        case "find": model.popup?.query = argument
        case "pick":
            guard let popup = model.popup, let index = Int(argument), popup.entries.indices.contains(index) else {
                throw ScriptError("unknown popup entry")
            }
            model.copy(popup.entries[index], fromPopup: true)
        case "capture":
            guard let window = model.popup?.window, !argument.isEmpty, !argument.contains("/") else {
                throw ScriptError("open the popup and give the capture a name")
            }
            let frame = window.frame
            showBackdrop(covering: frame, behind: window)
            try await Task.sleep(for: .milliseconds(450))
            guard frame == window.frame, window.isVisible, foreignWindows(over: frame).isEmpty else {
                throw ScriptError("clipboard popup is moving or covered")
            }
            try await screencapture(frame, to: argument)
        case "off": model.setEnabled(false)
        case "empty", "denied": model.simulate([], denied: rest == "denied")
        case "sample", "many":
            let ru = Bundle.main.preferredLocalizations.first == "ru"
            let now = Date()
            func clip(_ content: ClipPayload, _ name: String, _ seconds: Int, pinned: Bool = false) -> ClipEntry {
                let source = ClipSource(id: "test." + name, name: name)
                return ClipEntry(record: .init(source: source, date: now.addingTimeInterval(-Double(seconds)), pinned: pinned),
                                 payload: content)
            }
            let folder = app.toolbox.shelf.files.root.appending(path: "Clipboard", directoryHint: .isDirectory)
            let plan = folder.appending(path: ru ? "План съёмки.txt" : "Shot list.txt")
            let address = ru ? "Студия «Север», зал 4\nЛесная улица, 12\nВход со двора, второй этаж."
                             : "North Studio, room 4\n12 Forest Street\nUpstairs, entrance through the courtyard."
            let schedule = ru ? "В субботу встречаемся у студии в 10:30.\n\nСначала снимем портреты на террасе. После обеда перейдём в зал с большими окнами.\n\nЗахвати, пожалуйста, отражатель и штатив."
                              : "Meet outside the studio at 10:30 on Saturday.\n\nWe’ll take portraits on the terrace first, then move to the room with the tall windows after lunch.\n\nPlease bring a reflector and a tripod."
            try ToolFile.write(Data(schedule.utf8), to: plan, replacing: true)
            var entries = [
                clip(.text(schedule), ru ? "Сообщения" : "Messages", 18),
                clip(.text("#F28B62"), "Figma", 140),
                clip(.text("https://unsplash.com/collections"), "Safari", 900),
                clip(.picture(try clipboardPicture(ru), .png), ru ? "Просмотр" : "Preview", 1700),
                clip(.files([plan]), "Finder", 3900),
                clip(.text(address), ru ? "Заметки" : "Notes", 5700, pinned: true),
                clip(.text("rgb(91, 151, 220)"), "Figma", 12_000),
                clip(.text(ru ? "Свет на закате" : "Evening light"), ru ? "Почта" : "Mail", 86_400),
                clip(.text(#"{"iso":400,"aperture":2.8,"lens":"50mm"}"#), "Xcode", 105_000),
                clip(.text("https://developer.apple.com/design/"), "Safari", 190_000),
            ]
            if rest == "many" {
                for i in entries.count..<500 { entries.append(clip(.text("IMG_\(5822 - i).HEIC"), "Finder", 190_000 + i * 60)) }
            }
            model.simulate(entries)
        case "search": model.query = argument
        case "snippets":
            let ru = Bundle.main.preferredLocalizations.first == "ru"
            if model.history.snippets.isEmpty {
                for (name, text) in [(ru ? "Адрес студии" : "Studio address", ru ? "Лесная улица, 12, зал 4" : "12 Forest Street, room 4"),
                                    (ru ? "Подпись" : "Signature", ru ? "С теплом,\nАлександра" : "Best wishes,\nAlex"),
                                    (ru ? "Сроки" : "Delivery", ru ? "Пришлю фотографии к пятнице." : "I’ll send the photos by Friday.")] {
                    let draft = SnippetDraft()
                    draft.name = name
                    draft.text = text
                    model.saveSnippet(draft)
                }
            }
            model.clearSearch()
            model.kind = .snippets
        case "select", "delete", "pin", "copy", "edit", "mark", "range", "recognise":
            guard let i = Int(argument), model.results.indices.contains(i) else { throw ScriptError("unknown entry") }
            let entry = model.results[i]
            switch parts.first {
            case "select": model.selection = entry.id
            case "delete": model.delete(entry)
            case "pin": model.togglePin(entry)
            case "edit": model.draft = SnippetDraft(entry)
            case "recognise": model.recognise(entry)
            case "mark", "range": model.mark(entry, range: parts.first == "range")
            default: model.copy(entry)
            }
        case "join": model.copyMarked()
        case "delete-marked": model.deleteMarked()
        case "undo": model.undoDelete()
        case "clear": model.askToClear(includingPins: false)
        case "status":
            say("CLIPBOARD enabled=\(model.enabled) entries=\(model.history.entries.count) shown=\(model.results.count)"
                + " copied=\(model.copied != nil) error=\(model.error != nil || model.saveError != nil || model.unreadable)")
        default: throw ScriptError("unknown clipboard command")
        }
        try await Task.sleep(for: .milliseconds(250))
    }

    private func clipboardPicture(_ ru: Bool) throws -> Data {
        let image = NSImage(size: NSSize(width: 840, height: 560), flipped: false) { bounds in
            NSColor(srgbRed: 0.97, green: 0.84, blue: 0.51, alpha: 1).setFill()
            bounds.fill()
            let title = ru ? "СЕВЕР" : "NORTH"
            let subtitle = ru ? "СТУДИЯ     /     ЗАЛ 04" : "STUDIO     /     ROOM 04"
            let ink = NSColor(srgbRed: 0.1, green: 0.19, blue: 0.18, alpha: 1)
            title.draw(at: NSPoint(x: 45, y: 165), withAttributes: [.font: NSFont.systemFont(ofSize: 187, weight: .black),
                                                                      .foregroundColor: ink])
            subtitle.draw(at: NSPoint(x: 55, y: 55), withAttributes: [.font: NSFont.systemFont(ofSize: 36, weight: .bold),
                                                                        .foregroundColor: ink])
            return true
        }
        guard let tiff = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff),
              let data = bitmap.representation(using: .png, properties: [:]) else { throw ScriptError("no picture") }
        return data
    }
}
#endif
