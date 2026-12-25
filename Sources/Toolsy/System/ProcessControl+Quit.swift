import Darwin

/// Ending programs. An app is asked, or forced, through macOS; a program outside apps gets a signal.
extension ProcessControl {
    /// Asks the group's app to quit, as its own menu does: it may ask about unsaved documents, or decline. An app without a
    /// Dock icon too. False when it cannot be asked: it has quit, or is not the user's to control.
    @discardableResult
    func quit(_ group: ProcessGroup) -> Bool {
        guard let application = application(of: group) else { return false }
        // It may have documents to save and a window to ask in.
        restore(group.id)
        return application.terminate()
    }

    /// Ends the group's app at once. What it has not saved is lost.
    @discardableResult
    func forceQuit(_ group: ProcessGroup) -> Bool {
        guard let application = application(of: group) else { return false }
        restore(group.id)
        Self.logger.notice("forcing \(group.name, privacy: .public) to quit")
        return application.forceTerminate()
    }

    /// Asks an app to quit and opens it again, in the background, once it has. `reopening` lists it until then. When it does
    /// not quit within two minutes, because it asks about a document or declined, nothing more is done. False when it cannot
    /// be asked to quit.
    @discardableResult
    func reopen(_ group: ProcessGroup) -> Bool {
        guard group.role == .app, let pid = group.applicationPID, !reopening.contains(group.id),
              let key = group.members.first(where: { $0.key.pid == pid })?.key, quit(group) else { return false }
        reopening.insert(group.id)
        Task {
            await calls.waitForExit(of: pid, within: .seconds(120))
            defer { reopening.remove(group.id) }
            guard calls.process(pid)?.key != key else {
                Self.logger.notice("\(group.name, privacy: .public) did not quit and is not opened again")
                return
            }
            if !(await calls.open(app: group.id)) {
                Self.logger.error("\(group.name, privacy: .public) has quit but could not be opened again")
            }
        }
        return true
    }

    /// Ends processes of a group: with SIGTERM, which lets a program finish what it does and which it can ignore, or with
    /// `force` at once, with SIGKILL. Returns those of `members` that still run, after waiting up to `patience` for them to
    /// end. The running app of a group is left alone, as `quit` lets it save first, and so are XPC services, which macOS
    /// starts again.
    func stop(_ members: [ProcessMember], of group: ProcessGroup, force: Bool = false,
              patience: Duration = .seconds(4)) async -> [ProcessMember] {
        let keys = Set(group.members.map(\.key))
        let targets = !group.role.isControllable ? [] : members.filter { member in
            keys.contains(member.key) && !isApp(member, of: group) && !ProcessGrouping.isXPCService(member.executable)
                && running(member) != nil
        }
        if !targets.isEmpty {
            letGo(Set(targets.map(\.key)))
            // Looked at again one by one: ending one can end others, and give their pids away.
            let count = targets.count { running($0) != nil && calls.signal(force ? SIGKILL : SIGTERM, to: $0.key.pid) }
            let act = force ? "ending" : "stopping"
            Self.logger.notice("\(act, privacy: .public) \(group.name, privacy: .public): processes \(count)")
            let deadline = ContinuousClock.now + patience
            for target in targets where calls.process(target.key.pid)?.key == target.key {
                await calls.waitForExit(of: target.key.pid, within: max(deadline - .now, .zero))
            }
        }
        return members.filter { calls.process($0.key.pid)?.key == $0.key }
    }

    private func isApp(_ member: ProcessMember, of group: ProcessGroup) -> Bool {
        group.role == .app && member.key.pid == group.applicationPID
    }

    private func application(of group: ProcessGroup) -> (any QuittableApplication)? {
        group.role.isControllable ? calls.application(of: group) : nil
    }
}
