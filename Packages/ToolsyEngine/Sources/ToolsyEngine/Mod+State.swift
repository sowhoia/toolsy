import Foundation
import ToolsyShared

extension Mod {
    /// Applies a patch. Keys whose value does not change are not written, so an identical patch leaves
    /// `state` untouched and re-renders nothing; chart histories still record its numbers.
    func merge(_ patch: ModState, fromService: Bool = false, debounceSave: Bool = false) {
        // A late result of a replaced mod must not overwrite the state file its successor uses, nor notify.
        guard phase != .closed else { return }
        if let request = patch[ReservedStateKey.notify] {
            announce(request)
        }
        let wasEnabled = isEnabled
        var next: ModState?
        var settingsChanged = false
        for (key, value) in patch where key != ReservedStateKey.notify {
            guard state[key] != nil || manifest.settings[key] != nil || ModManifest.isValidKey(key) else { continue }
            // The switch position must stay a boolean.
            if key == ReservedStateKey.enabled, value.boolValue == nil { continue }
            let target: JSONValue? = value == .null ? JSONValue?.none : value
            // A text field committing an unchanged value must not restart the service.
            if state[key] != target {
                if next == nil {
                    next = state
                }
                next![key] = target
                if manifest.settings[key] != nil {
                    settingsChanged = true
                }
            }
            record(value, for: key)
        }
        if let next {
            state = next
            syncHiddenWidgets(for: next)
        }
        let enabledChanged = isEnabled != wasEnabled
        if settingsChanged || enabledChanged {
            if debounceSave, !enabledChanged {
                scheduleSave()
            } else {
                pendingSave?.cancel()
                pendingSave = nil
                hasPendingSave = false
                save()
            }
        } else if !debounceSave, hasPendingSave {
            flushPendingSave()
        }
        // A service restarting for its own patches would restart forever.
        if settingsChanged, !fromService {
            restartServiceSoon()
        }
        if enabledChanged {
            reconcile()
        }
    }

    /// Writes one key of `state` only if its value changes, since every write invalidates the views reading
    /// `state`. Returns whether it changed.
    @discardableResult
    func setState(_ key: String, to value: JSONValue?) -> Bool {
        guard state[key] != value else { return false }
        state[key] = value
        syncHiddenWidgets(for: state)
        return true
    }

    func computeHiddenWidgets(for state: ModState) -> Set<String> {
        guard !conditionalWidgets.isEmpty else { return [] }
        var hidden: Set<String> = []
        for widget in conditionalWidgets {
            if !(compiledExpression(widget.expression)?.evaluate(state) ?? false) {
                hidden.insert(widget.id)
            }
        }
        return hidden
    }

    private func syncHiddenWidgets(for state: ModState) {
        guard !conditionalWidgets.isEmpty else { return }
        let next = computeHiddenWidgets(for: state)
        if next != hiddenWidgets {
            hiddenWidgets = next
        }
    }

    /// Hands a `notify` request to the store, which rate-limits and delivers it.
    func announce(_ request: JSONValue) {
        guard let notification = ModNotification(request, modID: id, modName: manifest.name) else {
            // Blank text asks for nothing; a value of another shape is the mod's mistake.
            if request.stringValue == nil, request.objectValue == nil, request != .null {
                logger.notice("mod \(self.id, privacy: .public): ignored a notify value that is neither text nor an object")
            }
            return
        }
        notify(notification)
    }

    func record(_ value: JSONValue, for key: String) {
        guard let limit = historyLimits[key], let number = value.numberValue else { return }
        histories[key, default: DoubleRingBuffer(capacity: limit)].append(number)
    }

    func scheduleSave() {
        hasPendingSave = true
        pendingSave?.cancel()
        let delay = timing.settingsDebounce
        pendingSave = Task { [weak self] in
            do {
                try await Task.sleep(for: delay)
            } catch {
                return
            }
            guard let self, phase != .closed else { return }
            flushPendingSave()
        }
    }

    func flushPendingSave() {
        pendingSave?.cancel()
        pendingSave = nil
        guard hasPendingSave else { return }
        hasPendingSave = false
        save()
    }

    func save() {
        let settings = state.filter { manifest.settings[$0.key] != nil }
        do {
            try PersistedState(enabled: isEnabled, settings: settings).save(for: id, in: directories)
        } catch {
            report("Settings could not be saved: \(error.localizedDescription)", from: .user)
            logger.error("mod \(self.id, privacy: .public): settings could not be saved: \(error.localizedDescription)")
        }
    }

    func report(_ message: String, from source: ErrorSource) {
        setState(ReservedStateKey.error, to: .string(message))
        errorSource = source
    }

    /// Adds a run to `recentRuns`, dropping the oldest beyond `CommandRun.kept`.
    func recordRun(_ command: String, event: ModEvent, started: Date = Date(), duration: Duration = .zero,
                   outcome: CommandRun.Outcome, standardError: Data = Data(), outputWasPatch: Bool = false) {
        // A closed mod is no longer shown; its late results belong to nobody.
        guard phase != .closed else { return }
        runCount += 1
        let run = CommandRun(id: runCount, command: command, event: event, started: started, duration: duration, outcome: outcome,
                             standardError: standardError, outputWasPatch: outputWasPatch)
        var runs = recentRuns
        if runs.count >= CommandRun.kept {
            runs.removeFirst(runs.count - CommandRun.kept + 1)
        }
        runs.append(run)
        recentRuns = runs
    }

    /// A successful report decides what happens to the error: a patch that names `error` sets or clears
    /// it; otherwise the error goes away only if the user started this run or its own source raised it.
    /// That keeps the refresh following every command from wiping the reason a button just failed.
    func settleError(in patch: inout ModState, reportedBy source: ErrorSource) {
        if let reported = patch[ReservedStateKey.error] {
            if reported.stringValue?.isEmpty == false {
                errorSource = source
            } else {
                // Anything but a message means there is no error.
                patch[ReservedStateKey.error] = .null
                errorSource = nil
            }
        } else if errorSource != nil, source == .user || source == errorSource {
            patch[ReservedStateKey.error] = .null
            errorSource = nil
        }
    }

    func fail(_ message: String, command: String, detail: String, from source: ErrorSource) {
        report(message, from: source)
        logger.error("mod \(self.id, privacy: .public): command \(command, privacy: .public) failed: \(detail, privacy: .public)")
    }

    /// Brings the service and the refresh schedule in line with the switch, the panel and the phase.
    func reconcile() {
        updateRefreshSchedule()
        // Switch changes start and stop the service themselves and reconcile when done.
        guard manifest.lifecycle.service != nil, !isSwitching else { return }
        if wantsService {
            startServiceIfNeeded()
        } else if service != nil || pendingServiceStart != nil {
            Task { [weak self] in
                guard let self, !wantsService else { return }
                await stopService()
                if wantsService {
                    startServiceIfNeeded()
                }
            }
        }
    }
}
