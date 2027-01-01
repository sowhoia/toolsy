#if DEBUG
import AppKit

/// The same actions as the recorder, without registering a system key or taking keyboard focus.
///     keys suggest | press <action> | record <action> | key <code> [cmd] [ctrl] [alt] [shift]
///     keys search [query] | escape | metrics [cpu memory network battery] | icon show|hide
///     keys check copied <text> | check page <name> | check search on|off
extension DebugScript.Runner {
    func keys(_ rest: String) async throws {
        let keys = app.toolbox.keys
        guard app.toolbox.actions.simulation != nil else { throw ScriptError("keys requires a stand") }
        let parts = rest.split(separator: " ", maxSplits: 1).map(String.init)
        let value = parts.count > 1 ? parts[1] : ""
        let arguments = value.split(separator: " ").map(String.init)
        switch parts.first {
        case "suggest": keys.suggest()
        case "press", "record":
            guard let action = HotKeyAction(rawValue: value) else { throw ScriptError("unknown key action") }
            if parts.first == "press" { keys.perform(action) } else { keys.record(action) }
        case "key":
            guard let first = arguments.first, let code = UInt16(first) else { throw ScriptError("keys key <code>") }
            var flags: NSEvent.ModifierFlags = []
            for name in arguments.dropFirst() {
                switch name {
                case "cmd": flags.insert(.command)
                case "ctrl": flags.insert(.control)
                case "alt": flags.insert(.option)
                case "shift": flags.insert(.shift)
                default: throw ScriptError("unknown modifier")
                }
            }
            guard keys.receive(code: code, flags: flags) else { throw ScriptError("not recording") }
        case "search":
            if !panel.isPresented { app.openPanel(on: nil) }
            guard panel.dialog == nil else { throw ScriptError("a dialog is open") }
            panel.isSearching = true
            panel.searchQuery = value
        case "escape": panel.escapeSearch()
        case "metrics":
            let metrics = arguments.compactMap(MenuMetric.init(rawValue:))
            guard metrics.count == arguments.count else { throw ScriptError("unknown menu metric") }
            for metric in MenuMetric.allCases { app.settings.set(metric, shown: false) }
            for metric in metrics { app.settings.set(metric, shown: true) }
        case "icon": app.settings.hidesMenuIcon = value == "hide"
        case "check":
            let check = value.split(separator: " ", maxSplits: 1).map(String.init)
            guard check.count == 2 else { throw ScriptError("keys check <kind> <value>") }
            switch check[0] {
            case "copied" where app.toolbox.actions.simulation?.clipboard == check[1]: return
            case "page" where panel.currentPage == (try page(check[1])): return
            case "search" where panel.isSearching == (check[1] == "on"): return
            default: throw ScriptError("keys check failed")
            }
        default: throw ScriptError("unknown keys command")
        }
        try await Task.sleep(for: .milliseconds(400))
    }
}
#endif
