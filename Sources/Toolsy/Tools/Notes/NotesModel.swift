import Foundation
import Observation

nonisolated struct Note: Codable, Identifiable, Equatable, Sendable {
    var id = UUID()
    var text: String
    var edited = Date()
    var pinned = false

    var title: String {
        let line = text.prefix { !$0.isNewline }.trimmingCharacters(in: .whitespaces)
        return line.isEmpty ? String(localized: "New note") : line
    }

    var preview: String {
        let line = text.drop(while: { !$0.isNewline }).drop(while: \.isWhitespace).prefix { !$0.isNewline }
        let value = String(line.prefix(180))
        return NoteTask.parse(value).first?.label ?? value
    }

    var words: Int {
        let body = NSMutableString(string: text)
        for task in tasks.reversed() { body.deleteCharacters(in: task.marker) }
        return (body as String).split(whereSeparator: \.isWhitespace).count
    }
    var tasks: [NoteTask] { NoteTask.parse(text) }
}

/// Ranges stay in UTF-16, the coordinates used by NSTextView, even after a flag or a composed character.
nonisolated struct NoteTask: Identifiable, Equatable {
    let marker: NSRange
    let label: String
    let done: Bool
    var id: Int { marker.location }
    var replacement: String {
        if marker.length == 2 { return "[x]" }
        if marker.length == 3 { return done ? "[]" : "[x]" }
        return done ? "- [ ]" : "- [x]"
    }

    static func parse(_ text: String) -> [Self] {
        let source = text as NSString
        var result: [Self] = [], start = 0, end = 0, contentEnd = 0
        while start < source.length {
            source.getLineStart(nil, end: &end, contentsEnd: &contentEnd, for: NSRange(location: start, length: 0))
            defer { start = end }
            let length = contentEnd - start
            guard length >= 3 else { continue }
            let prefix = source.substring(with: NSRange(location: start, length: min(6, length)))
            guard let pattern = ["- [ ] ", "- [x] ", "- [X] ", "[] ", "[x] ", "[X] "].first(where: prefix.hasPrefix) else { continue }
            let marker = NSRange(location: start, length: pattern.utf16.count - 1)
            let label = source.substring(with: NSRange(location: NSMaxRange(marker) + 1, length: length - marker.length - 1))
            result.append(Self(marker: marker, label: label, done: pattern.lowercased().contains("x")))
        }
        return result
    }
}

/// A single writer serialises background saves with the last synchronous flush when Toolsy quits.
@Observable
final class NotesModel {
    private nonisolated struct Saved: Codable, Sendable {
        var version = 1
        var notes: [Note]
    }

    private let file: URL
    private weak var panel: PanelState?
    let isSimulated: Bool
    var exchange: ToolExchange { isSimulated ? .simulated : .live }
    @ObservationIgnored private let writer = DispatchQueue(label: "Toolsy.notes", qos: .utility)
    @ObservationIgnored private var pending: Task<Void, Never>?
    @ObservationIgnored private var dirty = false

    private(set) var notes: [Note] = []
    private(set) var removed: Note?
    private(set) var readError: String?
    var error: String?
    var query = ""
    var selected: UUID?
    var isEditing = false
    var focusRequest = 0

    init(file: URL, panel: PanelState? = nil, isSimulated: Bool = true) {
        self.file = file
        self.panel = panel
        self.isSimulated = isSimulated
        load()
    }

    func load() {
        do {
            if let saved = try ToolFile.read(Saved.self, from: file) {
                guard saved.version == 1, Set(saved.notes.map(\.id)).count == saved.notes.count,
                      saved.notes.allSatisfy({ $0.edited.timeIntervalSince1970.isFinite }) else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                notes = saved.notes
                sort()
            } else {
                notes = []
            }
            readError = nil
        } catch {
            readError = String(localized: "Couldn’t read \(file.lastPathComponent). The file was left unchanged. \(error.localizedDescription)")
        }
    }

    private func sort() {
        notes.sort { $0.pinned != $1.pinned ? $0.pinned : $0.edited > $1.edited }
    }

