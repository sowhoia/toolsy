import AppKit

/// Resolve both halves of each switch together. A missing setter means the button is unavailable too.
final class DisplaySwitches {
    private typealias ReadTheme = @convention(c) () -> Bool
    private typealias SetTheme = @convention(c) (Bool) -> Void
    private typealias Status = @convention(c) (NSObject, Selector, UnsafeMutableRawPointer) -> Bool
    private typealias Enable = @convention(c) (NSObject, Selector, Bool) -> Bool
    private typealias Notify = @convention(c) (NSObject, Selector, (@convention(block) () -> Void)?) -> Void

    private let theme: (read: ReadTheme, set: SetTheme)? = {
        guard let library = framework("SkyLight"),
              let get = dlsym(library, "SLSGetAppearanceThemeLegacy"),
              let set = dlsym(library, "SLSSetAppearanceThemeLegacy") else { return nil }
        return (unsafeBitCast(get, to: ReadTheme.self), unsafeBitCast(set, to: SetTheme.self))
    }()

    private static let brightness = framework("CoreBrightness")
    private let client: NSObject? = {
        guard brightness != nil, let type = NSClassFromString("CBBlueLightClient") as? NSObject.Type else { return nil }
        let instance = type.init()
        let supported = NSSelectorFromString("supported")
        guard instance.responds(to: supported), let method = instance.method(for: supported),
              unsafeBitCast(method, to: (@convention(c) (NSObject, Selector) -> Bool).self)(instance, supported) else { return nil }
        return instance
    }()
    private let get = NSSelectorFromString("getBlueLightStatus:")
    private let set = NSSelectorFromString("setEnabled:")
    private let notify = NSSelectorFromString("setStatusNotificationBlock:")
    private var token: NSObjectProtocol?

    private static func framework(_ name: String) -> UnsafeMutableRawPointer? {
        dlopen("/System/Library/PrivateFrameworks/\(name).framework/\(name)", RTLD_LAZY | RTLD_LOCAL)
    }

    var darkMode: Bool? { theme?.read() }

    var nightShift: Bool? {
        guard let client, client.responds(to: set), client.responds(to: get),
              let method = class_getInstanceMethod(type(of: client), get),
              let encoding = method_copyArgumentType(method, 2) else { return nil }
        defer { free(encoding) }
        // The first two BOOLs are active and enabled. Only accept known layouts; the client writes the entire struct.
        let layout = String(cString: encoding)
        guard ["^{?=BBBi{?={?=ii}{?=ii}}QB}", "^{?=BBBi{?={?=ii}{?=ii}}Q}"].contains(layout) else { return nil }
        return withUnsafeTemporaryAllocation(byteCount: 40, alignment: 8) { bytes in
            let status = unsafeBitCast(method_getImplementation(method), to: Status.self)
            guard status(client, get, bytes.baseAddress!) else { return nil }
            return bytes[1] != 0
        }
    }

    func change(_ kind: ToolKind, to on: Bool) throws {
        if kind == .darkMode, let theme {
            theme.set(on)
        } else if kind == .nightShift, nightShift != nil, let client, let method = client.method(for: set) {
            guard unsafeBitCast(method, to: Enable.self)(client, set, on) else {
                throw ActionError(String(localized: "Could not change Night Shift. Check Displays in System Settings."))
            }
        } else {
            throw ActionError.unavailable
        }
    }

    func observe(_ changed: (@Sendable () -> Void)?) {
        let center = DistributedNotificationCenter.default()
        if let token { center.removeObserver(token); self.token = nil }
        if let changed {
            token = center.addObserver(forName: .init("AppleInterfaceThemeChangedNotification"),
                                       object: nil, queue: .main) { _ in changed() }
        }
        if let client, client.responds(to: notify), let method = client.method(for: notify) {
            unsafeBitCast(method, to: Notify.self)(client, notify, changed)
        }
    }

    static func lock() throws {
        guard let library = framework("login") else { throw ActionError.unavailable }
        defer { dlclose(library) }
        guard let symbol = dlsym(library, "SACLockScreenImmediate") else { throw ActionError.unavailable }
        let lock = unsafeBitCast(symbol, to: (@convention(c) () -> OSStatus).self)
        guard lock() == noErr else { throw ActionError(String(localized: "Could not lock the screen.")) }
    }
}
