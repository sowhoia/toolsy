import Foundation
import ToolsyShared

extension ModStore {
    /// Unpacks and checks a `.toolsymod` file, a folder or a lone `.json` manifest without touching the
    /// installed mods. Show the result for confirmation, then `commitInstall` or `discardInstall` it.
    ///
    /// For a mod with privileged commands that confirmation is the user's consent to run them as root:
    /// show `privilegedCommands`, and say that macOS will ask for the administrator password when
    /// `helperStatus` is not `.ready`.
    public func prepareInstall(from package: URL) async throws -> PreparedInstall {
        let (manifest, payload, signature, staging) = try await ModPackage.stage(package, nextTo: directories.mods)
        return PreparedInstall(
            // What the confirmation shows is what the installed mod will be called.
            manifest: manifest.localized(for: languages),
            replacesInstalledMod: FileManager.default.fileExists(atPath: folder(of: manifest.id).path(percentEncoded: false)),
            installedManifest: mod(id: manifest.id)?.manifest,
            signature: signature,
            installedSignature: recordedSigner(of: manifest.id),
            staging: staging,
            approval: manifest.requiresPrivileges ? payload : nil
        )
    }

    /// Installs a prepared mod atomically, replacing an installed mod with the same id but keeping its
    /// settings and switch position. Returns the new mod, already started.
    ///
    /// A mod with privileged commands is approved here, before its files are put in place: the helper is
    /// installed or updated when it is not ready (the system administrator prompt, `PrivilegedError.cancelled`
    /// when dismissed) and handed the bytes that were checked. This is the only place a mod is ever
    /// approved, so what runs as root is what the user confirmed and never what happens to lie in the
    /// mod's folder later. Without the approval nothing is installed. Likewise a version that runs nothing
    /// as root is installed only once the approval of the version it replaces is gone.
    @discardableResult
    public func commitInstall(_ prepared: PreparedInstall) async throws -> Mod {
        let id = prepared.manifest.id
        guard FileManager.default.fileExists(atPath: prepared.modDirectory.path(percentEncoded: false)) else {
            throw EngineError("This installation was already completed or discarded.")
        }
        guard !removing.contains(id) else {
            throw EngineError("\(prepared.manifest.name) is being removed.")
        }
        guard !reloading.contains(id) else {
            throw EngineError("\(prepared.manifest.name) is being reloaded.")
        }
        guard installing.insert(id).inserted else {
            throw EngineError("\(prepared.manifest.name) is already being installed.")
        }
        defer { installing.remove(id) }
        let previous = mod(id: id)
        if let previous, !previous.isActive {
            throw EngineError("\(previous.manifest.name) is being removed.")
        }
        await previous?.close()
        var didApprove = false
        do {
            if let payload = prepared.approval {
                if await privileged.status() != .ready {
                    try await privileged.install()
                }
                try await whenNotBusy { try await self.privileged.approve(modID: id, payload: payload) }
                didApprove = true
            } else if previous?.manifest.requiresPrivileges == true || (previous == nil && prepared.replacesInstalledMod) {
                try await revokeApproval(of: id)
            }
            try FileManager.default.createDirectory(at: directories.mods, withIntermediateDirectories: true)
            try ModPackage.place(prepared.modDirectory, at: folder(of: id))
        } catch {
            ModPackage.remove(prepared.staging)
            // The previous version is untouched; bring it back. A failure to load it is listed in `loadProblems`.
            if previous != nil {
                _ = try? await replace(id, after: previous)
            } else {
                installing.remove(id)
                if didApprove, prepared.replacesInstalledMod {
                    _ = try? await privileged.revoke(modID: id, keepingData: true)
                }
                // The helper may have been installed or an approval written on the way.
                await refreshAccess()
            }
            throw error
        }
        ModPackage.remove(prepared.staging)
        if let signature = prepared.signature {
            recordSigner(signature, of: id)
        }
        return try await replace(id, after: previous)
    }

