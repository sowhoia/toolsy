import Foundation
import ToolsyShared

extension Mod {
    var wantsService: Bool {
        manifest.lifecycle.service != nil && phase == .active && isEnabled && !isSwitching
    }

    /// `restart`: Toolsy itself starts the service again (after a crash, or for changed settings or files).
    func startServiceIfNeeded(restart: Bool = false) {
        guard wantsService, service == nil, pendingServiceStart == nil, serviceTermination == nil,
              let name = manifest.lifecycle.service, let command = manifest.commands[name] else { return }
        let started = ContinuousClock.now
        do {
            let request = try request(for: command, input: CommandInput(event: .service, command: name, state: state, locale: locale))
            let process = try ServiceProcess(
                executable: request.executable, arguments: request.arguments, environment: request.environment,
                directory: folder, input: request.stdin
            )
            let events = Task { [weak self] in
                for await event in process.events {
                    switch event {
                    case .line(let line):
                        self?.serviceWrote(line)
                    case .exit(let status, let errorTail):
                        await self?.serviceExited(process, status: status, errorTail: errorTail)
                    }
                }
            }
            service = (process, events, started)
            recordService(process)
            recordRun(name, event: .service, outcome: restart ? .restarted : .started)
        } catch {
            recordRun(name, event: .service, outcome: .couldNotStart(error.localizedDescription))
            serviceFailed(error.localizedDescription, detail: "could not start", ranFor: .zero)
        }
    }

    private func serviceWrote(_ line: Data) {
        guard phase == .active, var patch = CommandOutput(line).patch else { return }
        settleError(in: &patch, reportedBy: .service)
        merge(patch, fromService: true)
    }

    private func serviceExited(_ process: ServiceProcess, status: Int32, errorTail: Data) async {
        // A service stopped on purpose is no longer the current one.
        guard let current = service, current.process === process, let name = manifest.lifecycle.service else { return }
        service = nil
        let ranFor = current.started.duration(to: .now)
        recordRun(name, event: .service, started: Date(timeIntervalSinceNow: -(ranFor / .seconds(1))), duration: ranFor,
                  outcome: .exited(status: status), standardError: errorTail)
        // Whatever it started dies with it. Track in `serviceTermination` so concurrent stoppers wait for it.
        let previousTermination = serviceTermination
        let grace = timing.killGrace
        let task = Task {
            await previousTermination?.value
            await process.terminateGroup(grace: grace)
            forgetService(process)
        }
        serviceTermination = task
        await task.value
        if serviceTermination == task {
            serviceTermination = nil
        }
        // Stopped, restarted or closed meanwhile: this exit no longer decides anything.
        guard wantsService, service == nil, pendingServiceStart == nil else { return }
        if status == 0 {
            logger.info("mod \(self.id, privacy: .public): service exited with status 0, switching off")
            await setEnabled(false)
            return
        }
        serviceFailed(CommandResult(exitCode: status, stderr: errorTail).serviceFailureMessage, detail: "exit status \(status)", ranFor: ranFor)
    }

    /// Shows why the service is down and restarts it after 1, 2, 4 … 60 s; a healthy run resets the delay.
    private func serviceFailed(_ message: String, detail: String, ranFor: Duration) {
        report(message, from: .service)
        if ranFor >= timing.healthyRun {
            nextBackoff = 1
        }
        let delay = nextBackoff
        nextBackoff = min(nextBackoff * 2, 60)
        if restartDelays.count >= 16 {
            restartDelays.removeFirst(restartDelays.count - 16 + 1)
        }
        restartDelays.append(delay)
        logger.error("mod \(self.id, privacy: .public): service failed (\(detail, privacy: .public)), restarting in \(delay) s")
        let wait = timing.duration(delay)
        pendingServiceStart?.cancel()
        serviceStartToken &+= 1
        let token = serviceStartToken
        pendingServiceStart = Task { [weak self] in
            do {
                try await Task.sleep(for: wait)
            } catch {
                return
            }
            guard let self, !Task.isCancelled, serviceStartToken == token else { return }
            pendingServiceStart = nil
            startServiceIfNeeded(restart: true)
        }
    }

    /// Settings changed: restart a running (or scheduled) service once the changes settle.
    func restartServiceSoon() {
        restartService(after: timing.settingsDebounce)
    }

    /// Restarts a running (or scheduled) service after `delay`, replacing any start already scheduled.
    func restartService(after delay: Duration) {
        guard service != nil || pendingServiceStart != nil else { return }
        pendingServiceStart?.cancel()
        serviceStartToken &+= 1
        let token = serviceStartToken
        pendingServiceStart = Task { [weak self] in
            do {
                try await Task.sleep(for: delay)
            } catch {
                return
            }
            guard let self, !Task.isCancelled, serviceStartToken == token else { return }
            await terminateService()
            // A stop requested meanwhile cancelled this restart.
            guard !Task.isCancelled, serviceStartToken == token else { return }
            pendingServiceStart = nil
            startServiceIfNeeded(restart: true)
        }
    }

    /// Stops the service and cancels any scheduled start; returns when its process group is gone.
    func stopService() async {
        serviceStartToken &+= 1
        pendingServiceStart?.cancel()
        pendingServiceStart = nil
        await terminateService()
    }

    func terminateService() async {
        if let current = service {
            service = nil
            let previousTermination = serviceTermination
            let grace = timing.killGrace
            let task = Task {
                await previousTermination?.value
                await current.process.terminateGroup(grace: grace)
                await current.events.value
                forgetService(current.process)
            }
            serviceTermination = task
            await task.value
            if serviceTermination == task {
                serviceTermination = nil
            }
        } else if let pending = serviceTermination {
            await pending.value
        }
    }

    /// Notes which process the service is, so a later launch can stop it should this one die first.
    private func recordService(_ process: ServiceProcess) {
        do {
            // Nil when the process is already gone; its exit event then cleans up as usual.
            try ServiceRecord(pid: process.processIdentifier)?.save(for: id, in: directories)
        } catch {
            // The service works without the record; only the cleanup after a crash of Toolsy is lost.
            logger.error("mod \(self.id, privacy: .public): cannot record the service process: \(error.localizedDescription)")
        }
    }

    /// Removes the record of `process` unless a newer service has replaced it meanwhile.
    private func forgetService(_ process: ServiceProcess) {
        guard service == nil || service?.process === process else { return }
        ServiceRecord.remove(for: id, in: directories)
    }
}
