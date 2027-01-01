import AppKit
import Foundation
import UniformTypeIdentifiers
import ToolsyEngine
import ToolsyShared

extension ModsModel {
    // MARK: Installing

    /// The file picker of the **+** button; the chosen files go to the install queue.
    func chooseAndInstall() {
        let openPanel = NSOpenPanel()
        openPanel.title = String(localized: "Install a mod")
        openPanel.prompt = String(localized: "Install")
        openPanel.canChooseDirectories = true
        openPanel.allowsMultipleSelection = true
        openPanel.allowedContentTypes = [UTType(exportedAs: "app.toolsy.mod"), .json, .folder]
        Task { install(await panel.chooseFiles(openPanel)) }
    }

    /// Installs mod packages one after another, each after the user confirmed it in the panel.
    func install(_ urls: [URL]) {
        for url in urls where !pendingInstalls.contains(url) {
            pendingInstalls.append(url)
        }
        startInstallLoop()
    }

    func startInstallLoop() {
        guard isStarted, installLoop == nil, !pendingInstalls.isEmpty else { return }
        installLoop = Task {
            defer { installLoop = nil }
            while !pendingInstalls.isEmpty {
                let url = pendingInstalls.removeFirst()
                await installOne(url)
                if !(panel.isVisible && panel.isPresented) {
                    pendingInstalls.removeAll()
                    break
                }
            }
        }
    }

    private func installOne(_ url: URL) async {
        // The window may be minimised or behind others.
        if panel.isExpanded || !(panel.isVisible && panel.isPresented) { presentPanel() }
        isInstalling = true
        defer { isInstalling = false }
        let prepared: PreparedInstall
        do {
            prepared = try await store.prepareInstall(from: url)
        } catch {
            await notify(String(localized: "Couldn’t install “\(url.lastPathComponent)”"), error.localizedDescription)
            return
        }
        guard panel.isVisible && panel.isPresented,
              await panel.ask(Self.confirmation(for: prepared, helperStatus: store.helperStatus)) else {
            store.discardInstall(prepared)
            return
        }
        let name = prepared.manifest.name
        // Approving a mod with administrator commands may wait for the password prompt; say what is happening.
        let privileged = !prepared.privilegedCommands.isEmpty
        if privileged {
            panel.confirm(ModConfirmation.installProgress(for: prepared, helperStatus: store.helperStatus))
        }
        do {
            let mod = try await panel.holdingOpen { try await store.commitInstall(prepared) }
            if privileged { panel.dismissProgress() }
            // A mod's widgets go on the dashboard when it is installed for the first time, so they are seen
            // without a trip to the editor. An update leaves the dashboard as the user arranged it.
            if !prepared.replacesInstalledMod {
                for widget in mod.manifest.widgets {
                    dashboard.add(.mod(mod.id, widget: widget.id))
                }
            }
            if panel.isVisible && panel.isPresented { panel.push(.mod(mod.id)) }
        } catch {
            if privileged { panel.dismissProgress() }
            // Dismissing the password prompt is an answer: nothing was installed, nothing to report.
            guard error as? PrivilegedError != .cancelled else { return }
            await notify(String(localized: "Couldn’t install “\(name)”"), ModInterface.message(for: error, modName: name))
        }
    }

    // MARK: Removing

    func remove(_ mod: Mod) {
        guard !removing.contains(mod.id) else { return }
        Task {
            let confirmed = await panel.ask(ModConfirmation.removeMod(mod, appearance: appearance(of: mod)))
            guard confirmed else { return }
            await uninstall(mod, force: false)
        }
    }

    private func uninstall(_ mod: Mod, force: Bool) async {
        let name = appearance(of: mod).name
        removing.insert(mod.id)
        do {
            // Hooks the mod runs on the way out may be privileged and need the helper's prompt.
            try await panel.holdingOpen { try await store.uninstall(mod, force: force) }
            removing.remove(mod.id)
            dashboard.removeWidgets(ofMod: mod.id)
            sectionFolds.forget(modID: mod.id)
            preferences.forget(modID: mod.id)
            watchMenuBarMods()
            if panel.currentPage == .mod(mod.id) { panel.pop() }
        } catch {
            removing.remove(mod.id)
            guard !force else {
                return await notify(String(localized: "Couldn’t remove “\(name)”"), ModInterface.message(for: error, modName: name))
            }
            let removeAnyway = await panel.ask(ModConfirmation.removeModFailed(mod, named: name, error: error))
            if removeAnyway { await uninstall(mod, force: true) }
        }
    }

    func removeBrokenMod(_ problem: LoadProblem) {
        Task {
            let confirmed = await panel.ask(ModConfirmation.removeBrokenMod(problem))
            guard confirmed else { return }
            do {
                try await store.removeBrokenMod(problem)
                // The folder is named by the mod's id; its widgets may be on the dashboard from before it broke.
                dashboard.removeWidgets(ofMod: problem.folder)
                sectionFolds.forget(modID: problem.folder)
                preferences.forget(modID: problem.folder)
                watchMenuBarMods()
            } catch {
                await notify(String(localized: "Couldn’t remove “\(problem.folder)”"), error.localizedDescription)
            }
        }
    }
}
