import AppKit

/// What the user does at the Mac, as far as its workspace tells: when they last used each running app, meaning when it was
/// last in front, and whether they are there at all. Observers for the life of Toolsy; nothing is polled.
///
/// Apps are known by pid and start time: a pid that macOS has given to another process is not the old app. What was in
/// front before Toolsy started nobody can tell, and `LastUse` keeps that apart from what Toolsy has seen.
final class AppActivity {
    nonisolated enum LastUse: Equatable, Sendable {
        /// It is in front.
        case now
        /// It was in front until then.
        case until(Date)
        /// Launched then, under Toolsy's eyes, and not in front since.
        case sinceLaunch(Date)
        /// Not in front since Toolsy began to watch, then. The user may have used it just before.
        case sinceWatching(Date)

        /// Since when it has not been in front, as far as Toolsy can tell; nil while it is.
        var idleSince: Date? {
            switch self {
            case .now: nil
            case .until(let date), .sinceLaunch(let date), .sinceWatching(let date): date
            }
        }
    }

    /// Since when the user has been at the Mac, breaks aside; nil while nobody is: the Mac or its displays asleep, another
    /// user's session in front, or before `start`.
    private(set) var presentSince: Date?
    /// Being away for less than this is a break, a lunch or a meeting: what was idle before it still is. After more, as after
    /// a night, nothing says yet what the user will come back to.
    static let longestBreak: TimeInterval = 60 * 60
    /// When each app that was in front stopped being it.
    private(set) var left: [ProcessKey: Date] = [:]

    private let center: NotificationCenter
    private let frontmost: () -> pid_t?
    private let key: (pid_t) -> ProcessKey?
    private let isDisplayAwake: () -> Bool
    private let isSessionInFront: () -> Bool
    private let now: () -> Date
    private var observers: [any NSObjectProtocol] = []
    private var activationHandlers: [(NSRunningApplication) -> Void] = []
    private var presenceHandlers: [(Bool) -> Void] = []
    private var watchingSince: Date?
    private var front: ProcessKey?
    private var lastStay: (since: Date, until: Date)?

    init(center: NotificationCenter = NSWorkspace.shared.notificationCenter,
         frontmost: @escaping () -> pid_t? = { NSWorkspace.shared.frontmostApplication?.processIdentifier },
         key: @escaping (pid_t) -> ProcessKey? = ProcessSampler.key,
         isDisplayAwake: @escaping () -> Bool = { CGDisplayIsAsleep(CGMainDisplayID()) == 0 },
         isSessionInFront: @escaping () -> Bool = AppActivity.isSessionOnConsole,
         now: @escaping () -> Date = { .now }) {
        self.center = center
        self.frontmost = frontmost
        self.key = key
        self.isDisplayAwake = isDisplayAwake
        self.isSessionInFront = isSessionInFront
        self.now = now
    }

    isolated deinit {
        observers.forEach(center.removeObserver)
    }

    /// Starts watching, for good. The presence handlers hear at once if somebody is there.
    func start() {
        guard observers.isEmpty else { return }
        watchingSince = now()
        front = frontmost().flatMap(key)
        if isDisplayAwake(), isSessionInFront() { setPresent(true) }
        let activation = NSWorkspace.didActivateApplicationNotification
        observers.append(center.addObserver(forName: activation, object: nil, queue: .main) { [weak self] notification in
            let application = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            guard let application else { return }
            MainActor.assumeIsolated { self?.activated(application) }
        })
        for name in Absence.notifications {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.setPresent(false) }
            })
        }
        for name in Self.returns {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.mayBeBack(name) }
            })
        }
    }

    // MARK: Apps

    /// `handler` runs each time an app comes to the front, after Toolsy has noted it.
    func addActivationHandler(_ handler: @escaping (NSRunningApplication) -> Void) {
        activationHandlers.append(handler)
    }

    /// The last use of the app that `group` is; nil for a program outside apps, which is never in front, and before
    /// `start`. An app nested in another counts for the outer one, as in the group: Simulator for Xcode.
    func lastUse(of group: ProcessGroup) -> LastUse? {
        guard let watchingSince else { return nil }
        var keys = group.members.map(\.key)
        if keys.isEmpty, let own = group.applicationPID.flatMap(key) { keys = [own] }
        if let front, keys.contains(front) { return .now }
        if let last = keys.compactMap({ left[$0] }).max() { return .until(last) }
        guard let application = group.applicationPID else { return nil }
        let launched = group.members.first { $0.key.pid == application }?.started
        return launched.flatMap { $0 > watchingSince ? .sinceLaunch($0) : nil } ?? .sinceWatching(watchingSince)
    }

    private func activated(_ application: NSRunningApplication) {
        noteFront(application.processIdentifier)
        for handler in activationHandlers { handler(application) }
    }

    /// Another app is in front: the one before was used until now.
    func noteFront(_ pid: pid_t) {
        let next = key(pid)
        if let front, front != next { left[front] = now() }
        front = next
        // An app that has quit is forgotten: whatever has its pid is another.
        left = left.filter { key($0.key.pid) == $0.key }
    }

    // MARK: Presence

    /// What the workspace posts when somebody may be back. None of them alone means it, unlike those of `Absence`: the Mac
    /// can wake with its displays dark, and the displays wake for another user's session too.
    private static let returns = [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification,
                                  NSWorkspace.sessionDidBecomeActiveNotification]

    /// `handler` runs when the user leaves (false) and when they are back (true).
    func addPresenceHandler(_ handler: @escaping (_ isPresent: Bool) -> Void) {
        presenceHandlers.append(handler)
    }

    private func mayBeBack(_ notification: Notification.Name) {
        // What the notification itself says needs no asking, and may not have reached the window server's answer yet.
        guard notification == NSWorkspace.screensDidWakeNotification || isDisplayAwake(),
              notification == NSWorkspace.sessionDidBecomeActiveNotification || isSessionInFront() else { return }
        setPresent(true)
    }

    private func setPresent(_ isPresent: Bool) {
        guard isPresent != (presentSince != nil) else { return }
        let now = now()
        if isPresent {
            presentSince = lastStay.flatMap { now.timeIntervalSince($0.until) < Self.longestBreak ? $0.since : nil } ?? now
        } else {
            lastStay = presentSince.map { ($0, now) }
            presentSince = nil
        }
        for handler in presenceHandlers { handler(isPresent) }
    }

    /// Whether this login session has the displays, rather than another user's after switching. True when nobody can tell.
    nonisolated static func isSessionOnConsole() -> Bool {
        (CGSessionCopyCurrentDictionary() as? [String: Any])?[kCGSessionOnConsoleKey] as? Bool ?? true
    }
}
