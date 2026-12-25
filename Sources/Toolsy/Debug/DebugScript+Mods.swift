#if DEBUG
import AppKit
import SwiftUI
import ToolsyEngine
import ToolsyShared

extension DebugScript.Runner {
    /// Prints the items of the menu bar icon's menu, or pops it up over the panel and captures it. A menu tracks the
    /// mouse in a loop of its own, so the capture runs from a timer of that loop, which then closes the menu.
    func statusMenu(_ rest: String) async throws {
        let menu = app.makeMenu()
        if rest == "print" {
            func print(_ menu: NSMenu, depth: Int) {
                for item in menu.items {
                    let title = item.isSeparatorItem ? "—" : item.title
                    say("MENU " + String(repeating: "  ", count: depth)
                        + "\(title) state=\(item.state == .on ? "on" : "off") enabled=\(item.isEnabled) image=\(item.image != nil)")
                    if let submenu = item.submenu { print(submenu, depth: depth + 1) }
                }
            }
            print(menu, depth: 0)
            return
        }
        guard rest.hasPrefix("capture "), let view = window?.contentView else { throw ScriptError("statusmenu print|capture <name>") }
        let file = captureFolder.appending(path: "\(rest.dropFirst(8)).png")
        let pid = ProcessInfo.processInfo.processIdentifier
        let panelNumber = window?.windowNumber
        let timer = Timer(timeInterval: 0.8, repeats: false) { _ in
            MainActor.assumeIsolated {
                // The menu's window is the one of this app at the level of menus that is not the panel.
                let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
                let menuWindow = windows.first {
                    $0[kCGWindowOwnerPID as String] as? Int32 == pid && $0[kCGWindowNumber as String] as? Int != panelNumber
                        && $0[kCGWindowLayer as String] as? Int == Int(CGWindowLevelForKey(.popUpMenuWindow))
                }
                if let number = menuWindow?[kCGWindowNumber as String] as? Int {
                    let process = Process()
                    process.executableURL = URL(filePath: "/usr/sbin/screencapture")
                    process.arguments = ["-x", "-o", "-l", String(number), file.path(percentEncoded: false)]
                    try? process.run()
                    process.waitUntilExit()
                }
                self.trackedMenu?.cancelTracking()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        trackedMenu = menu
        defer { trackedMenu = nil }
        menu.popUp(positioning: nil, at: NSPoint(x: 24, y: view.isFlipped ? 60 : view.bounds.height - 60), in: view)
        say(FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) ? "CAPTURE \(file.path(percentEncoded: false))" : "FAIL no menu captured")
    }

    /// Arranges and dresses the mods through the preferences, as Customise and Appearance do, and prints the list.
    func modList(_ rest: String) async throws {
        let preferences = mods.preferences
        let usage = ScriptError("modlist print|style <style>|hide <mod>|show <mod>|move <mod> <position>|size <mod> <size>|look <mod> <json>|finish <finish>|part <mod> <part>|menubar <mod> icon|value|off|place <place>|group add <name>|group in <mod> [<n>]|group style <n> <style>|group place <n> <place>")
        let parts = rest.split(separator: " ", maxSplits: 2).map(String.init)
        guard let command = parts.first else { throw usage }
        let mod = parts.count > 1 ? mods.mod(id: parts[1]) : nil
        let change: () -> Void
        switch command {
        case "print": change = {}
        case "style":
            guard let style = parts.count > 1 ? ModListStyle(rawValue: parts[1]) : nil else { throw usage }
            change = { preferences.listStyle = style }
        case "hide", "show":
            guard let mod else { throw usage }
            change = { preferences.setHidden(command == "hide", mod.id) }
        case "move":
            guard let mod, parts.count == 3, let position = Int(parts[2]) else { throw usage }
            change = { preferences.move(mod.id, toPosition: position, among: self.mods.arrangedMods.map(\.id)) }
        case "size":
            guard let mod, parts.count == 3, let size = WidgetSize(rawValue: parts[2]) else { throw usage }
            change = { self.mods.setTileSize(size, of: mod) }
        case "look":
            guard let mod, parts.count == 3 else { throw usage }
            let look = parts[2] == "reset" ? ModLook() : try JSONDecoder().decode(ModLook.self, from: Data(parts[2].utf8))
            change = { preferences.setLook(look, of: mod.id, originalName: mod.manifest.name) }
        case "finish":
            guard let finish = parts.count > 1 ? TileFinish(rawValue: parts[1]) : nil else { throw usage }
            change = { preferences.tileFinish = finish }
        case "part":
            guard let mod, parts.count == 3, let part = ModTilePart(rawValue: parts[2]) else { throw usage }
            change = { preferences.setShows(!preferences.shows(part, of: mod.id), part, of: mod.id) }
        case "menubar":
            guard let mod, parts.count == 3 else { throw usage }
            change = { self.mods.setMenuBar(MenuBarStyle(rawValue: parts[2]), of: mod) }
        case "place":
            guard let place = parts.count > 1 ? ModPlace(rawValue: parts[1]) : nil else { throw usage }
            change = { preferences.listPlace = place }
        case "group":
            guard parts.count == 3 else { throw usage }
            let words = parts[2].split(separator: " ").map(String.init)
            // Groups are named by their number, from 0.
            func group(_ word: String?) throws -> String {
                guard let number = word.flatMap({ Int($0) }), preferences.groups.indices.contains(number) else { throw usage }
                return preferences.groups[number].id
            }
            switch parts[1] {
            case "add": change = { preferences.addGroup(named: parts[2]) }
            case "in":
                guard let mod = mods.mod(id: words[0]) else { throw usage }
                let id = words.count > 1 ? try group(words[1]) : nil
                change = { preferences.setGroup(id, of: mod.id) }
            case "style":
                let id = try group(words.first)
                guard let style = ModListStyle(rawValue: words.last ?? "") else { throw usage }
                change = { preferences.setStyle(style, ofList: id) }
            case "place":
                let id = try group(words.first)
                guard let place = ModPlace(rawValue: words.last ?? "") else { throw usage }
                change = { preferences.setPlace(place, ofList: id) }
            default: throw usage
            }
        default: throw usage
        }
        withAnimation(Motion.gentle, change)
        let listed = mods.arrangedMods.map { mod in
            let look = preferences.look(of: mod.id)
            return [mod.id, preferences.isHidden(mod.id) ? "hidden" : nil, "size=\(mods.tileSize(of: mod).rawValue)",
                    look.name.map { "name=\($0)" }, look.icon.map { "icon=\($0)" }, look.tint.map { "tint=\($0)" },
                    look.finish.map { "finish=\($0.rawValue)" }, preferences.list(of: mod.id).name.map { "group=\($0)" }]
                .compactMap(\.self).joined(separator: ":")
        }
        say("MODLIST style=\(preferences.listStyle.rawValue) finish=\(preferences.tileFinish.rawValue) \(listed.joined(separator: " "))")
        try await Task.sleep(for: .seconds(0.6))
    }
}
#endif
