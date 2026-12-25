import Foundation
import ToolsyShared

extension Mod {
    // MARK: - Queue

    func syncRunningCommands() {
        var next: Set<String> = []
        var switching = false
        if let job = currentJob {
            if let name = job.commandName {
                next.insert(name)
            }
            if phase != .closed, job.isSwitch {
                switching = true
            }
        }
        for job in queue {
            if let name = job.commandName {
                next.insert(name)
            }
            if phase != .closed, job.isSwitch {
                switching = true
            }
        }
        if next != runningCommands {
            runningCommands = next
        }
        if switching != isSwitching {
            isSwitching = switching
        }
    }

    @discardableResult
    func submit(_ work: Work) async -> Bool {
        await withCheckedContinuation { continuation in
            enqueue(Job(work: work, waiters: [continuation]))
        }
    }

    func enqueue(_ job: Job) {
        guard phase != .closed else {
            job.waiters.forEach { $0.resume(returning: false) }
            return
        }
        if case .command(let name, .command, let key?, _) = job.work,
           liveSliders.contains(SliderKey(key: key, command: name)),
           let last = queue.indices.last, case .command(let pendingName, .command, let pendingKey, _) = queue[last].work,
           pendingName == name, pendingKey == key {
            queue[last].work = job.work
            queue[last].waiters += job.waiters
            return
        }
        queue.append(job)
        syncRunningCommands()
        if worker == nil {
            worker = Task { await drain() }
        }
    }

    private func drain() async {
        if let predecessorWork {
            await predecessorWork.value
            self.predecessorWork = nil
        }
        while !queue.isEmpty, !Task.isCancelled {
            let job = queue.removeFirst()
            currentJob = job
            syncRunningCommands()
            let succeeded = await perform(job)
            currentJob = nil
            syncRunningCommands()
            if job.isSwitch {
                reconcile()
            }
            job.waiters.forEach { $0.resume(returning: succeeded) }
            if job.commandName != refreshCommand {
                requestRefresh()
            }
        }
        worker = nil
    }

    private func perform(_ job: Job) async -> Bool {
        switch job.work {
        case .command(let name, let event, let key, let value):
            await execute(name, event: event, key: key, value: value, origin: job.origin) != nil
        case .switchOn:
            await switchOn()
        case .switchOff:
            await switchOff()
        }
    }

    private func switchOn() async -> Bool {
        if let enable = manifest.lifecycle.enable {
            guard let patch = await execute(enable, event: .enable) else {
                setSwitch(false)
                return false
            }
            // The command may correct the switch itself.
            if patch[ReservedStateKey.enabled] != nil { return true }
        }
        setSwitch(true)
        return true
    }

    private func switchOff() async -> Bool {
        guard isEnabled else { return true }
        await stopService()
        if let disable = manifest.lifecycle.disable {
            // On failure the switch stays on and `reconcile` brings the service back.
            guard let patch = await execute(disable, event: .disable) else { return false }
            if patch[ReservedStateKey.enabled] != nil { return true }
        }
        setSwitch(false)
        return true
    }

    private func setSwitch(_ on: Bool) {
        merge([ReservedStateKey.enabled: .bool(on)])
    }

    // MARK: - Commands

