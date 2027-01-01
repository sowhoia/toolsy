#if DEBUG
import Foundation

extension DebugScript.Runner {
    /// network sample|empty|offline|error changes the readings in memory. network measure|cancel uses the simulated test.
    /// network status prints counts only. network capture <name> captures only this app's window even in panel mode.
    /// All commands require scratch data.
    func network(_ rest: String) async throws {
        let model = app.toolbox.network
        guard model.isSimulated else { throw ScriptError("network needs scratch data") }
        if rest.hasPrefix("capture ") {
            let name = String(rest.dropFirst("capture ".count))
            guard !name.isEmpty, !name.contains("/") else { throw ScriptError("network capture <name>") }
            try await capture(name, windowOnly: true)
            return
        }
        switch rest {
        case "sample", "empty", "offline", "error":
            model.preview(rest)
            app.toolbox.devices.preview(rest)
        case "measure": model.start()
        case "cancel": model.cancel()
        case "status":
            let count = app.toolbox.devices.report?.devices.count ?? 0
            say("NETWORK tests=\(model.history.results.count) running=\(model.started != nil) ports=\(model.ports?.count ?? 0) devices=\(count)")
        default: throw ScriptError("network sample|empty|offline|error|measure|cancel|status|capture <name>")
        }
    }
}
#endif
