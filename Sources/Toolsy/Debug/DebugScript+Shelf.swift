#if DEBUG
import AppKit

extension DebugScript.Runner {
    /// shelf sample | text <text> | select <index> [index…] | all | remove | clear | undo | search [text]
    /// shelf zip | pdf | half | ocr. Select by zero-based indices. Only the stand's own files are used.
    func shelf(_ rest: String) async throws {
        let shelf = app.toolbox.shelf
        guard shelf.isSimulated else { throw ScriptError("shelf needs scratch data") }
        let words = rest.split(separator: " ", maxSplits: 1)
        let text = words.count > 1 ? String(words[1]) : ""
        switch words.first {
        case "sample":
            let ru = Bundle.main.preferredLocalizations.first == "ru"
            let poster = try shelfPoster(ru: ru)
            shelf.add(Data((ru ? "Встретимся на набережной в 17:00" : "Meet on the waterfront at 5 pm").utf8),
                      named: ru ? "План на субботу.txt" : "Saturday plans.txt")
            let link = try PropertyListSerialization.data(fromPropertyList: ["URL": "https://example.org/festival"], format: .xml, options: 0)
            shelf.add(link, named: ru ? "Программа.webloc" : "Programme.webloc")
            shelf.add(poster, named: ru ? "Летний фестиваль.png" : "Summer festival.png")
            await shelf.waitForWork()
            if let file = shelf.items.first { shelf.perform(.merge, on: [file]) }
            await shelf.waitForWork()
            shelf.add(try shelfPoster(ru: ru, evening: true), named: ru ? "Афиша.png" : "Poster.png")
        case "text": shelf.add(Data(text.utf8), named: "Note.txt")
        case "select":
            shelf.deselect()
            for word in text.split(separator: " ") {
                guard let index = Int(word), shelf.items.indices.contains(index) else { throw ScriptError("unknown item") }
                shelf.select(shelf.items[index].id, command: true)
            }
        case "all": shelf.selectAll()
        case "remove": shelf.remove(shelf.selected)
        case "clear": shelf.remove(Set(shelf.items.map(\.id)))
        case "undo": shelf.undo()
        case "search": shelf.query = text
        case "zip": shelf.perform(.compress, on: shelf.targets)
        case "pdf": shelf.perform(.merge, on: shelf.targets)
        case "half": shelf.perform(.convert(.half), on: shelf.targets)
        case "ocr": shelf.perform(.recognise, on: shelf.targets)
        default: throw ScriptError("unknown shelf command")
        }
        await shelf.waitForWork()
        if let error = shelf.error ?? shelf.readError { throw ScriptError(error) }
    }

    private func shelfPoster(ru: Bool, evening: Bool = false) throws -> Data {
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 720, pixelsHigh: 900, bitsPerSample: 8,
                                           samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                           bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: bitmap) else { throw ScriptError("no bitmap context") }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = context
        let paper = evening ? NSColor(srgbRed: 0.15, green: 0.19, blue: 0.34, alpha: 1)
                            : NSColor(srgbRed: 1, green: 0.63, blue: 0.35, alpha: 1)
        let ink = evening ? NSColor(srgbRed: 0.99, green: 0.9, blue: 0.64, alpha: 1) : NSColor.black
        paper.setFill()
        NSRect(x: 0, y: 0, width: 720, height: 900).fill()
        func printLine(_ string: String, y: CGFloat, size: CGFloat) {
            (string as NSString).draw(at: NSPoint(x: 44, y: y), withAttributes: [
                .font: NSFont.systemFont(ofSize: size, weight: .bold), .foregroundColor: ink,
            ])
        }
        printLine(ru ? "ФЕСТИВАЛЬ   /   18:00" : "FESTIVAL   /   18:00", y: 810, size: 32)
        printLine(ru ? "Лето" : "Summer", y: 562, size: 144)
        printLine(ru ? "у моря" : "at sea", y: 430, size: 144)
        printLine(evening ? "09.08" : "08.08", y: 24, size: 145)
        guard let data = bitmap.representation(using: .png, properties: [:]) else { throw ScriptError("no PNG data") }
        return data
    }
}
#endif
