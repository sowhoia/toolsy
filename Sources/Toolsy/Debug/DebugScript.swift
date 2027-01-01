#if DEBUG
import AppKit
import SwiftUI
import ToolsyEngine
import ToolsyShared

/// Drives a debug run from a script file (`--script`), so behaviour and screenshots can be checked
/// without touching the owner's mouse and keyboard: clicks, drags and keys are `NSEvent`s sent to
/// the panel window inside this process, everything else calls the app's model directly. One
/// command per line, `#` starts a comment:
///
///     wait <seconds>                 open [page]          close          page <page>|back
///     appearance light|dark          install <path>…      answer confirm|cancel
///     waitdialog                     dialog               click <anchor>
///     clickat <anchor> <x> <y>       drag <anchor> <from> <to>
///     press <anchor> <x> <y>         moveto <anchor> <x> <y>             release
///     type <text>                    key return|tab|escape|up|down|left|right|command-k|command-n        blur
///     allowkey                       reveal <anchor>      scroll <points>
///     waitfor <mod> <expression>     assert <mod> <expression>
///     set <mod> <key> <json> [command]                    run <mod> <command>
///     state <mod>     running <mod>  history <mod> <key>  access <mod>
///     helper cancel-next|needs-update (the next password prompt is dismissed; Toolsy "was updated")
///     helper reclaim-fails|reclaim-partly (the next memory optimisation fails, or does one step only)
///     sh <shell command>             processes (whether apps are being sampled, and how many groups)
///     dropstatus on|off              droppanel on|off     capturedir <folder>
///     capture <name> [anchor]        burst <name> [<n>]   print <text>         quit
///     workspace [width height]       (read the window state or change its size outside full screen)
///     clipboard …  shelf …  notes …  tool …  network …  apps …  large-files …  keys …  (the tools: see DebugScript+<Tool>.swift)
///     dashboard edit|look|done|reset|print|add <widget>|remove <widget>|move <widget> <index>
///               page <id>|page-add|page-remove <id>|page-name <id> <name>|page-move <id> <index>|to-page <widget> <page>
///               size <widget> small|medium|wide|tall|large|style <widget> line|area|bar|capsule|edge|scale|level|dial|unit <widget> bytes|bits
///               deviceline|conditionline on|off|figures wide|plain|rounded|mono|serif|gauges capsule|edge|scale|level|dial
///     optimize condition smooth|busy|overloaded|hot|memory|pressure|disk|disk-full|real (how the Mac is said to be doing)
///     optimize advice disk|disk-full|memory|busy|left-running|crowd|idle|idle-one…|none|real (the suggestions, about the
///              largest programs, to which everything is only pretended; crowd is 300 made-up ones. `busy:<name>` and
///              `left-running:<name>` are about the test programs in `Programs` beside the data root whose names begin so,
///              which are really slowed down and ended)
///     optimize slow <count> [overload]|protect <count> (the largest programs)|scan (as on the Clean Up page)
///     optimize quit freed|same|still-open [still-open] (what quitting apps is said to have come to)
///     optimize menu <index>          (chooses that item of the menu bar icon's menu)
///     modlist print|style grid|compact|icons|hide <mod>|show <mod>|move <mod> <position>|size <mod> <size>
///             look <mod> <json>|look <mod> reset|finish quiet|tinted|solid|outline
///             part <mod> status|controls|reading (shows or leaves out)|place aboveDashboard|belowDashboard
///             menubar <mod> icon|value|off
///             group add <name>|group in <mod> [<n>]|group style <n> <style>|group place <n> <place>
///     statusmenu print|capture <name> (the menu bar icon's menu: its items and submenus, or a picture of it popped up on
///                                     the panel)
///     quick <mod> <index> [option]   (uses the mod's quick control at index as its item in that menu does; option picks)
///     event launch|wake|network|power                     notifications
///     developer on|off               (developer mode, as the switch in Settings sets it)
///     update check|install|wait|print (Check Now; start installing the release found; wait until that has
///                                     failed or restarts Toolsy; print what the check found and the installation)
///
/// Pages are root, optimize, processes, clean-up, apps, large-files, protection, clipboard, shelf, notes, network,
/// subscriptions, widgets, settings, gallery, mod:<id> and appearance:<id>. Anchors are the names given with `debugAnchor`
/// (`tile:<id>`, `tile-switch:<id>`, `tile-listed:<id>`, `tile-option-size`, `widget:<widget>`, `widget-remove:<widget>`,
/// `gallery:<widget>`, `widget-resize:<widget>`, `tab:root|optimize|processes|clean-up`, `settings`, `edit-widgets`, `edit-done`, `option-size`, `fold:<section title>`, `widget-switch:<widget>`, `mod-reload`, `recent-runs`, `detail:memory`,
/// `memory-optimize`, `memory-status`, `memory-dismiss`, `process-list:memory|cpu|energy`, `process-list-all:<measure>`,
/// `process-open:<measure>:<n>` for the n-th row of that list, `process-quit:<n>` for the n-th quit control of the memory list,
/// …; a widget is `cpu`, `gpu`, … or `mod:<mod>/<widget>`). Those of the Processes page are `processes-search`,
/// `processes-search-clear`, `processes-measure`, `processes-list`, `processes-all`, `process-row:<n>`, `process-detail`, and in
/// that `process-pace` (Slow Down or Full Speed), `process-end` (Quit or Stop), `process-more` (a native menu, which would block
/// the script) and `process-stop:<n>` on the n-th line. Those of the Optimise page are
/// `condition`, `condition-headline`, `advice:<id>` with `advice-action:disk|memory|busy|left-running|idle`,
/// `advice-unfold:left-running|idle`, `advice-memory:<n>`, `idle-quit:<n>`, `left-stop:<n>` and `left-show-all`, `quit-status`,
/// `quit-dismiss`, `slowed`, `full-speed:<n>`, `full-speed-all`, `overload`, `overload-switch`, `overload-status`,
/// `unprotect:<n>` and `login-items`. A mod's control is `<id>/<index path>`
/// or found by a field,
/// `<id>:bind=<key>`, `<id>:command=<name>`, `<id>:label=<text>`. `clickat` takes fractions of the
/// anchor's width and height from its top left; `drag` positions are fractions of its width along
/// its bottom edge (where a slider's track is). `press` holds the mouse button down at a point given
/// like `clickat`'s and `moveto` drags it elsewhere, so a pressed or dragged control can be captured;
/// `release` lets go. `capture` with an anchor captures only that control. `set` and `run` go through
/// the same model calls as the controls (for the menu picker, whose native menu would block the script).
/// The Clean Up page has `cleanup-scan` (scans again, or stops a scan), `cleanup-status` (its top tile),
/// `cleanup-choose:recommended|all|none`, `cleanup-kind:<kind>` (opens a kind's places) and `cleanup-kind-check:<kind>`,
/// `cleanup-place:<place>` (chooses a place that is one thing, unfolds any other), `cleanup-check:<place>` (the check box of
/// one that unfolds), `cleanup-item:<place>/<n>`, `cleanup-show-all:<place>`, `cleanup-remove`, `cleanup-stop`,
/// `cleanup-skipped` and `cleanup-done`; a place is an id of `CleanUpCatalogue` (`npm`, `derived-data`, …).
/// `storage-cleanup` is the way there from the storage detail.
/// `event wake` posts the workspace's wake notification inside this process, so it travels the way a real
/// wake does (and does nothing unless a mod listens); the other events go to the store directly. A debug run
/// prints each notification a mod gives (`NOTIFY`) instead of showing it; `notifications` lists them again.
@MainActor
enum DebugScript {
    static func start(_ file: URL, app: AppDelegate) {
        // Measurements turn the anchors off: recording them observes the geometry of every control.
        DebugAnchors.isRecording = ProcessInfo.processInfo.environment["TOOLSY_NO_ANCHORS"] == nil
        GlassPanel.refusesKey = true
        let text: String
        do {
            text = try String(contentsOf: file, encoding: .utf8)
        } catch {
            FileHandle.standardError.write(Data("SCRIPT cannot read \(file.path): \(error.localizedDescription)\n".utf8))
            NSApp.terminate(nil)
            return
        }
        Task { await Runner(app: app).run(text) }
    }
}

