import AppKit

/// How the user ends a program from Toolsy.
enum ProgramEnding {
    /// The app is asked to quit, as its own menu does.
    case quit
    /// Its processes get a signal.
    case stop
}

extension ProcessGroup {
    /// An app that runs is quit, and so is a program with a window; anything else is stopped. Nil for what is not the user's
    /// to end, and for what macOS would start again at once.
    var ending: ProgramEnding? {
        guard role.isControllable else { return nil }
        if canQuit || canReopen { return .quit }
        return stoppableMembers.isEmpty ? nil : .stop
    }

    /// Only an app can be opened again: how a program was started is not known.
    var canReopen: Bool { role == .app && applicationPID != nil }

    /// The processes that can be stopped, one by one or together: none of an app that runs, as they are parts of it, and not
    /// the one of a program that has a window, which is quit.
    var stoppableMembers: [ProcessMember] {
        guard role.isControllable, !canReopen else { return [] }
        return members.filter { !(canQuit && $0.key.pid == applicationPID) && !ProcessGrouping.isXPCService($0.executable) }
    }
}

/// What the user can do to a program from a list: the one way the Processes page, its menu and the context menus of the
/// lists act, each action with the question asked first, the warning that belongs to it and what is said when it fails.
///
/// A row shows the program as some sample saw it. An action starts from the latest one, and does what the user was asked
/// about, to what they were asked about.
struct ProgramActions {
    let monitor: ProcessMonitor
    let control: ProcessControl
    let overload: OverloadGuard
    let panel: PanelState
    var hasEfficiencyCores = DeviceInfo.current().coreKinds?.contains(.efficiency) == true
    var readFolder: (pid_t) -> String? = ProcessFacts.workingDirectory
    /// The processes that have a place in the Dock, and windows with what may not be saved yet.
    var dockApplications: @MainActor () -> Set<pid_t> = {
        Set(NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }.map(\.processIdentifier))
    }
    var announce: @MainActor (String) -> Void = VoiceOver.announce

    private func current(_ group: ProcessGroup) -> ProcessGroup {
        monitor.groups.first { $0.id == group.id } ?? group
    }

    // MARK: Speed

    enum Pace: Equatable {
        case full
        case slowed(SlowReason)
        /// The user works in it, so it is not slowed down.
        case inFront
    }

    func pace(of group: ProcessGroup) -> Pace {
        if let slowed = control.slowed.first(where: { $0.id == group.id }) { return .slowed(slowed.reason) }
        return control.isInFront(group) ? .inFront : .full
    }

    /// What there is to know about the speed of a program: what slowing it down means on this Mac before it is done, and how
    /// long it lasts after.
    func note(on group: ProcessGroup) -> String {
        if control.reopening.contains(group.id) { return String(localized: "It opens again as soon as it has quit.") }
        return switch pace(of: group) {
        case .full where hasEfficiencyCores:
            String(localized: "Slowed down, it goes on working, but only on the efficiency cores.")
        case .full:
            String(localized: "Slowed down, it goes on working, but with the lowest priority.")
        case .slowed(.overload):
            String(localized: "Slowed down by overload protection until the Mac catches up.")
        case .slowed(.user) where group.role == .app:
            String(localized: "Slowed down until you choose Full Speed or switch to it.")
        case .slowed(.user):
            String(localized: "Slowed down until you choose Full Speed.")
        case .inFront:
            Self.inFront
        }
    }

    private static var inFront: String { String(localized: "It is in front, and what you work in isn’t slowed down.") }

    func slowDown(_ group: ProcessGroup) {
        let group = current(group)
        guard !control.slowDown(group, because: .user) else { return }
        if control.isInFront(group) {
            tell(String(localized: "“\(group.name)” can’t be slowed down now"), Self.inFront)
        } else {
            tell(String(localized: "“\(group.name)” couldn’t be slowed down"),
                 String(localized: "It may have ended, or something else has slowed it down already."))
        }
    }

    func restore(_ group: ProcessGroup) {
        control.restore(group.id)
        guard control.slowed.contains(where: { $0.id == group.id }) else { return }
        tell(String(localized: "Still slowed down: \(group.name)"),
             String(localized: "macOS didn’t let Toolsy bring back full speed. Quitting and opening it again does."))
    }

    // MARK: Overload protection

    /// Only overload protection slows anything down by itself, so without it there is nothing to be kept from.
    func offersProtection(of group: ProcessGroup) -> Bool {
        overload.isOn || isProtected(group)
    }

    func isProtected(_ group: ProcessGroup) -> Bool {
        overload.protected.contains { $0.id == group.id }
    }

    func setProtected(_ isProtected: Bool, _ group: ProcessGroup) {
        isProtected ? overload.protect(group.id, name: group.name) : overload.unprotect(group.id)
    }

    // MARK: Quitting an app

    func quit(_ group: ProcessGroup) {
        let group = current(group)
        panel.confirm(ConfirmationRequest(
            title: String(localized: "Quit “\(group.name)”?"),
            message: String(localized: "“\(group.name)” may ask you to save changes first. Nothing is forced to close."),
            icon: "xmark.circle",
            iconTint: .orange,
            confirmTitle: String(localized: "Quit"),
            onConfirm: { if !control.quit(group) { tellNotAsked(group) } }
        ))
    }

    func reopen(_ group: ProcessGroup) {
        let group = current(group)
        panel.confirm(ConfirmationRequest(
            title: String(localized: "Reopen “\(group.name)”?"),
            message: String(localized: "It quits and opens again in the background, as long as it has quit within two minutes. It may ask you to save changes first."),
            icon: "arrow.clockwise.circle",
            confirmTitle: String(localized: "Reopen"),
            onConfirm: { if !control.reopen(group) { tellNotAsked(group) } }
        ))
    }

    private func tellNotAsked(_ group: ProcessGroup) {
        tell(String(localized: "“\(group.name)” couldn’t be asked to quit"), String(localized: "It may have quit already."))
    }

    func forceQuit(_ group: ProcessGroup) {
        let group = current(group)
        panel.confirm(ConfirmationRequest(
            title: String(localized: "Force “\(group.name)” to quit?"),
            message: String(localized: "It ends at once, without asking you about anything."),
            warning: Self.unsaved,
            confirmTitle: String(localized: "Force Quit"),
            isDestructive: true,
            onConfirm: {
                guard !control.forceQuit(group) else { return }
                tell(String(localized: "“\(group.name)” couldn’t be forced to quit"), String(localized: "It may have quit already."))
            }
        ))
    }

    private static var unsaved: String { String(localized: "What isn’t saved is lost.") }

    // MARK: Stopping a program

    /// Asks, then stops `member` of a program or all of it, and offers to force what takes no notice. `isWaiting` hears when
    /// the wait for the processes to end begins and when it is over.
    func stop(_ member: ProcessMember? = nil, of group: ProcessGroup, isWaiting: @MainActor (Bool) -> Void = { _ in }) async {
        let group = current(group), applications = dockApplications()
        // A signal ends an app without a word about what is not saved, so it is for the user to quit.
        let targets = (member.map { [$0] } ?? group.stoppableMembers).filter { !applications.contains($0.key.pid) }
        guard !targets.isEmpty else {
            return tell(String(localized: "“\(group.name)” has a window open"),
                        String(localized: "Quit it from its own menu, so that it can ask you to save changes."))
        }
        guard await panel.ask(question(targets, of: group)) else { return }
        await end(targets, of: group, force: false, isWaiting: isWaiting)
    }

    func forceStop(_ group: ProcessGroup) async {
        let group = current(group), targets = group.stoppableMembers
        guard await panel.ask(forceQuestion(targets, of: group)) else { return }
        await end(targets, of: group, force: true) { _ in }
    }

    private func end(_ members: [ProcessMember], of group: ProcessGroup, force: Bool, isWaiting: @MainActor (Bool) -> Void) async {
        isWaiting(true)
        let left = await control.stop(members, of: group, force: force)
        isWaiting(false)
        guard !left.isEmpty else { return announce(String(localized: "Processes stopped: \(members.count)")) }
        // With the panel closed nobody is there to answer, and the answer to one question must not become that to another.
        guard panel.isPresented, panel.dialog == nil else { return }
        guard !force else {
            return tell(String(localized: "“\(group.name)” couldn’t be stopped"),
                        String(localized: "macOS hasn’t ended it yet: it may be waiting for a disk or the network."))
        }
        let request = forceQuestion(left, of: group, title: String(localized: "“\(group.name)” is still running"),
                                    message: String(localized: "Processes that have not ended: \(left.count). They may need longer, or take no notice."))
        if await panel.ask(request) { await end(left, of: group, force: true, isWaiting: isWaiting) }
    }

    private func question(_ targets: [ProcessMember], of group: ProcessGroup) -> ConfirmationRequest {
        let isOne = targets.count == 1
        return ConfirmationRequest(
            title: !isOne ? String(localized: "Stop all of “\(group.name)”?")
                : group.members.count == 1 ? String(localized: "Stop “\(group.name)”?")
                : String(localized: "Stop one process of “\(group.name)”?"),
            message: isOne ? String(localized: "It is asked to end and can finish what it is doing first.")
                : String(localized: "Its processes (\(targets.count)) are asked to end and can finish what they are doing first."),
            details: places(of: targets, in: group),
            icon: "stop.circle",
            iconTint: .orange,
            confirmTitle: String(localized: "Stop")
        )
    }

    private func forceQuestion(_ targets: [ProcessMember], of group: ProcessGroup, title: String? = nil,
                               message: String? = nil) -> ConfirmationRequest {
        ConfirmationRequest(
            title: title ?? String(localized: "Force “\(group.name)” to stop?"),
            message: message ?? (targets.count == 1
                ? String(localized: "It ends at once, without finishing what it is doing.")
                : String(localized: "Its processes (\(targets.count)) end at once, without finishing what they are doing.")),
            warning: Self.unsaved,
            details: places(of: targets, in: group),
            confirmTitle: String(localized: "Force Stop"),
            isDestructive: true
        )
    }

    /// Where processes run, the place of the most first: what tells one “node” from another.
    private func places(of members: [ProcessMember], in group: ProcessGroup) -> [String] {
        let paths = members.map { ProcessPlace(of: $0, role: group.role, readFolder: readFolder).path }
        let ranked = Dictionary(grouping: paths, by: \.self).sorted { ($1.value.count, $0.key) < ($0.value.count, $1.key) }
        let listed = ranked.prefix(ProgramDetail.mostLines).map { $0.value.count > 1 ? "\($0.key) ×\($0.value.count)" : $0.key }
        return ranked.count > listed.count ? listed + ["…"] : listed
    }

    // MARK: Finder

    func showInFinder(_ group: ProcessGroup) {
        let group = current(group)
        guard let path = file(of: group), FileManager.default.fileExists(atPath: path) else {
            return tell(String(localized: "“\(group.name)” can’t be shown in Finder"), String(localized: "Its file is no longer there."))
        }
        NSWorkspace.shared.activateFileViewerSelecting([URL(filePath: path)])
    }

    /// An app, or the program itself. What an interpreter runs is not told, and the interpreter is not what the user looks
    /// for: then it is the folder the program runs in.
    func file(of group: ProcessGroup) -> String? {
        if group.id.hasPrefix("/") { return group.id }
        guard let member = group.members.first else { return nil }
        let place = ProcessPlace(of: member, role: group.role, readFolder: readFolder)
        return (group.interpreter == nil ? nil : place.folder) ?? member.executable
    }

    /// Something that could not be done, in a notice.
    private func tell(_ title: String, _ message: String) {
        panel.confirm(ConfirmationRequest(title: title, message: message, confirmTitle: String(localized: "OK"), cancelTitle: nil))
    }
}
