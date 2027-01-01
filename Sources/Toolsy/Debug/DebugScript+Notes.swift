#if DEBUG
import Foundation

extension DebugScript.Runner {
    /// notes sample | add <text> | select <index> | list | delete | undo | toggle <index> | search [text]
    /// Indices start at zero. The sample only writes the isolated Notes.json through the regular model.
    func notes(_ rest: String) async throws {
        let model = app.toolbox.notes
        guard model.isSimulated else { throw ScriptError("notes needs scratch data") }
        let parts = rest.split(separator: " ", maxSplits: 1).map(String.init)
        let text = parts.count > 1 ? parts[1] : ""
        switch parts.first {
        case "sample":
            let ru = Bundle.main.preferredLocalizations.first == "ru"
            let examples = ru ? [
                "Книги на лето\nНевидимые города, Итало Кальвино",
                "Керамика\nМастерская на втором этаже. Вход со двора.",
                "Идеи для обложки\nКрупный план воды, почти без неба.",
                "Встреча с Лизой\nВ четверг в 14:30 у фонтана.",
                "На выходные\nВ субботу едем к морю. Поезд в 8:15.\n\n- [x] Билеты\n- [ ] Камера\n[] Зарядка\n\nМаршрут\nhttps://example.org/trip",
            ] : [
                "Summer reading\nInvisible Cities by Italo Calvino",
                "Pottery class\nUpstairs, entrance through the courtyard.",
                "Cover ideas\nWater up close, almost no sky.",
                "Coffee with Liz\nThursday at 2:30 by the fountain.",
                "Weekend trip\nSaturday by the sea. Train at 8:15.\n\n- [x] Tickets\n- [ ] Camera\n[] Charger\n\nDirections\nhttps://example.org/trip",
            ]
            for text in examples { model.add(text) }
            if let id = model.selected { model.pin(id) }
            model.isEditing = false
            model.selected = nil
        case "list": model.isEditing = false
        case "search": model.query = text
        case "add": model.add(text)
        case "select":
            guard let index = Int(text), model.notes.indices.contains(index) else { throw ScriptError("unknown note") }
            model.open(model.notes[index].id)
        case "delete":
            guard let id = model.selected else { throw ScriptError("no selection") }
            model.delete(id)
        case "undo": model.undoDelete()
        case "toggle":
            guard let note = model.current, let index = Int(text), note.tasks.indices.contains(index) else {
                throw ScriptError("unknown task")
            }
            model.toggle(note.tasks[index], in: note)
        default: throw ScriptError("unknown notes command")
        }
    }
}
#endif