    /// The key that signed the installed copy of `id`, if it came signed.
    private func recordedSigner(of id: String) -> ModSignature? {
        let file = directories.signers.appending(path: id)
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { return nil }
        guard let key = Data(base64Encoded: text.trimmingCharacters(in: .whitespacesAndNewlines)), key.count == 32 else {
            logger.error("mod \(id, privacy: .public): the recorded signing key is unreadable")
            return nil
        }
        return ModSignature(publicKey: key)
    }

    /// Remembers who signed the copy of `id` just installed. The mod is installed either way; without the record
    /// only the comparison of its next update is lost, so a failure is logged.
    private func recordSigner(_ signature: ModSignature, of id: String) {
        do {
            try FileManager.default.createDirectory(at: directories.signers, withIntermediateDirectories: true)
            try Data(signature.publicKey.base64EncodedString().utf8).write(to: directories.signers.appending(path: id), options: .atomic)
        } catch {
            logger.error("mod \(id, privacy: .public): the signing key was not recorded: \(error.localizedDescription)")
        }
    }

    /// Throws away a prepared installation and its temporary files.
    public func discardInstall(_ prepared: PreparedInstall) {
        ModPackage.remove(prepared.staging)
    }

    /// Removes a mod: switches it off (running `disable`), runs `uninstall`, revokes its administrator
    /// approval, then deletes its folder, state file and data folder. A failing step stops the removal with
    /// its error and leaves the mod installed, unless `force` is set. An approval that a forced removal
    /// could not revoke is revoked as soon as the helper can be asked again.
    public func uninstall(_ mod: Mod, force: Bool = false) async throws {
        let id = mod.id
        guard !removing.contains(id) else {
            throw EngineError("\(mod.manifest.name) is already being removed.")
        }
        guard !installing.contains(id), !reloading.contains(id) else {
            throw EngineError("\(mod.manifest.name) is already being installed or reloaded.")
        }
        removing.insert(id)
        defer { removing.remove(id) }
        let helper = await privileged.status()
        // Checked before any hook runs, so a removal that cannot be completed for this reason changes nothing.
        if mod.manifest.requiresPrivileges, !force, helper == .needsUpdate {
            throw PrivilegedError.helperUnavailable(.needsUpdate)
        }
        try await mod.runRemovalHooks(force: force)
        // A helper that can be asked is asked for every mod: an earlier version of this one may have been approved.
        if mod.manifest.requiresPrivileges || helper == .ready {
            do {
                try await revokeApproval(of: mod.id)
            } catch where !force {
                _ = mod.abortRemoval()
                throw error
            } catch {
                logger.error("mod \(mod.id, privacy: .public): approval not revoked: \(error.localizedDescription)")
            }
        }
        await mod.close()
        orphan(mod.unfinishedWork, of: mod.id)
        mods.removeAll { $0 === mod }
        try deleteFiles(of: mod.id)
    }

    /// Deletes a mod folder that failed to load, together with its state file, data folder and
    /// administrator approval, so the mod can be installed afresh. No hook runs: nothing of the mod
    /// could be loaded to run one.
    public func removeBrokenMod(_ problem: LoadProblem) async throws {
        guard loadProblems.contains(problem) else { return }
        let id = problem.folder
        guard !installing.contains(id), !reloading.contains(id), removing.insert(id).inserted else { return }
        defer { removing.remove(id) }
        if ModManifest.isValidID(id) {
            do {
                try await revokeApproval(of: id)
            } catch PrivilegedError.helperUnavailable {
                // Whether this folder had an approval is unknown; if so, `revokeOrphanedApprovals` takes it back.
            }
        }
        try deleteFiles(of: id)
        loadProblems.removeAll { $0 == problem }
    }

    /// `name` is a mod id or, for a folder that never loaded, the name of that folder under `Mods/`.
    private func deleteFiles(of name: String) throws {
        for location in [folder(of: name), PersistedState.file(for: name, in: directories),
                         directories.data.appending(path: name, directoryHint: .isDirectory), directories.signers.appending(path: name)] {
            do {
                try FileManager.default.removeItem(at: location)
            } catch let error as CocoaError where error.code == .fileNoSuchFile {
                continue
            }
        }
    }
}
