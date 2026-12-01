import Foundation
import ToolsyEngine
import ToolsyShared

extension ModsModel {
    // MARK: Administrator access

    /// The fix for the mod's missing access, offered on its page: update the helper or install again.
    func fixAccess(of mod: Mod) {
        guard let remedy = ModInterface.remedy(for: mod.access) else { return }
        switch remedy {
        case .updateHelper: installHelper()
        case .reinstall, .reinstallModified: chooseAndInstall()
        }
    }

    /// Runs `action` at once unless `command` is privileged and the mod lacks access. Then it explains in
    /// the panel what is wrong and offers the fix: after a helper update that restored access the action
    /// runs; after choosing a package to install it does not (the user starts it again on the new version).
    /// `finally` runs in every case once the action ran or was dropped.
    func withAccess(to mod: Mod, for command: String?, _ action: @escaping () async -> Void,
                    finally: @escaping () -> Void = {}) {
        guard ModInterface.isPrivileged(command, in: mod.manifest), let remedy = ModInterface.remedy(for: mod.access) else {
            Task {
                await action()
                finally()
            }
            return
        }
        Task {
            defer { finally() }
            let fix = await panel.ask(ModConfirmation.missingAccess(remedy: remedy, modName: appearance(of: mod).name))
            guard fix else { return }
            switch remedy {
            case .updateHelper:
                guard await changeHelper({ try await self.store.installHelper() }), mod.access == .granted else { return }
                await action()
            case .reinstall, .reinstallModified:
                chooseAndInstall()
            }
        }
    }

    // MARK: Administrator helper

    func installHelper() {
        Task { await changeHelper { try await self.store.installHelper() } }
    }

    func uninstallHelper() {
        Task {
            let confirmed = await panel.ask(ModConfirmation.uninstallHelper())
            if confirmed { await changeHelper { try await self.store.uninstallHelper() } }
        }
    }

    /// Installs, updates or removes the helper, keeping the panel open for the password prompt. Returns
    /// whether it succeeded; a dismissed prompt is no failure worth reporting.
    @discardableResult
    private func changeHelper(_ change: @escaping () async throws -> Void) async -> Bool {
        guard !isChangingHelper else { return false }
        isChangingHelper = true
        defer { isChangingHelper = false }
        do {
            try await panel.holdingOpen(change)
            return true
        } catch {
            if error as? PrivilegedError != .cancelled {
                await notify(String(localized: "The administrator helper couldn’t be changed"), ModInterface.message(for: error, modName: ""))
            }
            return false
        }
    }
}
