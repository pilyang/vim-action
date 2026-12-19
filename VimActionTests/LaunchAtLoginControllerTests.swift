//
//  LaunchAtLoginControllerTests.swift
//  VimActionTests
//

import ServiceManagement
import Testing

@testable import VimAction

/// Replaces `SMAppService` entirely — calling the real one **actually changes this development
/// machine's login items** (TEST_HOST is the app process, so the registration target is the real
/// VimAction). The test sets status directly; register/unregister record the call and mimic the
/// resulting state transition.
@MainActor
private final class FakeAppService {
    var status: SMAppService.Status
    var registerCount = 0
    var unregisterCount = 0
    /// Error to throw — nil means success, and status follows.
    var failure: Error?

    init(status: SMAppService.Status) {
        self.status = status
    }

    func makeController() -> LaunchAtLoginController {
        LaunchAtLoginController(
            currentStatus: { [self] in status },
            register: { [self] in
                registerCount += 1
                if let failure { throw failure }
                status = .enabled
            },
            unregister: { [self] in
                unregisterCount += 1
                if let failure { throw failure }
                status = .notRegistered
            })
    }
}

private struct RegistrationFailure: Error {}

@MainActor
struct LaunchAtLoginControllerTests {
    /// Off by default, and that is the system fact "not registered", not a stored default.
    @Test("Off before registration")
    func defaultsToDisabled() {
        let service = FakeAppService(status: .notRegistered)
        let controller = service.makeController()

        controller.refresh()

        #expect(!controller.isEnabled)
        #expect(service.registerCount == 0)
    }

    /// Only `.enabled` is on — with `.requiresApproval` (the user turned it off in System Settings) or
    /// `.notFound` it does not actually launch at login, so showing on would be a lie.
    @Test(
        "Only .enabled is on",
        arguments: [
            (SMAppService.Status.enabled, true),
            (.notRegistered, false),
            (.requiresApproval, false),
            (.notFound, false),
        ])
    func onlyEnabledStatusReadsAsOn(status: SMAppService.Status, expected: Bool) {
        let service = FakeAppService(status: status)
        let controller = service.makeController()

        controller.refresh()

        #expect(controller.isEnabled == expected)
    }

    @Test("Turning on calls register once, turning off calls unregister once")
    func togglingCallsRegistrationAPIs() {
        let service = FakeAppService(status: .notRegistered)
        let controller = service.makeController()

        controller.setEnabled(true)
        #expect(controller.isEnabled)
        #expect(service.registerCount == 1)
        #expect(service.unregisterCount == 0)

        controller.setEnabled(false)
        #expect(!controller.isEnabled)
        #expect(service.unregisterCount == 1)
        #expect(service.registerCount == 1)
    }

    /// **This case is why there is no mirror** — when the user turns it off directly in System
    /// Settings > Login Items, the app gets no notification. Trusting a stored value would keep the
    /// toggle showing on.
    @Test("A change turned off in System Settings is picked up when the window opens")
    func externalDisableIsPickedUpOnRefresh() {
        let service = FakeAppService(status: .notRegistered)
        let controller = service.makeController()

        controller.setEnabled(true)
        #expect(controller.isEnabled)

        // The user turns it off in System Settings — a change that does not go through the app.
        service.status = .notRegistered
        controller.refresh()

        #expect(!controller.isEnabled)
    }

    /// On failure the re-queried status wins over the requested value — the toggle snaps back, and a
    /// reason is left so the click does not become a silent no-op.
    @Test("A registration failure reverts the toggle and leaves a reason")
    func registrationFailureRevertsToggleAndReportsReason() {
        let service = FakeAppService(status: .notRegistered)
        service.failure = RegistrationFailure()
        let controller = service.makeController()

        controller.setEnabled(true)

        #expect(service.registerCount == 1)
        #expect(!controller.isEnabled)
        #expect(controller.failureMessage != nil)
    }

    /// Reopening the window is a fresh look — the previous failure text must not linger.
    @Test("refresh clears the previous failure text")
    func refreshClearsStaleFailureMessage() {
        let service = FakeAppService(status: .notRegistered)
        service.failure = RegistrationFailure()
        let controller = service.makeController()

        controller.setEnabled(true)
        #expect(controller.failureMessage != nil)

        controller.refresh()

        #expect(controller.failureMessage == nil)
    }
}
