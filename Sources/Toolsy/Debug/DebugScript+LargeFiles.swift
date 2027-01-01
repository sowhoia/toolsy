#if DEBUG
import Foundation

/// large-files wait|select <index>|search [text]|limit 50|100|500|1000|order size|age|kind all|video|archives|installers|documents|other
/// Anchors: files-search, files-threshold, files-order, files-kind, files-group:<kind>, file:<name>, files-select-all,
/// files-shelf, files-trash, cleanup-undo, cleanup-dismiss.
extension DebugScript.Runner {
    func largeFiles(_ rest: String) async throws {
        let model = app.toolbox.files
        guard model.disk?.simulated == true else { throw ScriptError("large-files needs a scratch home") }
        let parts = rest.split(separator: " ", maxSplits: 1).map(String.init)
        let argument = parts.count == 2 ? parts[1] : ""
        switch parts.first {
        case "wait": try await waitFor("large files") { !model.scanning && !model.trash.busy }
        case "search": model.query = argument
        case "select":
            guard let index = Int(argument), model.visible.indices.contains(index) else { throw ScriptError("no such file") }
            model.toggle(model.visible[index])
        case "limit":
            guard let limit = LargeFile.Limit.allCases.first(where: { String($0.rawValue / 1_000_000) == argument }) else {
                throw ScriptError("limit 50|100|500|1000")
            }
            model.limit = limit
        case "order": model.order = argument == "age" ? .age : .size
        case "kind": model.kind = LargeFile.Kind.allCases.first { String(describing: $0) == argument }
        default: throw ScriptError("large-files wait|select|search|limit|order|kind")
        }
        try await Task.sleep(for: .milliseconds(250))
        say("LARGE FILES shown=\(model.visible.count) selected=\(model.selection.count)")
    }
}
#endif
