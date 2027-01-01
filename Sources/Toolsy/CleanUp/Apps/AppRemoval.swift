import AppKit
import CoreServices
import Security
import System
import ToolsyShared

nonisolated struct InstalledApp: Identifiable, Sendable {
    let item: CleanUpDisk.Item
    let bundleID: String
    let version: String?
    let lastUse: Date?
    let verified: Bool
    let protected: Bool
    var size: Int64?

    var id: String { item.path }
    var name: String { String(item.name.dropLast(4)) }

    func isAt(_ url: URL?) -> Bool {
        guard let url else { return false }
        return url.path == id || (try? OpenFolder(url.path, in: AT_FDCWD).identity) == item.identity
    }

    static func validID(_ value: String) -> Bool {
        let parts = value.split(separator: ".", omittingEmptySubsequences: false)
        return value.utf8.count <= 240 && parts.count >= 2 && parts.allSatisfy { part in
            !part.isEmpty && part.first != "-" && part.last != "-" &&
                part.utf8.allSatisfy { (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }
        }
    }

    static func protectedName(_ name: String) -> Bool {
        let lower = name.lowercased()
        return lower == "toolsy" || lower == "com.apple" || lower.hasPrefix("com.apple.") ||
            lower == ToolsyPaths.bundleIdentifier || lower.hasPrefix(ToolsyPaths.bundleIdentifier + ".")
    }

    func unused(since cutoff: Date) -> Bool { lastUse.map { $0 < cutoff } ?? false }
}

nonisolated struct AppRemoval: Sendable {
    struct Leftover: Identifiable, Sendable {
        let item: CleanUpDisk.Item
        let folder: String
        let byName: Bool
        let size: Int64
        var id: String { item.path }
    }

    struct Review: Sendable {
        var items: [Leftover] = []
        var inaccessible = false
        var shared = false
        var unverified = false
    }

    struct Inventory: Sendable {
        var apps: [InstalledApp] = []
        var incomplete = false
    }

    struct Copies: Sendable {
        var registered: [URL] = []
        var running: [URL?] = []

        func sharesData(with app: InstalledApp) -> Bool {
            if running.contains(where: { !app.isAt($0) }) { return true }
            return registered.contains { url in
                // Launch Services may still list a deleted copy. An unreadable one could still own data.
                do { return try OpenFolder(url.path, in: AT_FDCWD).identity != app.item.identity }
                catch Errno.noSuchFileOrDirectory { return false }
                catch { return true }
            }
        }
    }

    let disk: CleanUpDisk
    var simulatedCopies = Copies()

    private func copies(of app: InstalledApp) -> Copies {
        if disk.simulated { return simulatedCopies }
        return Copies(registered: NSWorkspace.shared.urlsForApplications(withBundleIdentifier: app.bundleID),
                      running: NSRunningApplication.runningApplications(withBundleIdentifier: app.bundleID)
                        .filter { !$0.isTerminated }.map(\.bundleURL))
    }

    /// The same walk authorises a drop and a removal. An arbitrary URL, even one ending in .app, never authorises either.
    func inventory(isCancelled: CleanUpWorker.CancellationCheck) -> Inventory {
        var inventory = Inventory()
        var paths = [disk.home.path + "/Applications"]
        if !disk.simulated { paths.append("/Applications") }
        let reader = FolderReader()
        while let path = paths.popLast(), !isCancelled() {
            do {
                let folder = try OpenFolder(path, in: AT_FDCWD)
                try disk.checkVolume(folder.identity.device, at: path)
                let error = reader.read(folder) { name, entry in
                    if entry.isUnreadable { inventory.incomplete = true }
                    guard entry.kind == .folder, !entry.isMountPoint, !isCancelled() else { return }
                    let component = String(cString: name)
                    let child = path + "/" + component
                    if component.lowercased().hasSuffix(".app") {
                        if let app = read(child), app.item.parent == folder.identity { inventory.apps.append(app) }
                        else { inventory.incomplete = true }
                    } else if !component.hasPrefix("."), !Self.isPackage(child) {
                        paths.append(child)
                    }
                }
                if error != nil { inventory.incomplete = true }
            } catch Errno.noSuchFileOrDirectory {
                // The personal Applications folder is optional.
            } catch {
                inventory.incomplete = true
            }
        }
        return inventory
    }

    static func isPackage(_ path: String) -> Bool {
        let url = URL(filePath: path, directoryHint: .isDirectory)
        return (try? url.resourceValues(forKeys: [.isPackageKey]).isPackage) ?? true
    }

    private func read(_ path: String) -> InstalledApp? {
        guard let item = try? CleanUpDisk.Item(path), item.isFolder else { return nil }
        let properties = Self.info(at: path)
        let identifier = properties?["CFBundleIdentifier"] as? String ?? ""
        let version = (properties?["CFBundleShortVersionString"] ?? properties?["CFBundleVersion"]) as? String
        let lastUse: Date?
        let signature: Signature
        if disk.simulated {
            lastUse = properties?["LastUse"] as? Date
            signature = Signature(apple: properties?["Apple"] as? Bool == true,
                                  verifiedID: properties?["SigningIdentifier"] as? String)
        } else {
            lastUse = MDItemCreateWithURL(nil, item.url as CFURL).flatMap { MDItemCopyAttribute($0, kMDItemLastUsedDate) as? Date }
            signature = Self.signature(item.url)
        }
        let protected = signature.apple || !InstalledApp.validID(identifier) || InstalledApp.protectedName(identifier)
            || InstalledApp.protectedName(String(item.name.dropLast(4))) || (!disk.simulated && Bundle.main.bundleURL.path == path)
        return InstalledApp(item: item, bundleID: identifier, version: version, lastUse: lastUse,
                            verified: signature.verifiedID == identifier, protected: protected)
    }

    /// Do not load a bundle (which may cache stale properties) or let a link to a plist lead out of it.
    private static func info(at path: String) -> [String: Any]? {
        let fd = open(path + "/Contents/Info.plist", O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size <= 4_194_304,
              let data = try? file.read(upToCount: 4_194_304) else { return nil }
        return try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
    }

    private struct Signature {
        var apple = false
        var verifiedID: String?
    }

    private static func signature(_ url: URL) -> Signature {
        var code: SecStaticCode?, info: CFDictionary?, requirement: SecRequirement?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code,
              SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let details = info as? [String: Any],
              let id = details[kSecCodeInfoIdentifier as String] as? String else { return Signature() }
        let flags: SecCSFlags = [SecCSFlags(rawValue: kSecCSBasicValidateOnly), .noNetworkAccess]
        guard !InstalledApp.protectedName(id),
              SecRequirementCreateWithString("anchor apple" as CFString, [], &requirement) == errSecSuccess,
              let apple = requirement, SecStaticCodeCheckValidity(code, flags, apple) != errSecSuccess else {
            return Signature(apple: true)
        }
        // Signing information alone is available even for broken signatures. An ad hoc signer can claim any ID.
        guard SecRequirementCreateWithString("anchor apple generic" as CFString, [], &requirement) == errSecSuccess,
              let developer = requirement, SecStaticCodeCheckValidity(code, flags, developer) == errSecSuccess else {
            return Signature()
        }
        return Signature(verifiedID: id)
    }

    private static let places = [
        ("Application Support", ""), ("Caches", ""), ("Preferences", ".plist"), ("Containers", ""),
        ("Saved Application State", ".savedState"), ("HTTPStorages", ""),
        ("HTTPStorages", ".binarycookies"), ("WebKit", ""), ("Logs", ""), ("Logs", ".log"),
        ("LaunchAgents", ".plist"), ("Cookies", ".binarycookies"), ("Cookies", ".plist"),
    ]

    func review(_ app: InstalledApp, in inventory: Inventory, isCancelled: CleanUpWorker.CancellationCheck) -> Review {
        var review = Review()
        guard !app.protected, let current = inventory.apps.first(where: { $0.item == app.item && $0.bundleID == app.bundleID }),
              !current.protected,
              InstalledApp.validID(app.bundleID), !InstalledApp.protectedName(app.bundleID) else { return review }
        guard app.verified, current.verified else {
            review.unverified = true
            return review
        }
        let others = inventory.apps.filter { $0.id != app.id }
        guard !others.contains(where: { $0.bundleID.lowercased() == app.bundleID.lowercased() }),
              !copies(of: app).sharesData(with: app) else {
            review.shared = true
            return review
        }
        for (place, suffix) in Self.places where !isCancelled() {
            var names = [app.bundleID + suffix]
            let byName = suffix.isEmpty && ["Application Support", "Caches", "Logs"].contains(place) &&
                !InstalledApp.protectedName(app.name) && !app.name.hasPrefix(".") && !app.name.isEmpty &&
                !others.contains { $0.name.lowercased() == app.name.lowercased() || $0.bundleID.lowercased() == app.name.lowercased() }
            if byName, !names.contains(app.name) { names.append(app.name) }
            let path = disk.home.path + "/Library/" + place
            do {
                let folder = try OpenFolder(path, in: AT_FDCWD)
                try disk.checkVolume(folder.identity.device, at: path)
                // The volume may ignore case. Compare actual directory entries, not the spelling supplied to stat.
                var matches: [String] = []
                let error = FolderReader().read(folder) { name, entry in
                    let name = String(cString: name)
                    if names.contains(name), !entry.isMountPoint, entry.kind == .folder || entry.kind == .file {
                        matches.append(name)
                    }
                }
                if error != nil { review.inaccessible = true }
                for name in matches where !isCancelled() {
                    let item = try CleanUpDisk.Item(path + "/" + name)
                    guard item.parent == folder.identity else { throw CleanUpRefusal.changed }
                    let size = try CleanUpSurvey.size(of: item, simulated: disk.simulated, isCancelled: isCancelled)
                    review.items.append(Leftover(item: item, folder: place, byName: name != app.bundleID + suffix, size: size))
                }
            } catch Errno.noSuchFileOrDirectory {
                continue
            } catch {
                review.inaccessible = true
            }
        }
        return review
    }

    /// Recheck the signature and other copies after confirmation. An app macOS declines to move must keep its data.
    func remove(_ app: InstalledApp, including selected: [Leftover]) -> CleanUpDisk.Result {
        let inventory = inventory { false }
        var result = CleanUpDisk.Result()
        guard !app.protected, inventory.apps.contains(where: {
            $0.item == app.item && $0.bundleID == app.bundleID && !$0.protected
        }) else {
            result.failures = [disk.display(app.id), String(localized: "The app changed. Scan again before removing it.")]
            return result
        }
        let allowed = selected.isEmpty ? [] : Set(review(app, in: inventory) { false }.items.map(\.item))
        let copies = copies(of: app)
        if copies.running.contains(where: app.isAt) {
            result.failures = [String(localized: "The app is still open. Save your work, quit it and try again.")]
            return result
        }
        let shared = copies.sharesData(with: app)
        let verified: Bool
        do {
            // Measuring data can take a while. A bundle can change in place without changing its directory inode.
            guard let current = read(app.id), current.item == app.item, current.bundleID == app.bundleID,
                  !current.protected else { throw CleanUpRefusal.changed }
            verified = current.verified
            result.moves.append(try disk.move(current.item))
        } catch is CleanUpRefusal {
            result.failures = [disk.display(app.id), String(localized: "The app changed. Scan again before removing it.")]
            return result
        } catch let error as CleanUpDisk.MoveError {
            result.failures = [disk.failure(app.id, error)]
            return result
        } catch {
            result.failures = [disk.display(app.id), String(localized: "macOS may protect App Store apps or require an administrator. The app’s data was left in place.")]
            return result
        }
        for leftover in selected {
            do {
                guard verified, !shared, allowed.contains(leftover.item) else { throw CleanUpRefusal.changed }
                result.moves.append(try disk.move(leftover.item))
            } catch {
                result.failures.append(disk.failure(leftover.id, error))
            }
        }
        return result
    }
}
