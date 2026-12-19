//
//  KillSwitchTests.swift
//  VimActionTests
//

import Carbon.HIToolbox
import CoreGraphics
import Foundation
import Testing
@testable import VimAction

/// Verifies the CI-testable seams of the kill switch: the combo check (`isKillCombo` — keycode and flags only, no CGEvent),
/// the swallow guard (`shouldSwallow` — a swallowed combo is the firing path), and whether firing is delegated to the
/// existing soft off and folded to once per episode (`triggerKillSwitch`). Installing a real tap and binding the dedicated thread
/// are unreachable in TEST_HOST — they are confirmed in the real-machine GREEN.
struct KillSwitchComboTests {
    /// The firing combination. The combo check is true only when the modifiers equal this set "exactly".
    private static let combo: CGEventFlags = [.maskControl, .maskAlternate, .maskCommand]

    @Test("Exactly Ctrl+Opt+Cmd+Esc: fires")
    func exactComboFires() {
        #expect(KillSwitchTap.isKillCombo(keyCode: Int64(kVK_Escape), flags: Self.combo))
    }

    @Test("Extra modifiers (+Shift, +Fn): does not fire")
    func extraModifiersDoNotFire() {
        #expect(
            !KillSwitchTap.isKillCombo(
                keyCode: Int64(kVK_Escape), flags: Self.combo.union(.maskShift)))
        #expect(
            !KillSwitchTap.isKillCombo(
                keyCode: Int64(kVK_Escape), flags: Self.combo.union(.maskSecondaryFn)))
    }

    @Test("Missing modifiers (Ctrl+Cmd, none): does not fire")
    func missingModifiersDoNotFire() {
        #expect(
            !KillSwitchTap.isKillCombo(
                keyCode: Int64(kVK_Escape), flags: [.maskControl, .maskCommand]))
        #expect(!KillSwitchTap.isKillCombo(keyCode: Int64(kVK_Escape), flags: []))
    }

    @Test("The same modifiers on another key: does not fire")
    func otherKeysDoNotFire() {
        #expect(!KillSwitchTap.isKillCombo(keyCode: Int64(kVK_Space), flags: Self.combo))
        #expect(!KillSwitchTap.isKillCombo(keyCode: Int64(kVK_ANSI_A), flags: Self.combo))
        #expect(!KillSwitchTap.isKillCombo(keyCode: Int64(kVK_Return), flags: Self.combo))
    }

    /// State and auxiliary bits are not modifiers the user intended — the safeguard must not fail just because
    /// Caps Lock is on (the cost of not firing is greater than that of a misfire).
    @Test("Fires even with Caps Lock, numericPad or nonCoalesced mixed in")
    func stateBitsAreIgnored() {
        let noisy = Self.combo.union([.maskAlphaShift, .maskNumericPad, .maskNonCoalesced])
        #expect(KillSwitchTap.isKillCombo(keyCode: Int64(kVK_Escape), flags: noisy))
    }
}

@MainActor
struct KillSwitchGuardTests {
    private static let combo: CGEventFlags = [.maskControl, .maskAlternate, .maskCommand]

    @Test("Combo keyDown: swallowed (= the firing path)")
    func plainComboIsSwallowed() throws {
        #expect(KillSwitchTap.shouldSwallow(try keyDown(kVK_Escape, Self.combo)))
    }

    /// If Esc is pressed before the modifiers and held, the first keyDown falls short of the combo and everything after
    /// is autorepeat — excluding autorepeat from firing would mean "hold to fire" never works
    /// (proven on a real machine). Firing effects and logging happen only once thanks to the test-and-set in `triggerKillSwitch`.
    @Test("Autorepeat combo: swallowed and takes the firing path")
    func autorepeatComboIsSwallowed() throws {
        let event = try keyDown(kVK_Escape, Self.combo)
        event.setIntegerValueField(.keyboardEventAutorepeat, value: 1)
        #expect(KillSwitchTap.shouldSwallow(event))
    }