extension DebugScript {
    @MainActor
    final class Runner {
        struct ScriptError: LocalizedError {
            let errorDescription: String?
            init(_ message: String) { errorDescription = message }
        }

        let app: AppDelegate
        var failures = 0
        var captureFolder = URL(filePath: FileManager.default.currentDirectoryPath)
        /// The menu `statusmenu capture` has popped up, closed by its timer.
        var trackedMenu: NSMenu?
        var backdrop: NSWindow?
        /// Through the app's own event queue when `viaQueue` (as the system delivers events), otherwise
        /// straight to the window.
        var viaQueue = false
        /// Where the mouse button is held down between `press` and `release`.
        var heldAt: NSPoint?

        init(app: AppDelegate) {
            self.app = app
        }

        var mods: ModsModel { app.mods }
        var panel: PanelState { app.panelState }
        var window: NSWindow? {
            let main = app.panelController?.window
            return main?.attachedSheet ?? main
        }

        func run(_ text: String) async {
            await mods.waitUntilStarted()
            for (number, raw) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
                let line = raw.trimmingCharacters(in: .whitespaces)
                guard !line.isEmpty, !line.hasPrefix("#") else { continue }
                let words = line.split(separator: " ", maxSplits: 1).map(String.init)
                let rest = words.count > 1 ? words[1] : ""
                do {
                    try await execute(words[0], rest)
                } catch {
                    fail("line \(number + 1) “\(line)”: \(error.localizedDescription)")
                }
            }
            say("DONE failures=\(failures)")
        }

