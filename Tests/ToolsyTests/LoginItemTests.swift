import Foundation
import ServiceManagement
import Testing
@testable import Toolsy

private final class FakeLoginItemService: LoginItemService {
    struct StubError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    var status: SMAppService.Status = .notRegistered
    var onRegister: () throws -> Void = {}
    var onUnregister: () throws -> Void = {}

    func register() throws {
        try onRegister()
    }

    func unregister() throws {
        try onUnregister()
    }
}

@MainActor
struct LoginItemTests {
    @Test func requiresApprovalClearsErrorWhenTogglingOn() {
        let service = FakeLoginItemService()
        service.onRegister = {
            service.status = .requiresApproval
            throw FakeLoginItemService.StubError(message: "Operation not permitted")
        }
        let item = LoginItem(canChange: true, service: service)

        // First toggle ON: transitions from .off to .needsApproval despite register() throwing.
        item.set(true)
        #expect(item.state == .needsApproval)
        #expect(item.lastError == nil)

        // Repeat toggle ON while already .needsApproval: still clears error.
        item.set(true)
        #expect(item.state == .needsApproval)
        #expect(item.lastError == nil)
    }

    @Test func genuineFailureKeepsErrorUntilRefreshSeesStateChange() {
        let service = FakeLoginItemService()
        service.status = .notRegistered
        service.onRegister = {
            throw FakeLoginItemService.StubError(message: "Registration failed")
        }
        let item = LoginItem(canChange: true, service: service)

        item.set(true)
        #expect(item.state == .off)
        #expect(item.lastError == "Registration failed")

        // Refresh while status is unchanged preserves lastError.
        item.refresh()
        #expect(item.state == .off)
        #expect(item.lastError == "Registration failed")

        // User approves / enables it in System Settings: refresh() clears lastError.
        service.status = .enabled
        item.refresh()
        #expect(item.state == .on)
        #expect(item.lastError == nil)
    }

    @Test func turningOffClearsErrorOnlyWhenOff() {
        let service = FakeLoginItemService()
        service.status = .enabled
        service.onUnregister = {
            throw FakeLoginItemService.StubError(message: "Unregister failed")
        }
        let item = LoginItem(canChange: true, service: service)
        item.refresh()
        #expect(item.state == .on)

        item.set(false)
        #expect(item.state == .on)
        #expect(item.lastError == "Unregister failed")

        service.onUnregister = {
            service.status = .notRegistered
        }
        item.set(false)
        #expect(item.state == .off)
        #expect(item.lastError == nil)
    }
}
