import AppKit
import ToolsyShared

/// Keep the boundary around the Mac explicit. Even looking up a file's icon or a shortcut's name can hit the disk.
struct ActionCalls {
    var sound: any SoundSource
    var switches: () -> [ToolKind: Bool]
    var change: (ToolKind, Bool) throws -> Void
    var observe: ((@Sendable () -> Void)?) -> Void
    var disks: () async throws -> [URL]
    var eject: (URL) async throws -> Void
    var screenAccess: (Bool) -> Bool
    var settings: () throws -> Void
    var screenshot: () async throws -> Data?
    var copyImage: (Data) throws -> Void
    var readScreen: () async throws -> String?
    var sample: () async throws -> String?
    var copy: (String) throws -> Void
    var lock: () throws -> Void
    var saver: () async throws -> Void
    var open: (URL) async throws -> Void
    var choose: (PanelState) async -> URL?
    var applications: () async throws -> [ToolChoice]
    var icon: (URL) async -> NSImage?
    var shortcuts: () async throws -> [ToolChoice]
    var run: (String) async throws -> Void
    var hud: (String, String) -> Void
    var announce: (String) -> Void
    var stop: () -> Void

    static func live() -> Self {
        let display = DisplaySwitches()
        let volumes = VolumeObserver()
        let screen = ScreenActions()
        return Self(sound: MacSound(), switches: {
            [.darkMode: display.darkMode, .nightShift: display.nightShift].compactMapValues { $0 }
        }, change: display.change, observe: {
            display.observe($0)
            volumes.observe($0)
        }, disks: mountedDisks, eject: ejectDisk, screenAccess: { request in
            request ? CGRequestScreenCaptureAccess() : CGPreflightScreenCaptureAccess()
        }, settings: {
            guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"),
                  NSWorkspace.shared.open(url) else { throw ActionError(String(localized: "Could not open System Settings.")) }
        }, screenshot: { try await screen.screenshot() }, copyImage: { png in
            try ToolExchange.live.copy([ScreenActions.imageItem(png)])
        }, readScreen: ScreenActions.read, sample: screen.sample,
        copy: { try ToolExchange.live.copy([$0 as NSString]) }, lock: DisplaySwitches.lock, saver: {
            _ = try await NSWorkspace.shared.openApplication(
                at: URL(filePath: "/System/Library/CoreServices/ScreenSaverEngine.app"), configuration: .init())
        }, open: { url in
            if url.isFileURL, !(await exists(url)) { throw ActionError(String(localized: "File not found. Choose it again in Customise.")) }
            try Task.checkCancellation()
            _ = try await NSWorkspace.shared.open(url, configuration: .init())
        }, choose: { panel in
            let picker = NSOpenPanel()
            picker.canChooseDirectories = true
            picker.canChooseFiles = true
            picker.allowsMultipleSelection = false
            return await panel.chooseFiles(picker).first
        }, applications: applicationsOnMac, icon: { url in
            guard await exists(url) else { return nil }
            return NSWorkspace.shared.icon(forFile: url.path(percentEncoded: false))
        }, shortcuts: {
            let result = try await shortcutsCommand(["list", "--show-identifiers"])
            return try ToolChoice.shortcuts(String(decoding: result.stdout, as: UTF8.self))
        }, run: { id in _ = try await shortcutsCommand(["run", id]) }, hud: ToolHUD.show, announce: { VoiceOver.announce($0) },
        stop: {
            screen.stop()
            ToolHUD.dismiss()
        })
    }

    @concurrent private static func exists(_ url: URL) async -> Bool {
        FileManager.default.fileExists(atPath: url.path(percentEncoded: false))
    }

    private static func shortcutsCommand(_ arguments: [String]) async throws -> CommandResult {
        let request = ProcessRunner.Request(executable: URL(filePath: "/usr/bin/shortcuts"), arguments: arguments,
                                            environment: ProcessInfo.processInfo.environment, timeout: 300)
        let result = try await ProcessRunner.run(request)
        guard result.succeeded else {
            let reason = String(decoding: result.stderr, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            throw ActionError(reason.isEmpty ? String(localized: "Open Shortcuts and check the command.") : reason)
        }
        return result
    }

    @concurrent private static func ejectDisk(_ url: URL) async throws {
        try Task.checkCancellation()
        try NSWorkspace.shared.unmountAndEjectDevice(at: url)
    }

    @concurrent private static func mountedDisks() async throws -> [URL] {
        let keys: Set<URLResourceKey> = [.volumeIsEjectableKey, .volumeIsLocalKey, .volumeIsInternalKey]
        guard let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: Array(keys),
                                                               options: .skipHiddenVolumes) else {
            throw ActionError(String(localized: "Could not list disks. Check Finder."))
        }
        return try urls.filter { url in
            try Task.checkCancellation()
            let info = try url.resourceValues(forKeys: keys)
            return info.volumeIsEjectable == true && info.volumeIsLocal == true && info.volumeIsInternal != true
        }
    }

    private static func applicationsOnMac() async throws -> [ToolChoice] {
        let running = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }.compactMap(\.bundleURL)
        return try await installed(running: running)
    }

    @concurrent private static func installed(running: [URL]) async throws -> [ToolChoice] {
        let manager = FileManager.default
        let folders = manager.urls(for: .applicationDirectory, in: [.localDomainMask, .systemDomainMask, .userDomainMask])
        var urls = Set(running)
        for folder in folders where manager.fileExists(atPath: folder.path) {
            guard let apps = manager.enumerator(at: folder, includingPropertiesForKeys: [.isApplicationKey],
                                                options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
            while let url = apps.nextObject() as? URL {
                try Task.checkCancellation()
                if url.pathExtension.lowercased() == "app" { urls.insert(url) }
            }
        }
        return urls.map { url in
            ToolChoice(id: url.absoluteString, name: manager.displayName(atPath: url.path), running: running.contains(url))
        }.sorted(by: ToolChoice.precedes)
    }
}

private final class VolumeObserver {
    private var tokens: [NSObjectProtocol] = []

    func observe(_ changed: (@Sendable () -> Void)?) {
        let center = NSWorkspace.shared.notificationCenter
        for token in tokens { center.removeObserver(token) }
        tokens = []
        if let changed {
            tokens = [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification, NSWorkspace.didRenameVolumeNotification]
                .map { center.addObserver(forName: $0, object: nil, queue: .main) { _ in changed() } }
        }
    }
}