        // MARK: Commands

        func execute(_ command: String, _ rest: String) async throws {
            let arguments = rest.split(separator: " ").map(String.init)
            switch command {
            case "wait":
                try await Task.sleep(for: .seconds(Double(rest) ?? 0.5))
            case "open":
                app.openPanel(on: rest.isEmpty ? nil : try page(rest))
                try await Task.sleep(for: .seconds(0.6))
            case "close":
                app.panelController?.hide()
                try await Task.sleep(for: .seconds(0.4))
            case "workspace":
                guard let window = app.panelController?.window, panel.isExpanded else { throw ScriptError("the dashboard is not open") }
                if !arguments.isEmpty {
                    guard arguments.count == 2, let width = Int(arguments[0]), let height = Int(arguments[1]),
                          width > 0, height > 0, !window.styleMask.contains(.fullScreen) else {
                        throw ScriptError("workspace <width> <height> outside full screen")
                    }
                    window.setContentSize(NSSize(width: width, height: height))
                    window.center()
                    try await Task.sleep(for: .milliseconds(400))
                }
                let fillsScreen = window.frame == window.screen?.visibleFrame
                say("WORKSPACE \(window.frame.size) fullScreen=\(window.styleMask.contains(.fullScreen)) fillsDesktop=\(fillsScreen)"
                    + " sheet=\(window.attachedSheet != nil) active=\(NSApp.isActive) key=\(window.isKeyWindow)")
            case "page":
                if rest == "back" { panel.pop() } else { panel.push(try page(rest)) }
                try await Task.sleep(for: .seconds(0.6))
            case "appearance":
                NSApp.appearance = NSAppearance(named: rest == "dark" ? .darkAqua : .aqua)
                try await Task.sleep(for: .seconds(0.4))
            case "install":
                mods.install(arguments.map { URL(filePath: $0).standardizedFileURL })
            case "waitdialog":
                try await waitFor("a dialog") { self.panel.dialog != nil }
                try await Task.sleep(for: .seconds(0.4))
                printDialog()
            case "dialog":
                printDialog()
            case "answer":
                guard panel.dialog != nil else { throw ScriptError("no dialog to answer") }
                panel.dismissDialog(confirmed: rest == "confirm")
                try await Task.sleep(for: .seconds(0.3))
            case "click":
                try await click(at: center(of: rest))
            case "clickat":
                try await clickAt(arguments)
            case "blur":
                window?.makeFirstResponder(nil)
                try await Task.sleep(for: .milliseconds(300))
            case "set":
                let parts = rest.split(separator: " ", maxSplits: 2).map(String.init)
                guard parts.count == 3, let mod = mods.mod(id: parts[0]) else { throw ScriptError("set <mod> <key> <json> [command]") }
                // The JSON value may itself contain spaces; a trailing word that is a command of the mod is the command.
                var json = parts[2]
                var command: String?
                if let space = json.lastIndex(of: " "), mod.manifest.commands[String(json[json.index(after: space)...])] != nil {
                    command = String(json[json.index(after: space)...])
                    json = String(json[..<space])
                }
                let value = try JSONDecoder().decode(JSONValue.self, from: Data(json.utf8))
                mods.setValue(value, for: parts[1], command: command, of: mod)
                try await Task.sleep(for: .milliseconds(300))
            case "run":
                let (mod, name) = try modAndRest(rest)
                mods.run(name, of: mod)
                try await Task.sleep(for: .milliseconds(200))
            case "running":
                let (mod, _) = try modAndRest(rest)
                say("RUNNING \(mod.id) \(mod.runningCommands.sorted()) switching=\(mod.isSwitching)")
            case "history":
                let (mod, key) = try modAndRest(rest)
                let samples = mod.history(of: key)
                say("HISTORY \(mod.id) \(key) count=\(samples.count) last=\(samples.suffix(3))")
            case "sh":
                let process = Process()
                let output = Pipe()
                process.executableURL = URL(filePath: "/bin/sh")
                process.arguments = ["-c", rest]
                process.standardOutput = output
                process.standardError = output
                try process.run()
                let data = try await Task.detached { try output.fileHandleForReading.readToEnd() ?? Data() }.value
                process.waitUntilExit()
                for line in String(decoding: data, as: UTF8.self).split(separator: "\n") { say("SH \(line)") }
            case "drag":
                guard arguments.count == 3, let from = Double(arguments[1]), let to = Double(arguments[2]) else {
                    throw ScriptError("drag <anchor> <from> <to>")
                }
                try await drag(arguments[0], from: from, to: to)
            case "press", "moveto":
                try await pressOrMove(command, arguments: arguments)
            case "release":
                try await releaseMouse()
            case "type":
                try await typeText(rest)
            case "key":
                try await pressKey(rest)
            case "hittest":
                try hitTest(rest)
            case "focus":
                try await focus(rest)
            case "clickstatus":
                try await clickStatus()
            case "queue":
                viaQueue = rest == "on"
            case "allowkey":
                GlassPanel.refusesKey = false
            case "makekey":
                window?.makeKey()
                try await Task.sleep(for: .milliseconds(200))
            case "reveal":
                try await reveal(rest)
            case "scroll":
                scroll(by: CGFloat(Double(rest) ?? 0))
                try await Task.sleep(for: .seconds(0.5))
            case "waitfor":
                let (mod, expression) = try modAndRest(rest)
                try await waitFor(expression, timeout: 15) { mod.evaluate(expression) }
                say("OK \(mod.id): \(expression)")
            case "assert":
                let (mod, expression) = try modAndRest(rest)
                if mod.evaluate(expression) { say("OK \(mod.id): \(expression)") } else { fail("\(mod.id): \(expression) is false") }
            case "state":
                let (mod, _) = try modAndRest(rest)
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
                say("STATE \(mod.id) \(String(decoding: try encoder.encode(mod.state), as: UTF8.self))")
            case "access":
                let (mod, _) = try modAndRest(rest)
                say("ACCESS \(mod.id) \(mod.access) helper=\(mods.store.helperStatus)")
            case "helper":
                guard let helper = app.simulatedHelper else { throw ScriptError("helper needs the simulated helper") }
                switch rest {
                case "cancel-next": await helper.failNextInstall(with: .cancelled)
                case "needs-update": await helper.simulateAppUpdate()
                case "reclaim-fails": await helper.setNextReclaim(.failure(.rejected("simulated failure")))
                case "reclaim-partly": await helper.setNextReclaim(.success(MemoryReclaimReport(diskCacheFlushed: true, pressureWarningSent: false)))
                default: throw ScriptError("helper cancel-next|needs-update|reclaim-fails|reclaim-partly")
                }
            case "processes":
                say("PROCESSES sampling=\(app.processes.isSampling) groups=\(app.processes.groups.count)")
            case "dropstatus":
                app.showDropTarget(rest == "on")
            case "droppanel":
                panel.isDropTargeted = rest == "on"
                try await Task.sleep(for: .seconds(0.3))
            case "capturedir":
                captureFolder = URL(filePath: rest, directoryHint: .isDirectory).standardizedFileURL
                try FileManager.default.createDirectory(at: captureFolder, withIntermediateDirectories: true)
            case "capture":
                // `capture <name> [anchor]`: the whole panel, or only the anchor and a margin around it.
                try await capture(arguments.first ?? rest, anchor: arguments.count > 1 ? arguments[1] : nil)
            case "burst":
                try await burst(arguments.first ?? "burst", count: arguments.count > 1 ? Int(arguments[1]) ?? 6 : 6)
            case "capturestatus":
                try await captureStatusItem(rest)
            case "anchors":
                say("ANCHORS " + DebugAnchors.entries.keys.sorted().filter { rest.isEmpty || $0.hasPrefix(rest) }
                    .map { "\($0)=\(DebugAnchors.frame($0).map { "\($0.integral)" } ?? "")" }.joined(separator: " "))
            case "switch":
                let (mod, position) = try modAndRest(rest)
                mods.setEnabled(mod, position == "on")
                try await Task.sleep(for: .milliseconds(300))
            case "dashboard":
                try await dashboard(arguments)
            case "optimize":
                try await optimize(arguments)
            case "clipboard": try await clipboard(rest)
            case "shelf": try await shelf(rest)
            case "notes": try await notes(rest)
            case "tool": try await tool(rest)
            case "network": try await network(rest)
            case "apps": try await apps(rest)
            case "large-files": try await largeFiles(rest)
            case "keys": try await keys(rest)
            case "modlist":
                try await modList(rest)
            case "statusmenu":
                try await statusMenu(rest)
            case "quick":
                guard arguments.count >= 2, let mod = mods.mod(id: arguments[0]), let index = Int(arguments[1]) else {
                    throw ScriptError("quick <mod> <index> [option]")
                }
                mods.useQuickControl(at: index, option: arguments.count > 2 ? Int(arguments[2]) : nil, of: mod)
                try await Task.sleep(for: .milliseconds(400))
            case "event":
                guard let event = ModSystemEvent(rawValue: rest) else { throw ScriptError("event launch|wake|network|power") }
                if event == .wake {
                    NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didWakeNotification, object: NSWorkspace.shared)
                } else {
                    mods.store.post(event)
                }
                say("EVENT \(event.rawValue) observing=\(app.systemEvents.sources.keys.map(\.rawValue).sorted())")
            case "notifications":
                guard let log = app.notifier.center as? LoggedNotifications else { throw ScriptError("notifications go to Notification Centre") }
                say("NOTIFICATIONS \(log.shown.count)")
                for request in log.shown {
                    say("NOTIFIED \(request.content.threadIdentifier) “\(request.content.title)” “\(request.content.body)”")
                }
            case "developer":
                guard rest == "on" || rest == "off" else { throw ScriptError("developer on|off") }
                mods.developerMode = rest == "on"
                try await Task.sleep(for: .milliseconds(300))
            case "update":
                switch rest {
                case "check":
                    await app.updates.checkNow()
                    printUpdate()
                case "install":
                    guard case .available(let release) = app.updates.status else {
                        say("UPDATE nothing to install")
                        return
                    }
                    app.installer.install(release)
                case "wait":
                    await app.installer.waitUntilDone()
                    printUpdate()
                case "print":
                    printUpdate()
                default:
                    throw ScriptError("update check|install|wait|print")
                }
            case "print":
                say(rest)
            case "quit":
                AppDelegate.quit()
            default:
                throw ScriptError("unknown command \(command)")
            }
        }

        // MARK: Helpers

        func page(_ name: String) throws -> PanelPage {
            if name.hasPrefix("appearance:") { return .modAppearance(String(name.dropFirst(11))) }
            guard let page = PanelPage(name: name) else { throw ScriptError("unknown page \(name)") }
            return page
        }

        func modAndRest(_ rest: String) throws -> (Mod, String) {
            let parts = rest.split(separator: " ", maxSplits: 1).map(String.init)
            guard let id = parts.first, let mod = mods.mod(id: id) else { throw ScriptError("no mod \(rest)") }
            return (mod, parts.count > 1 ? parts[1] : "")
        }

        func waitFor(_ what: String, timeout: Double = 10, _ condition: () -> Bool) async throws {
            let deadline = ContinuousClock.now + .seconds(timeout)
            while !condition() {
                guard ContinuousClock.now < deadline else { throw ScriptError("timed out waiting for \(what)") }
                try await Task.sleep(for: .milliseconds(100))
            }
        }

        func printDialog() {
            guard let dialog = panel.dialog else { return say("DIALOG none") }
            say("DIALOG \(dialog.title) | \(dialog.message ?? "") | warning: \(dialog.warning ?? "-") | \(dialog.details.joined(separator: "; ")) | [\(dialog.confirmTitle)]")
        }

        // MARK: Output

        func printUpdate() {
            let phase = app.installer.installation.map { "\($0.release.version) \($0.phase)" } ?? "none"
            let updated = app.updates.updatedFrom.map { "from \($0)" } ?? "no"
            say("UPDATE running=\(app.updates.running) status=\(app.updates.status) installation=\(phase) updated=\(updated)")
        }

        func say(_ message: String) {
            FileHandle.standardOutput.write(Data("SCRIPT \(message)\n".utf8))
        }

        func fail(_ message: String) {
            failures += 1
            say("FAIL \(message)")
        }
    }
}
#endif
