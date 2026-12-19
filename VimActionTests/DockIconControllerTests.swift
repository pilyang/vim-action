//
//  DockIconControllerTests.swift
//  VimActionTests
//

import AppKit
import Testing

@testable import VimAction

/// A stand-in for the Settings window. The same helper also stands in for "a window other than the
/// one held", such as Sparkle's 'Checking for updates…' window — the check is identity, not a window
/// property, so the look does not matter.
/// Notifications are posted directly, so the window is never shown on screen.
@MainActor
private func makeTitledWindow() -> NSWindow {
    NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 100, height: 100),
        styleMask: [.titled, .closable], backing: .buffered, defer: false)
}

/// Injects an isolated `NotificationCenter` and a recording closure to avoid both the live window
/// notification subscription and a real `NSApp` policy change — TEST_HOST is the app process, so
/// both would hit the real thing.
@MainActor
private final class PolicyRecorder {
    var applied: [NSApplication.ActivationPolicy] = []
    var activateCount = 0
    let center = NotificationCenter()

    func makeController() -> DockIconController {
        DockIconController(
            setPolicy: { [self] in applied.append($0) },
            activate: { [self] in activateCount += 1 },
            notificationCenter: center)
    }
}

@MainActor
struct DockIconControllerTests {
    @Test("Settings window opening sets .regular, closing returns to .accessory")
    func settingsLifecycleDrivesActivationPolicy() {
        let recorder = PolicyRecorder()
        let settingsWindow = makeTitledWindow()
        let controller = recorder.makeController()

        #expect(controller.policy == .accessory)

        controller.settingsWindowDidConnect(settingsWindow)
        controller.settingsWindowDidAppear()
        #expect(controller.policy == .regular)
        #expect(recorder.applied == [.regular])
        // A Settings window opened from the menu bar appears without the app being activated — the
        // promotion must come with activate, or the window ends up behind other apps.
        #expect(recorder.activateCount == 1)

        // The only condition for demotion is "exactly the window the Settings view handed over".
        recorder.center.post(name: NSWindow.willCloseNotification, object: settingsWindow)
        #expect(controller.policy == .accessory)
        #expect(recorder.applied == [.regular, .accessory])
        // Demotion does not activate — focus has to move on to the next app.
        #expect(recorder.activateCount == 1)
    }

    /// `onAppear` comes on every reopen and can also come from a re-render when the window regains
    /// focus, and `viewDidMoveToWindow` can fire again with the same window — without idempotence
    /// the policy reset and `activate` repeat.
    @Test("Repeated requests for the same policy are ignored")
    func repeatedRequestsAreIdempotent() {
        let recorder = PolicyRecorder()
        let settingsWindow = makeTitledWindow()
        let controller = recorder.makeController()

        for _ in 0..<3 {
            controller.settingsWindowDidConnect(settingsWindow)
            controller.settingsWindowDidAppear()
        }

        #expect(controller.policy == .regular)
        #expect(recorder.applied == [.regular])
        #expect(recorder.activateCount == 1)
    }

    /// Sparkle's 'Checking for updates…' (`SUStatusController`), the update alert (`SUUpdateAlert`) or the
    /// 'Reload Config' failure panel closing while the Settings window stays open — not the held window,
    /// so the icon must not go away. `onAppear` is the only re-promotion signal, so if it went away here
    /// it would not come back for as long as the Settings window is open.
    @Test("Closing another window keeps the Dock icon")
    func closingOtherWindowKeepsDockIcon() {
        let recorder = PolicyRecorder()
        let controller = recorder.makeController()

        controller.settingsWindowDidConnect(makeTitledWindow())
        controller.settingsWindowDidAppear()
        recorder.center.post(name: NSWindow.willCloseNotification, object: makeTitledWindow())

        #expect(controller.policy == .regular)
        #expect(recorder.applied == [.regular])
    }

    /// The `Settings` scene can create a new `NSWindow` on reopen — `viewDidMoveToWindow` of the new
    /// view hierarchy hands over the new window, so closing the second window is detected too.
    @Test("Reopening hands over the new Settings window again")
    func reopenReconnectsNewSettingsWindow() {
        let recorder = PolicyRecorder()
        let first = makeTitledWindow()
        let controller = recorder.makeController()

        controller.settingsWindowDidConnect(first)
        controller.settingsWindowDidAppear()
        recorder.center.post(name: NSWindow.willCloseNotification, object: first)
        #expect(controller.policy == .accessory)

        let second = makeTitledWindow()
        controller.settingsWindowDidConnect(second)
        controller.settingsWindowDidAppear()
        #expect(controller.policy == .regular)

        recorder.center.post(name: NSWindow.willCloseNotification, object: second)
        #expect(controller.policy == .accessory)
        #expect(recorder.applied == [.regular, .accessory, .regular, .accessory])
    }

    /// The direction when no window was handed over — promote, but never demote whichever window closes.
    /// Keeping the icon is the fail-safe side (a predicate fallback would bring back the Sparkle window bug).
    @Test("Without a handed-over Settings window, no demotion")
    func missingConnectionNeverDemotes() {
        let recorder = PolicyRecorder()
        let controller = recorder.makeController()

        controller.settingsWindowDidAppear()
        #expect(controller.policy == .regular)

        recorder.center.post(name: NSWindow.willCloseNotification, object: makeTitledWindow())
        #expect(controller.policy == .regular)
        #expect(recorder.applied == [.regular])
    }

    /// If only a close notification arrives (the Settings window was never opened), the policy is untouched.
    @Test("A close notification is harmless when the Settings window was never opened")
    func closeWithoutOpenIsNoOp() {
        let recorder = PolicyRecorder()
        let controller = recorder.makeController()

        recorder.center.post(name: NSWindow.willCloseNotification, object: makeTitledWindow())

        #expect(controller.policy == .accessory)
        #expect(recorder.applied.isEmpty)
    }
}
