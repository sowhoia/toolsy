import Foundation
import Testing
@testable import Toolsy

struct NotesTests {
    private let root = FileManager.default.temporaryDirectory.appending(path: "ToolsyNotes-\(UUID())", directoryHint: .isDirectory)
    private var file: URL { root.appending(path: "Notes.json") }

    @Test func tasksPreserveMarkupAndUnicodeOffsets() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let model = NotesModel(file: file)
        let text = "👩🏽‍🚀 Cafe\u{301}\r\n- [ ] Подготовить\n[] Reply\n  [] Indented\n- [X] Done\n[]bare"
        model.add(text)
        let note = try #require(model.current)
        #expect(note.title == "👩🏽‍🚀 Café")
        #expect(note.tasks.map(\.label) == ["Подготовить", "Reply", "Done"])
        #expect(note.tasks.map(\.done) == [false, false, true])
        model.toggle(note.tasks[1], in: note)
        let changed = try #require(model.current)
        #expect(changed.words == note.words)
        #expect(changed.text == text.replacingOccurrences(of: "[] Reply", with: "[x] Reply"))
        model.toggle(changed.tasks[1], in: changed)
        #expect(model.current?.text == text)
        model.toggle(note.tasks[0], in: note)
        #expect(model.current?.text.contains("- [x] Подготовить") == true)
        #expect(Note(text: "Heading\nOne  two\tthree").words == 4)
        #expect(Note(text: "\nsecond").title == String(localized: "New note"))
        model.save()
    }

    @Test func orderingPinSearchAndUndoSurviveRelaunch() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let model = NotesModel(file: file)
        model.add("Café\nMilk")
        let first = try #require(model.selected)
        model.pin(first)
        model.add("Other")
        let second = try #require(model.selected)
        model.add("Milk\nFresh bread")
        #expect(model.notes.map(\.title) == ["Café", "Milk", "Other"])
        model.edit(second, text: "Work\nBuy milk")
        #expect(model.notes.map(\.title) == ["Café", "Work", "Milk"])
        model.query = "milK cafe"
        #expect(model.results.map(\.id) == [first])
        model.delete(first)
        #expect(model.results.isEmpty)
        model.undoDelete()
        #expect(model.notes.first?.id == first)
        #expect(model.notes.first?.pinned == true)
        model.save()
        let restored = NotesModel(file: file)
        #expect(restored.notes == model.notes)
        #expect(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int == 0o600)
    }

    @Test func globalMatchesRankTitlesAndChooseTheExactNote() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let panel = PanelState(announce: { _ in })
        let model = NotesModel(file: file, panel: panel)
        model.add("Почта")
        let target = model.selected
        for index in 0..<12 { model.add("Встреча \(index)\nпочта") }
        model.add("Почта России")
        let matches = await model.matches("ПОЧТА")
        #expect(matches.count == 8)
        #expect(matches.prefix(2).map(\.title) == ["Почта", "Почта России"])
        #expect(matches[2].title == "Встреча 11")
        // Found deep in a long text, the words themselves are shown.
        let long = String(repeating: "слово ", count: 200) + "у\nпочта\nрядом"
        #expect(ToolMatch.excerpt(of: long, around: "ПОЧТА") == "…слово у почта рядом")
        #expect(ToolMatch.excerpt(of: "Новая почта", around: "почта") == "Новая почта")
        #expect(ToolMatch.excerpt(of: "Новая почта", around: "нет") == nil)
        model.query = "other"
        panel.show(.root)
        matches[0].choose()
        #expect(model.selected == target)
        #expect(model.isEditing)
        #expect(panel.currentPage == .notes)
        #expect(model.query.isEmpty)
        model.save()
    }

    @Test func aNoteThatStoppedMatchingTheSearchDoesNotStayChosen() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let model = NotesModel(file: file)
        model.add("milk")
        let milk = try #require(model.selected)
        model.add("milk and bread")
        let bread = try #require(model.selected)
        model.query = "milk"
        model.edit(bread, text: "tea")
        model.endEditing()
        #expect(model.selected == milk && !model.isEditing)
        model.edit(milk, text: "tea")
        model.endEditing()
        #expect(model.selected == nil)
        model.save()
    }

    @Test func autosaveFlushesOnlyTheLatestEdit() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let model = NotesModel(file: file)
        model.add("first")
        let id = try #require(model.selected)
        model.edit(id, text: "second")
        for _ in 0..<100 {
            if FileManager.default.fileExists(atPath: file.path) { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(NotesModel(file: file).notes.first?.text == "second")
        model.edit(id, text: "last")
        model.save()
        #expect(NotesModel(file: file).notes.first?.text == "last")
    }

    @Test func invalidAndNewerFilesRemainIntact() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        for payload in ["not JSON", #"{"version":2,"notes":[]}"#] {
            let original = Data(payload.utf8)
            try ToolFile.write(original, to: file, replacing: true)
            let model = NotesModel(file: file)
            #expect(model.readError != nil)
            model.add("cannot replace")
            model.save()
            #expect(try Data(contentsOf: file) == original)
        }
    }

    @Test func aLinkedIndexIsNeverReadOrReplaced() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let target = root.appending(path: "Original.json")
        let data = Data(#"{"version":1,"notes":[]}"#.utf8)
        try ToolFile.write(data, to: target)
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: target)
        let model = NotesModel(file: file)
        #expect(model.readError != nil)
        model.add("Do not replace")
        model.save()
        #expect(try Data(contentsOf: target) == data)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: file.path) == target.path)
    }
}