    var results: [Note] {
        let words = query.split(whereSeparator: \.isWhitespace)
        return words.isEmpty ? notes : notes.filter { note in words.allSatisfy { note.text.localizedStandardContains($0) } }
    }

    var current: Note? { notes.first { $0.id == selected } }

    func open(_ id: UUID) {
        selected = id
        isEditing = true
        focusRequest &+= 1
        panel?.push(.notes)
    }

    func add(_ text: String) {
        guard readError == nil else { panel?.push(.notes); return }
        let note = Note(text: text)
        notes.insert(note, at: 0)
        sort()
        query = ""
        open(note.id)
        changed()
    }

    func edit(_ id: UUID, text: String) {
        guard let index = notes.firstIndex(where: { $0.id == id }), notes[index].text != text else { return }
        notes[index].text = text
        notes[index].edited = .now
        sort()
        changed()
    }

    func toggle(_ task: NoteTask, in note: Note) {
        guard notes.contains(where: { $0.id == note.id && $0.text == note.text }), note.tasks.contains(task) else { return }
        edit(note.id, text: (note.text as NSString).replacingCharacters(in: task.marker, with: task.replacement))
    }

    func pin(_ id: UUID) {
        guard let index = notes.firstIndex(where: { $0.id == id }) else { return }
        notes[index].pinned.toggle()
        sort()
        changed()
    }

    func delete(_ id: UUID) {
        guard let index = notes.firstIndex(where: { $0.id == id }) else { return }
        removed = notes.remove(at: index)
        if selected == id {
            isEditing = false
            selected = results.first?.id
        }
        changed()
    }

    func undoDelete() {
        guard let removed else { return }
        notes.append(removed)
        sort()
        self.removed = nil
        query = ""
        selected = removed.id
        changed()
    }

    /// What was typed may no longer fit the search. A note the list does not show must not stay chosen.
    func endEditing() {
        isEditing = false
        if !results.contains(where: { $0.id == selected }) { selected = results.first?.id }
    }

    func matches(_ query: String) async -> [ToolMatch] {
        await Self.ranked(notes, by: query).map { note, detail in
            ToolMatch(id: note.id.uuidString, title: note.title, detail: detail, symbol: ToolKind.notes.symbol) { [weak self] in
                self?.query = ""
                self?.open(note.id)
            }
        }
    }

    @concurrent private nonisolated static func ranked(_ notes: [Note], by query: String) async -> [(Note, detail: String)] {
        let terms = query.split(whereSeparator: \.isWhitespace)
        let ranked = notes.compactMap { note -> (Int, Note)? in
            guard !Task.isCancelled, terms.allSatisfy({ note.text.localizedStandardContains($0) }) else { return nil }
            let title = note.title
            if let match = title.localizedStandardRange(of: query), match.lowerBound == title.startIndex {
                return (match.upperBound == title.endIndex ? 0 : 1, note)
            }
            return (terms.allSatisfy { title.localizedStandardContains($0) } ? 2 : 3, note)
        }
        return ranked.sorted { $0.0 < $1.0 }.prefix(8).map { rank, note in
            (note, rank < 3 ? note.preview : ToolMatch.excerpt(of: note.text, around: query) ?? note.preview)
        }
    }

    private func changed() {
        dirty = true
        pending?.cancel()
        pending = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
            guard let self, dirty else { return }
            let snapshot = Saved(notes: notes), target = file
            let failure: String? = await withCheckedContinuation { continuation in
                writer.async { continuation.resume(returning: Self.write(snapshot, to: target)) }
            }
            guard !Task.isCancelled else { return }
            error = failure
            dirty = failure != nil
        }
    }

    func save() {
        pending?.cancel()
        guard dirty else { return }
        let snapshot = Saved(notes: notes), target = file
        error = writer.sync { Self.write(snapshot, to: target) }
        dirty = error != nil
    }

    private nonisolated static func write(_ saved: Saved, to url: URL) -> String? {
        do {
            try ToolFile.write(JSONEncoder().encode(saved), to: url, replacing: true)
            return nil
        } catch {
            return String(localized: "Couldn’t save notes. \(error.localizedDescription)")
        }
    }
}
