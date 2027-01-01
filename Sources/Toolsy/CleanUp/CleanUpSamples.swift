#if DEBUG
import Darwin
import Foundation
import System

/// Sparse files give the stand realistic sizes without filling the disk. Never open an existing file for writing.
nonisolated extension CleanUpDisk {
    func seedApps() throws {
        guard simulated, try missing("Applications") else { return }
        for (name, version, days, mb) in [
            ("Pixelmator Pro", "3.6.15", 211, 1430), ("Arc", "1.94", 2, 812), ("Linear", "1.37", 13, 548),
            ("Sketch", "102.2", 318, 395), ("Things", "3.21", 4, 184), ("Transmit", "5.11", 42, 113),
            ("Bear", "2.5", 188, 89), ("IINA", "1.4", 1, 76),
        ] {
            let id = "studio.example." + name.lowercased().replacingOccurrences(of: " ", with: "")
            let app = "Applications/" + name + ".app/Contents/"
            let properties: [String: Any] = [
                "CFBundleIdentifier": id, "CFBundleShortVersionString": version, "SigningIdentifier": id,
                "LastUse": Date.now.addingTimeInterval(-Double(days * 86_400)),
            ]
            let info = try PropertyListSerialization.data(fromPropertyList: properties, format: .binary, options: 0)
            try sample(app + "Info.plist", data: info)
            try sample(app + "Resources/Assets.car", mb: mb)
            try sample("Library/Caches/" + id + "/Thumbnails", mb: mb / 5)
            try sample("Library/Application Support/" + name + "/Presets", mb: mb / 12)
            try sample("Library/Preferences/" + id + ".plist", mb: 1)
            try sample("Library/Logs/" + id + "/Activity.log", mb: 3)
        }
    }

    func seedFiles() throws {
        guard simulated, try missing("Movies"), try missing("Downloads"), try missing("Documents") else { return }
        for (path, mb, days) in [
            ("Movies/Osaka • 4K.mov", 3120, 47), ("Movies/Screen recording.mov", 946, 4),
            ("Movies/Showreel.mp4", 580, 101), ("Downloads/Studio session.zip", 1720, 205),
            ("Downloads/Fonts 2025.tar.gz", 492, 396), ("Downloads/Resolve.dmg", 1310, 138),
            ("Downloads/Audio Tools.pkg", 720, 68), ("Documents/Portfolio.key", 330, 11),
            ("Documents/Field notes.pdf", 115, 124), ("Documents/Interviews.wav", 870, 22),
            ("Downloads/Sketches.zip", 76, 56),
        ] {
            try sample(path, mb: mb, days: days)
        }
    }

    private func missing(_ name: String) throws -> Bool {
        let root = try home.open()
        do {
            _ = try root.info(of: name)
            return false
        } catch {
            guard error == .noSuchFileOrDirectory else { throw error }
            return true
        }
    }

    private func sample(_ path: String, mb: Int = 0, days: Int = 0, data: Data? = nil) throws {
        guard let path = CleanUpPath(names: path.components(separatedBy: "/")) else { throw CleanUpRefusal.changed }
        var folder = try home.open()
        let device = folder.identity.device
        for name in path.names.dropLast() {
            do { folder = try folder.open(name) } catch {
                guard error == .noSuchFileOrDirectory else { throw error }
                folder = try folder.makeFolder(name)
            }
            guard folder.identity.device == device else { throw CleanUpRefusal.otherVolume }
        }
        let fd = openat(folder.descriptor, path.name, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, S_IRUSR | S_IWUSR)
        guard fd >= 0 else { throw Errno.last }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        if let data {
            try file.write(contentsOf: data)
        } else {
            try file.truncate(atOffset: UInt64(mb) * 1_000_000)
            let date = timeval(tv_sec: time(nil) - days * 86_400, tv_usec: 0)
            guard futimes(fd, [date, date]) == 0 else { throw Errno.last }
        }
        try file.close()
    }
}
#endif
