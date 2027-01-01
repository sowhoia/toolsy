import Foundation
import Observation
import ToolsyShared

/// A check of the installed tools never scans files or contacts the network. The last
/// report belongs to this session only, so no file names are written to Toolsy's state.
@Observable @MainActor
final class ProtectionModel {
    enum Activity { case inspecting, scanning, updating, checkingMac }
    enum Engine {
        case unchecked, isolated, missing, failed, available(ClamVersion)
    }

    private(set) var engine: Engine = .unchecked
    private(set) var hasUpdater = false
    private(set) var activity: Activity?
    private(set) var stopping = false
    private(set) var report: ProtectionReport?
    private(set) var protections: [MacProtection: MacProtection.State] = [:]
    private(set) var checkedAt: Date?
    private(set) var updateMessage: String?
    private(set) var updateFailed = false
    let isSimulated: Bool

    private let home: URL
    private let findTools: @Sendable () -> ProtectionTools?
    @ObservationIgnored private var task: Task<Void, Never>?

    init(home: URL, isSimulated: Bool) {
        self.home = home
        self.isSimulated = isSimulated
        if isSimulated {
            findTools = { nil }
            engine = .isolated
        } else {
            findTools = ProtectionTools.installed
        }
    }

    /// Tests supply their own executable outside the isolated home. A debug launch with
    /// --data-root never looks for programs in that folder or on the Mac.
    init(testHome: CleanUpHome, tools: ProtectionTools?) {
        home = URL(filePath: testHome.path, directoryHint: .isDirectory)
        isSimulated = true
        findTools = { tools }
    }

    var isBusy: Bool { activity != nil }

    var canScan: Bool {
        if case .available(let version) = engine { return version.usable(at: .now) }
        return false
    }

    func cancel() {
        guard isBusy else { return }
        stopping = true
        task?.cancel()
    }

    func refresh() {
        guard !isBusy, !isIsolated else { return }
        activity = .inspecting
        task = Task {
            defer { finish() }
            _ = await inspect()
        }
    }

    var isIsolated: Bool {
        if case .isolated = engine { true } else { false }
    }

    private func inspect() async -> ProtectionTools? {
        let installed = await locate()
        guard !Task.isCancelled else { return nil }
        guard let tools = installed else {
            engine = .missing
            hasUpdater = false
            return nil
        }
        hasUpdater = tools.updater != nil
        do {
            let localVersion = try await tools.version()
            guard !Task.isCancelled else { return nil }
            guard let version = localVersion else {
                engine = .failed
                return nil
            }
            engine = .available(version)
            return tools
        } catch is CancellationError {
            return nil
        } catch {
            guard !Task.isCancelled else { return nil }
            engine = .failed
            return nil
        }
    }

    private func locate() async -> ProtectionTools? {
        await CleanUpWorker().run { [findTools] cancelled in cancelled() ? nil : findTools() }
    }

    func scan(_ scope: ScanScope, selection: [URL] = []) {
        guard !isBusy, scope != .selection || !selection.isEmpty else { return }
        guard canScan else {
            // The database may have aged out while the file picker was open.
            if case .available(let version) = engine, version.published != nil { refresh() }
            return
        }
        activity = .scanning
        let roots = scope.roots(in: home, selection: selection)
        let boundary = isSimulated ? home.path : nil
        let initial = ProtectionReport(scope: scope, selection: scope == .selection ? selection : [])
        report = initial
        task = Task {
            defer { finish() }
            guard let tools = await inspect(), canScan, !Task.isCancelled else {
                report?.stopped = Task.isCancelled
                if !Task.isCancelled { report?.errors.add(String(localized: "ClamAV or its signatures are unavailable.")) }
                report?.ended = .now
                return
            }
            let result = await ProtectionScan.run(tools, initial: initial, roots: roots, boundary: boundary) { partial in
                Task { @MainActor in
                    guard self.activity == .scanning, self.report?.started == partial.started else { return }
                    self.report = partial
                }
            }
            report = result
            if Task.isCancelled { report?.stopped = true }
        }
    }

    func scanAgain() {
        guard let report, report.ended != nil else { return }
        scan(report.scope, selection: report.selection)
    }

    func clearReport() {
        guard !isBusy else { return }
        report = nil
    }

    func update() {
        guard !isBusy, hasUpdater, !isIsolated else { return }
        activity = .updating
        updateMessage = nil
        updateFailed = false
        task = Task {
            defer { finish() }
            let installed = await locate()
            guard !Task.isCancelled else { return }
            guard let updater = installed?.updater else {
                hasUpdater = false
                updateFailed = true
                updateMessage = String(localized: "Couldn’t find freshclam alongside clamscan.")
                return
            }
            do {
                let result = try await ProtectionTools.run(updater, [], timeout: 600)
                _ = await inspect()
                try Task.checkCancellation()
                updateFailed = !result.succeeded || !canScan
                if result.timedOut {
                    updateMessage = String(localized: "The signature update timed out.")
                } else if !result.succeeded {
                    let code = Int(result.exitCode)
                    updateMessage = String(localized: "freshclam exited with code \(code). Check freshclam.conf, network access and database folder permissions.")
                } else if !canScan {
                    updateMessage = String(localized: "freshclam finished, but clamscan can’t confirm recent signatures.")
                } else {
                    updateMessage = String(localized: "freshclam checked for updates. Recent signatures are available.")
                }
            } catch is CancellationError {
                updateMessage = String(localized: "Update stopped. Refresh to check the signatures.")
                engine = .unchecked
            } catch {
                updateFailed = true
                updateMessage = String(localized: "Couldn’t start freshclam.")
            }
        }
    }

    func checkMac() {
        guard !isBusy, !isSimulated else { return }
        activity = .checkingMac
        protections = [:]
        checkedAt = nil
        task = Task {
            defer { finish() }
            for check in MacProtection.allCases {
                guard !Task.isCancelled else { return }
                do { protections[check] = try await check.check() }
                catch is CancellationError { return }
                catch { protections[check] = .unknown }
            }
            checkedAt = .now
        }
    }

    private func finish() {
        task = nil
        activity = nil
        stopping = false
    }
}