    /// Swallowing is for the combo only — unrelated keys and our own synthetic output must pass through.
    @Test("Not a combo, or synthetic marker: not swallowed")
    func nonComboAndMarkedAreNotSwallowed() throws {
        #expect(!KillSwitchTap.shouldSwallow(try keyDown(kVK_Escape)))
        #expect(!KillSwitchTap.shouldSwallow(try keyDown(kVK_Space, Self.combo)))
        let marked = try keyDown(kVK_Escape, Self.combo)
        SyntheticEventMarker.mark(marked)
        #expect(!KillSwitchTap.shouldSwallow(marked))
    }
}

@MainActor
struct KillSwitchTriggerTests {
    /// Whether step ② of firing is delegated to the didSet of the existing soft off — a new off path would split persistence, reset
    /// and glyph. ① (disabling the port directly) is a no-op in TEST_HOST, where the port is always nil.
    @Test("triggerKillSwitch: interception off + persisted after the main hop")
    func triggerDelegatesToSoftOff() async {
        let suiteName = "VimActionTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let controller = EventTapController(defaults: defaults)
        #expect(controller.isInterceptionEnabled)

        controller.triggerKillSwitch()
        await drainMainQueue()

        #expect(!controller.isInterceptionEnabled)
        // Existence check first — `bool(forKey:)` is false even for an unset key, so without this
        // the test passes even if persistence is removed entirely.
        #expect(defaults.object(forKey: PreferenceKeys.interceptionEnabled) != nil)
        #expect(defaults.bool(forKey: PreferenceKeys.interceptionEnabled) == false)
    }

    /// The scenario the kill switch exists for is "main is frozen" — in that state the main hop never
    /// lands. If the **persistence** of off hung on the hop alone, after a force quit and relaunch init would
    /// read on again and put the user back in the same state. So this test does not drain the hop
    /// — the @MainActor test body has no suspension, so the main.async block cannot run.
    @Test("triggerKillSwitch: persists off without waiting for the main hop")
    func triggerPersistsOffWithoutMainHop() {
        let suiteName = "VimActionTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let controller = EventTapController(defaults: defaults)
        #expect(controller.isInterceptionEnabled)

        controller.triggerKillSwitch()

        // `bool(forKey:)` returns false **even for an unset key** — whether a value was actually written
        // can only be told by the object existing (without this, code that writes nothing would pass too).
        #expect(defaults.object(forKey: PreferenceKeys.interceptionEnabled) != nil)
        #expect(defaults.bool(forKey: PreferenceKeys.interceptionEnabled) == false)
    }

    /// The latch guarantees "while the latch is up, nobody revives the tap" independently of the main hop,
    /// and its only release point is the toggle returning to on — missing the release would be a silent failure where
    /// callback and watchdog re-enabling stay held back forever after the kill switch.
    @Test("Kill request latch: raised on firing and lowered only when the toggle returns to on")
    func killSwitchLatchSetsAndClears() async {
        let suiteName = "VimActionTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let controller = EventTapController(defaults: defaults)
        #expect(!controller.isKillSwitchRequested)

        controller.triggerKillSwitch()
        // The latch does not wait for the hop — it must be raised immediately on firing to block notifications in between.
        #expect(controller.isKillSwitchRequested)
        await drainMainQueue()
        #expect(controller.isKillSwitchRequested)

        controller.isInterceptionEnabled = true
        #expect(!controller.isKillSwitchRequested)
    }

