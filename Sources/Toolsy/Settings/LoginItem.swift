import Foundation
import os
import ServiceManagement
import ToolsyShared

/// The subset of `SMAppService` that `LoginItem` needs, injectable for tests.
protocol LoginItemService {
    var status: SMAppService.Status { get }
    func register() throws
    func unregister() throws
}

private struct MainAppLoginItemService: LoginItemService {
    var status: SMAppService.Status { SMAppService.mainApp.status }
    func register() throws { try SMAppService.mainApp.register() }
    func unregister() throws { try SMAppService.mainApp.unregister() }
}

/// Whether Toolsy starts at login, as `SMAppService.mainApp` reports it.
@Observable
final class LoginItem {
    enum State: Equatable {
        case on
        case off
        /// Registered, but the user has to allow it in System Settings → General → Login Items.
        case needsApproval
        /// macOS does not know this copy of the app (`SMAppService.Status.notFound`), e.g. a build run
        /// from where it was built rather than installed.
        case unavailable
    }

    private(set) var state: State = .off
    private(set) var lastError: String?
    /// False in scripted debug runs, which must never add a login item.
    let canChange: Bool

    @ObservationIgnored private let service: any LoginItemService
    private static let registeredOnceKey = "LoginItemRegisteredOnce"
    private static let logger = Logger(subsystem: ToolsyPaths.bundleIdentifier, category: "login-item")

    init(canChange: Bool, service: any LoginItemService = MainAppLoginItemService()) {
        self.canChange = canChange
        self.service = service
        refresh()
    }

    func refresh() {
        let newState: State = switch service.status {
        case .enabled: .on
        case .requiresApproval: .needsApproval
        case .notFound: .unavailable
        case .notRegistered: .off
        @unknown default: .off
        }
        if newState != state {
            state = newState
            lastError = nil
        }
    }

    /// The owner wants Toolsy always running, so the first launch registers it; after that the
    /// user's choice stands, including turning it off.
    func registerOnFirstLaunch() {
        let defaults = UserDefaults.standard
        guard canChange, !defaults.bool(forKey: Self.registeredOnceKey) else { return }
        // A bare executable (`swift run`) has no bundle macOS could start.
        guard Bundle.main.bundleURL.pathExtension == "app" else { return }
        do {
            try service.register()
        } catch {
            Self.logger.error("registering as a login item failed: \(error.localizedDescription, privacy: .public)")
        }
        refresh()
        // Waiting for the user's approval counts as done: registering again would not change that.
        if state == .on || state == .needsApproval {
            defaults.set(true, forKey: Self.registeredOnceKey)
        }
    }

    func set(_ on: Bool) {
        guard canChange else { return }
        var caughtError: String?
        do {
            if on { try service.register() } else { try service.unregister() }
        } catch {
            caughtError = error.localizedDescription
        }
        refresh()
        let reachedOutcome = on ? (state == .on || state == .needsApproval) : (state == .off)
        lastError = reachedOutcome ? nil : caughtError
    }

    func openSystemSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }
}
