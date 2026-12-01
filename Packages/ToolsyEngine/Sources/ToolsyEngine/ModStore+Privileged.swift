import Darwin
import Foundation
import ToolsyShared

extension ModStore {
    /// Installs or updates the helper; shows the system administrator prompt. Approvals survive an
    /// update, so mods that were approved can run their privileged commands again right away.
    public func installHelper() async throws {
        try await changingHelper { try await privileged.install() }
    }

    /// Removes the helper together with every approval: mods with privileged commands then have to be
    /// installed again. Throws `PrivilegedError.busy` while a privileged command is running.
    public func uninstallHelper() async throws {
        try await changingHelper { try await privileged.uninstall() }
    }

    /// Re-reads the helper's status and approvals and recomputes the access of every privileged mod.
    /// The store does this at launch and after everything it changes itself; call it where the helper's
    /// state is shown, since the helper can also change behind Toolsy's back.
    public func refreshAccess() async {
        // Refreshes overlap: the page of Settings, a failed command and an install each start one. One that
        // started later read a fresher state, so an earlier one still waiting on the helper must not undo it.
        accessRefreshes += 1
        let refresh = accessRefreshes
        let status = await privileged.status()
        var approved: [String: String] = [:]
        if status == .ready {
            do {
                approved = try await privileged.approvedMods()
                await revokeOrphanedApprovals(&approved)
            } catch {
                // Access then reads "not approved"; what the user tries next surfaces the error.
                logger.error("cannot list approved mods: \(error.localizedDescription)")
            }
        }
        guard refresh == accessRefreshes else { return }
        helperStatus = status
        let privilegedMods = mods.filter(\.manifest.requiresPrivileges)
        guard !privilegedMods.isEmpty else { return }
        if status != .ready {
            for mod in privilegedMods {
                mod.setAccess(.helperUnavailable(status))
            }
            return
        }
        var toHash: [(id: String, folder: URL, approvedDigest: String)] = []
        for mod in privilegedMods {
            if let approvedDigest = approved[mod.id] {
                toHash.append((mod.id, mod.folder, approvedDigest))
            } else {
                mod.setAccess(.notApproved(modified: false))
            }
        }
        guard !toHash.isEmpty else { return }
        let computed: [String: AdministratorAccess] = await withTaskGroup(of: (String, AdministratorAccess).self) { group in
            for item in toHash {
                group.addTask {
                    do {
                        let digest = try ModPayload.digest(ofDirectory: item.folder)
                        return (item.id, digest == item.approvedDigest ? .granted : .notApproved(modified: true))
                    } catch {
                        // Files that cannot even be read are not the approved ones.
                        logger.error("mod \(item.id, privacy: .public): cannot read the installed files: \(error.localizedDescription)")
                        return (item.id, .notApproved(modified: true))
                    }
                }
            }
            var results: [String: AdministratorAccess] = [:]
            results.reserveCapacity(toHash.count)
            for await (id, access) in group {
                results[id] = access
            }
            return results
        }
        guard refresh == accessRefreshes else { return }
        for mod in privilegedMods where mod === self.mod(id: mod.id) {
            if let access = computed[mod.id] {
                mod.setAccess(access)
            }
        }
    }

    /// Makes a request the helper refuses while a privileged command of the mod runs. Such a command may
    /// still be finishing: closing a mod stops waiting for it but cannot stop it, and the helper changes
    /// nothing under it. A short one, like a status refresh, is waited for.
    func whenNotBusy(_ request: () async throws -> Void) async throws {
        let deadline = ContinuousClock.now + timing.busyPatience
        while true {
            do {
                return try await request()
            } catch PrivilegedError.busy where ContinuousClock.now < deadline {
                try await Task.sleep(for: timing.duration(0.1))
            }
        }
    }

    /// Takes back everything the helper holds for a mod that is being removed or no longer runs anything
    /// as root: its approval and its root-owned data.
    func revokeApproval(of id: String) async throws {
        switch await privileged.status() {
        case .notInstalled:
            // No helper, so no approvals either.
            return
        case .needsUpdate:
            // The helper is there with its approvals but does not answer this build of Toolsy.
            throw PrivilegedError.helperUnavailable(.needsUpdate)
        case .ready:
            try await whenNotBusy { try await self.privileged.revoke(modID: id, keepingData: false) }
        }
    }

    /// Revokes approvals that belong to no installed mod with privileged commands any more: the mod was
    /// removed while the helper could not be asked (see `uninstall`), its folder was deleted by hand, or
    /// the folder now holds something that runs nothing as root. Otherwise putting the approved files back
    /// would silently give them root again.
    ///
    /// The root-owned data of such a mod is left alone. Whether a folder exists is in the hands of every
    /// program of the user, and that must not be enough to make root delete anything but the approval.
    private func revokeOrphanedApprovals(_ approved: inout [String: String]) async {
        for id in approved.keys.sorted() {
            // Decided afresh for each: installations go on while an earlier revocation is awaited.
            guard !installing.contains(id), isOrphan(id) else { continue }
            do {
                try await privileged.revoke(modID: id, keepingData: true)
                approved[id] = nil
                logger.notice("revoked the approval of \(id, privacy: .public), which is no longer installed with privileged commands")
            } catch {
                logger.error("cannot revoke the approval of \(id, privacy: .public): \(error.localizedDescription)")
            }
        }
    }

    private func isOrphan(_ id: String) -> Bool {
        if let mod = mod(id: id) {
            return !mod.manifest.requiresPrivileges
        }
        // A folder that failed to load, or cannot even be examined, is not known to be gone.
        var info = stat()
        return lstat(folder(of: id).path(percentEncoded: false), &info) != 0 && errno == ENOENT
    }

    private func changingHelper(_ change: () async throws -> Void) async throws {
        do {
            try await change()
        } catch {
            await refreshAccess()
            throw error
        }
        await refreshAccess()
    }
}