    /// The contract of the latch's **consumer** — the latch flag being up is not safe on its own. As soon as the kill thread
    /// disables the tap the OS sends `tapDisabledBy*`, and that notification arrives before the main hop of firing step ②,
    /// so the toggle guard still sees on — only the latch guard blocks the revival.
    ///
    /// Why it is verified through the return value: in TEST_HOST the port is always nil, so even with the guard removed
    /// `enableTapAndVerify` is a no-op and the status is unchanged (unobservable).
    @Test("tapDisabledBy* notification during the kill switch latch: re-enabling refused even before the main hop")
    func disableNoticeDeclinedWhileLatchedBeforeHop() async {
        let suiteName = "VimActionTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let controller = EventTapController(defaults: defaults)
        // No latch + toggle on = the normal re-enable path.
        #expect(controller.reenableAfterDisable(type: .tapDisabledByTimeout))

        controller.triggerKillSwitch()
        // Before the hop the toggle is still on — only the latch makes this guard refuse.
        #expect(controller.isInterceptionEnabled)
        #expect(!controller.reenableAfterDisable(type: .tapDisabledByTimeout))
        #expect(!controller.reenableAfterDisable(type: .tapDisabledByUserInput))

        // Still refused after the hop lands and the toggle turns off.
        await drainMainQueue()
        #expect(!controller.reenableAfterDisable(type: .tapDisabledByTimeout))

        // Returning the toggle to on lowers the latch and the normal path comes back.
        controller.isInterceptionEnabled = true
        #expect(controller.reenableAfterDisable(type: .tapDisabledByTimeout))
    }

    /// The counterpart of the autorepeat firing relaxation — fire arrives for every swallowed combo, so the once-only nature of
    /// the effects and fault log is guaranteed by the test-and-set of the kill request latch. The only episode boundary is the toggle returning to on.
    /// Only invalidating the execution abort latch comes before the dedupe, unconditionally — re-firing cuts the burst too.
    @Test("Firing happens once per episode — re-firing is a no-op, except the execution abort, which is unconditional")
    func fireIsOncePerEpisode() async {
        let suiteName = "VimActionTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let controller = EventTapController(defaults: defaults)
        #expect(controller.triggerKillSwitch(), "The first firing of an episode performs the kill")

        let run = controller.executionAbort.beginRun()
        #expect(!controller.triggerKillSwitch(), "Re-firing in the same episode (autorepeat, pressing again) is a no-op")
        #expect(!controller.executionAbort.isCurrent(run), "Even a no-op re-firing cuts the burst being posted")
        #expect(controller.isKillSwitchRequested)

        // Toggle back on = end of the episode — the next combo performs the kill again.
        await drainMainQueue()
        controller.isInterceptionEnabled = true
        #expect(controller.triggerKillSwitch())
    }

    /// Waits until blocks posted with `main.async` are drained. The main queue is FIFO, so enqueue one more
    /// behind them; once it runs, the earlier ones are done too — a deterministic wait without sleeping.
    private func drainMainQueue() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
    }
}

/// Derivation of the Settings "Kill Switch" row — a pure function, so every branch is verified directly.
struct KillSwitchStatusTextTests {
    @Test("Shows which point it was installed at")
    func installedStates() {
        #expect(killSwitchStatusText(installation: .hid, isTrusted: true) == "Active (HID)")
        #expect(
            killSwitchStatusText(installation: .session, isTrusted: true)
                == "Active (Session fallback)")
    }

    @Test("Not installed: tells waiting for permission apart from a real failure")
    func notInstalledDistinguishesPermission() {
        #expect(
            killSwitchStatusText(installation: .notInstalled, isTrusted: false)
                == "Waiting for Permission")
        #expect(killSwitchStatusText(installation: .notInstalled, isTrusted: true) == "Unavailable")
    }

    /// A tap whose enabling did not take must not look "installed" — the safeguard silently being absent
    /// is the worst failure mode, so it has its own wording, distinct from waiting for permission (`Waiting`)
    /// and creation failure (`Unavailable`).
    @Test("Enabling failed: does not look installed")
    func failedIsNotReportedAsActive() {
        let text = killSwitchStatusText(installation: .failed, isTrusted: true)
        #expect(text == "Failed (tap inactive)")
        #expect(!text.contains("Active"))
    }
}
