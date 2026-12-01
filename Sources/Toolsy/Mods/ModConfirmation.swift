import Foundation
import SwiftUI
import ToolsyEngine
import ToolsyShared

/// Confirmation requests presented in the panel for installing, removing, and granting administrator
/// access to mods.
enum ModConfirmation {
    static func install(for prepared: PreparedInstall, helperStatus: HelperStatus) -> ConfirmationRequest {
        let manifest = prepared.manifest
        var lines = [manifest.author.map { String(localized: "Version \(manifest.version) by \($0)") }
            ?? String(localized: "Version \(manifest.version)")]
        if prepared.replacesInstalledMod {
            lines.append(prepared.installedVersion.map { String(localized: "Replaces version \($0). Settings are kept.") }
                ?? String(localized: "Replaces the installed copy. Settings are kept."))
        }
        if let summary = manifest.summary, !summary.isEmpty {
            lines.append(summary)
        }
        // The author field is the author's own word; a signature is the one thing that says who made the files.
        lines.append(prepared.signature.map { String(localized: "Signed with key \($0.fingerprint).") }
            ?? String(localized: "Not signed by its author."))

        var warnings: [String] = []
        if prepared.signerChanged, let installed = prepared.installedSignature {
            warnings.append(prepared.signature.map {
                String(localized: "The installed version is signed with key \(installed.fingerprint), this one with key \($0.fingerprint). It may not come from the same author.")
            } ?? String(localized: "The installed version is signed with key \(installed.fingerprint), this one is not signed. It may not come from the same author."))
        }
        if let previous = prepared.installedManifest?.author, previous != manifest.author {
            warnings.append(manifest.author.map { String(localized: "The author named in the mod changes from “\(previous)” to “\($0)”.") }
                ?? String(localized: "The installed version names “\(previous)” as its author, this one names no author."))
        }
        let privileged = !prepared.privilegedCommands.isEmpty
        if privileged {
            // For a mod with administrator commands this confirmation is the consent to run them as root.
            warnings.append(String(localized: "Installing it lets these commands run as administrator (root), now and later, without asking again. Install it only if you trust its author."))
            warnings += [ModInterface.passwordNotice(for: helperStatus)].compactMap(\.self)
        } else {
            warnings.append(String(localized: "A mod runs its own programs with your permissions: they can open and change your files and use the network. Install it only if you trust its author."))
        }
        return ConfirmationRequest(
            title: prepared.replacesInstalledMod
                ? String(localized: "Update “\(manifest.name)”?") : String(localized: "Install “\(manifest.name)”?"),
            message: lines.joined(separator: "\n"),
            warning: warnings.joined(separator: "\n\n"),
            details: privileged ? ModInterface.privilegedCommandLines(of: manifest) : [],
            icon: manifest.icon ?? "puzzlepiece.extension.fill",
            iconTint: Tint.color(manifest.tint),
            confirmTitle: prepared.replacesInstalledMod ? String(localized: "Update") : String(localized: "Install")
        )
    }

    static func installProgress(for prepared: PreparedInstall, helperStatus: HelperStatus) -> ConfirmationRequest {
        let name = prepared.manifest.name
        return ConfirmationRequest(
            title: String(localized: "Installing “\(name)”…"),
            message: helperStatus == .ready ? nil : String(localized: "Enter your administrator password when macOS asks for it."),
            icon: prepared.manifest.icon ?? "puzzlepiece.extension.fill",
            iconTint: Tint.color(prepared.manifest.tint),
            confirmTitle: "",
            isProgress: true
        )
    }

    static func missingAccess(remedy: ModInterface.AccessRemedy, modName: String) -> ConfirmationRequest {
        let explanation = ModInterface.explanation(of: remedy, modName: modName)
        return ConfirmationRequest(
            title: explanation.title,
            message: explanation.message,
            icon: remedy == .reinstallModified ? "exclamationmark.triangle.fill" : "lock.fill",
            iconTint: remedy == .reinstallModified ? .red : .orange,
            confirmTitle: remedy == .updateHelper ? String(localized: "Update…") : String(localized: "Choose File…"),
            isDestructive: remedy == .reinstallModified
        )
    }

    static func removeMod(_ mod: Mod, appearance: ModAppearance) -> ConfirmationRequest {
        let switchedOff = mod.hasSwitch && mod.isEnabled
        return ConfirmationRequest(
            title: String(localized: "Remove “\(appearance.name)”?"),
            message: switchedOff
                ? String(localized: "It is switched off first. Its settings and data are deleted.")
                : String(localized: "Its settings and data are deleted."),
            icon: appearance.symbol,
            iconTint: appearance.tint,
            confirmTitle: String(localized: "Remove"),
            isDestructive: true
        )
    }

    static func removeModFailed(_ mod: Mod, named name: String, error: any Error) -> ConfirmationRequest {
        ConfirmationRequest(
            title: String(localized: "Couldn’t remove “\(name)”"),
            message: error is PrivilegedError
                ? ModInterface.message(for: error, modName: name)
                : ModInterface.displayedError(error.localizedDescription, of: mod.manifest, named: name),
            confirmTitle: String(localized: "Remove Anyway"),
            isDestructive: true
        )
    }

    static func removeBrokenMod(_ problem: LoadProblem) -> ConfirmationRequest {
        ConfirmationRequest(
            title: String(localized: "Remove “\(problem.folder)”?"),
            message: String(localized: "The folder of the mod, its settings and its data are deleted."),
            confirmTitle: String(localized: "Remove"),
            isDestructive: true
        )
    }

    static func uninstallHelper() -> ConfirmationRequest {
        ConfirmationRequest(
            title: String(localized: "Remove the administrator helper?"),
            message: String(localized: "Mods that run commands as administrator will have to be installed again from their files, and macOS will ask for your password to install the helper again."),
            confirmTitle: String(localized: "Remove"),
            isDestructive: true
        )
    }
}

extension ModsModel {
    static func confirmation(for prepared: PreparedInstall, helperStatus: HelperStatus) -> ConfirmationRequest {
        ModConfirmation.install(for: prepared, helperStatus: helperStatus)
    }
}