    /// Runs one command, applies its outcome and records the run. Returns the applied patch, or nil when it
    /// failed or did not run.
    func execute(_ name: String, event: ModEvent, key: String? = nil, value: JSONValue? = nil, origin: ErrorSource = .user) async -> ModState? {
        let started = Date()
        let clock = ContinuousClock.now
        func record(_ outcome: CommandRun.Outcome, standardError: Data = Data(), outputWasPatch: Bool = false) {
            recordRun(name, event: event, started: started, duration: clock.duration(to: .now), outcome: outcome,
                      standardError: standardError, outputWasPatch: outputWasPatch)
        }
        guard let command = manifest.commands[name] else {
            let message = "\(manifest.name) has no command \"\(name)\"."
            fail(message, command: name, detail: "undefined command", from: origin)
            record(.couldNotStart(message))
            return nil
        }
        let input = CommandInput(event: event, command: name, key: key, value: value, state: state, locale: locale)
        let result: CommandResult
        do {
            if command.privileged {
                if let missing = missingAccess {
                    if origin == .user {
                        fail(missing.localizedDescription, command: name, detail: "no administrator access", from: origin)
                    }
                    record(.refused)
                    return nil
                }
                result = try await privileged.run(modID: id, command: name, input: input)
            } else {
                let dataDir = directories.data.appending(path: id, directoryHint: .isDirectory)
                let builtRequest = try await Self.buildRequest(
                    for: command, modID: id, modDirectory: folder, dataDirectory: dataDir, input: input
                )
                result = try await ProcessRunner.run(builtRequest)
            }
        } catch is CancellationError {
            return nil
        } catch let failure as PrivilegedError {
            fail(failure.localizedDescription, command: name, detail: "administrator helper error", from: origin)
            record(.couldNotStart(failure.localizedDescription))
            accessMayHaveChanged()
            return nil
        } catch {
            fail(error.localizedDescription, command: name, detail: "could not start", from: origin)
            record(.couldNotStart(error.localizedDescription))
            return nil
        }
        let object: ModState? = (!result.succeeded || command.capture == nil) ? CommandOutput(result.stdout).patch : nil
        let outcome: CommandRun.Outcome = result.timedOut ? .timedOut : result.succeeded ? .succeeded : .failed(exitCode: result.exitCode)
        record(outcome, standardError: result.stderr, outputWasPatch: command.capture == nil && object != nil)
        return apply(result, object: object, of: command, named: name, from: origin)
    }

    /// How an unprivileged command or the service is started.
    func request(for command: ModCommand, input: CommandInput) throws -> ProcessRunner.Request {
        try command.request(modID: id, modDirectory: folder, dataDirectory: directories.data.appending(path: id, directoryHint: .isDirectory),
                            input: input)
    }

    private nonisolated static func buildRequest(
        for command: ModCommand, modID: String, modDirectory: URL, dataDirectory: URL, input: CommandInput
    ) async throws -> ProcessRunner.Request {
        try command.request(modID: modID, modDirectory: modDirectory, dataDirectory: dataDirectory, input: input)
    }

    private func apply(_ result: CommandResult, object: ModState?, of command: ModCommand, named name: String, from source: ErrorSource) -> ModState? {
        guard result.succeeded else {
            fail(result.failureMessage(command: name, timeout: command.timeout, reportedPatch: object), command: name,
                 detail: result.failureDetail(timeout: command.timeout), from: source)
            return nil
        }
        var patch: ModState
        if let capture = command.capture {
            patch = [capture: .string(String(decoding: result.stdout, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))]
        } else {
            patch = object ?? [:]
        }
        settleError(in: &patch, reportedBy: source)
        merge(patch)
        return patch
    }

    // MARK: - Refresh

    var refreshCommand: String? { manifest.lifecycle.refresh?.command }

    /// Queues the refresh command unless one is already queued or running.
    func requestRefresh() {
        guard phase == .active, let name = refreshCommand, let command = manifest.commands[name] else { return }
        // Without access the command cannot run; a schedule must not raise the same error every few seconds.
        if command.privileged, missingAccess != nil { return }
        guard currentJob?.commandName != name, !queue.contains(where: { $0.commandName == name }) else { return }
        enqueue(Job(work: .command(name, event: .refresh, key: nil, value: nil), origin: .refresh))
    }

    func updateRefreshSchedule() {
        let interval: Double? = {
            guard phase == .active, let refresh = manifest.lifecycle.refresh, let every = refresh.every else { return nil }
            let inBackground = (refresh.background || isWatched) && (!hasSwitch || isEnabled)
            return isPanelVisible || inBackground ? every : nil
        }()
        guard let interval else {
            refreshTimer?.cancel()
            refreshTimer = nil
            return
        }
        guard refreshTimer == nil else { return }
        let period = timing.duration(interval)
        refreshTimer = Task { [weak self] in
            while true {
                do {
                    try await Task.sleep(for: period)
                } catch {
                    return
                }
                guard let self, !Task.isCancelled else { return }
                requestRefresh()
            }
        }
    }
}
