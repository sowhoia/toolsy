#if DEBUG
import Foundation

/// apps wait|back|drop <name>|search [text]|order size|name|last|unused on|off
/// Anchors: apps-search, apps-order, apps-unused, app:<name>, app-data:<folder>, app-review, app-remove,
/// apps-back, cleanup-rescan, cleanup-undo, cleanup-dismiss, cleanup-failures.
extension DebugScript.Runner {
    func apps(_ rest: String) async throws {
        let model = app.toolbox.apps
        guard model.disk?.simulated == true else { throw ScriptError("apps needs a scratch home") }
        switch rest {
        case "wait":
            try await waitFor("app sizes") { !model.scanning && !model.trash.busy }
        case "back": model.back()
        case "order name": model.order = .name
        case "order size": model.order = .size
        case "order last": model.order = .lastUse
        case "unused on", "unused off": model.onlyUnused = rest == "unused on"
        case "search": model.query = ""
        case let value where value.hasPrefix("search "): model.query = String(value.dropFirst(7))
        case let value where value.hasPrefix("drop "):
            guard let app = model.apps.first(where: { $0.name == value.dropFirst(5) }) else {
                throw ScriptError("no such app in the stand")
            }
            model.drop(app.item.url)
        default: throw ScriptError("apps wait|back|order|unused|drop|search")
        }
        try await Task.sleep(for: .milliseconds(250))
        say("APPS shown=\(model.visible.count) related=\(model.review?.items.count ?? 0) selected=\(model.chosen.count)")
    }
}
#endif
