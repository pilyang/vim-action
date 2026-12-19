//
//  TapWatchdogTests.swift
//  VimActionTests
//

import Testing
@testable import VimAction

/// Covers the watchdog's two CI-testable seams: the tick check (`watchdogTick` — the CGEvent
/// dependency replaced by injected closures) and applying status on main (`applyWatchdogResult`).
/// Timer scheduling and the real tap binding are unreachable because the TEST_HOST port is always
/// nil — confirmed by the on-device GREEN.
@MainActor
struct TapWatchdogTests {

    // MARK: - watchdogTick checks

    @Test("Live tap: .live without attempting to re-enable")
    func tickLiveTapSkipsEnable() {
        var enableAttempted = false
        let observation = EventTapController.watchdogTick(
            isKillRequested: { false },
            isEnabled: { true },
            enableAndVerify: {
                enableAttempted = true
                return true
            },
            isSecureInput: { false })
        #expect(observation == .live)
        #expect(!enableAttempted)
    }

    @Test("Disabled tap re-enabled successfully: .recovered")
    func tickDeadTapRecovers() {
        let observation = EventTapController.watchdogTick(
            isKillRequested: { false },
            isEnabled: { false },
            enableAndVerify: { true },
            isSecureInput: { false })
        #expect(observation == .recovered)
    }

    @Test("Disabled tap fails to re-enable: .dead")
    func tickDeadTapStaysDead() {
        let observation = EventTapController.watchdogTick(
            isKillRequested: { false },
            isEnabled: { false },
            enableAndVerify: { false },
            isSecureInput: { false })
        #expect(observation == .dead)
    }

    /// SEI does not block **enabling** the tap — it only suppresses event delivery (measured on macOS 26.5).
    /// So a disabled tap must always be revived regardless of SEI. Skipping that would
    /// refuse to recover a tap that died *for another reason* while SEI is on.
    @Test("A disabled tap is revived even under Secure Input")
    func tickRevivesEvenUnderSecureInput() {
        var enableAttempted = false
        let observation = EventTapController.watchdogTick(
            isKillRequested: { false },
            isEnabled: { false },
            enableAndVerify: {
                enableAttempted = true
                return true
            },
            isSecureInput: { true })
        #expect(observation == .recovered)
        #expect(enableAttempted)
    }

    /// SEI matters **only after** a revival fails — it is a display distinction between broken
    /// (.dead) and the protected state, not a reason to hold back re-enabling.
    @Test("Re-enable failure + Secure Input: only the label splits off as .secureInput")
    func tickFailedRevivalUnderSecureInputIsLabelled() {
        #expect(
            EventTapController.watchdogTick(
                isKillRequested: { false },
                isEnabled: { false },
                enableAndVerify: { false },
                isSecureInput: { true }) == .secureInput)
        // The same failure without SEI shows as broken — proof the distinction comes only from SEI.
        #expect(
            EventTapController.watchdogTick(
                isKillRequested: { false },
                isEnabled: { false },
                enableAndVerify: { false },
                isSecureInput: { false }) == .dead)
    }

    // MARK: - Kill switch latch (raised mid-tick)

    /// Deterministically reproduces the kill thread raising the latch **while** a tick runs — true
    /// from the nth read on. Real thread contention cannot be reproduced in CI, so the count of
    /// latch reads pins the window. Read order: ① entry → (isEnabled) → ② just before re-enabling →
    /// (enableAndVerify/isSecureInput) → ③ after observing. A live tap skips ② for 2 reads;
    /// otherwise 3 reads.
    private func latch(raisedFromRead n: Int) -> () -> Bool {
        var reads = 0
        return {
            defer { reads += 1 }
            return reads >= n
        }
    }

    /// Guard ① — if the latch is already up, the tap is **not even touched**. Returning nil is not enough:
    /// ③ would produce nil even without ①, so "isEnabled was not called" is the only evidence.
    @Test("Latch up at entry: the tap is not even read and nothing is observed")
    func latchedAtEntrySkipsTapEntirely() {
        var isEnabledCalled = false
        var enableAttempted = false
        let observation = EventTapController.watchdogTick(
            isKillRequested: latch(raisedFromRead: 0),
            isEnabled: {
                isEnabledCalled = true
                return true
            },
            enableAndVerify: {
                enableAttempted = true
                return true
            },
            isSecureInput: { false })
        #expect(observation == nil)
        #expect(!isEnabledCalled)
        #expect(!enableAttempted)
    }

    /// Guard ② — if the latch goes up after the tick starts and before re-enabling, no revival.
    /// This is the heart of the contention febd5ed sealed: the window where an in-flight tick
    /// revives the tap the kill switch just turned off.
    @Test("Latch goes up just before re-enabling: enableAndVerify not called + nothing observed")
    func latchRaisedBeforeEnableSkipsRevival() {
        var enableAttempted = false
        let observation = EventTapController.watchdogTick(
            isKillRequested: latch(raisedFromRead: 1),
            isEnabled: { false },
            enableAndVerify: {
                enableAttempted = true
                return true
            },
            isSecureInput: { false })
        #expect(observation == nil)
        #expect(!enableAttempted)
    }

    /// Guard ③ — if the latch goes up after observing, the value is discarded entirely. Letting it
    /// through would have main stamp a false status (.running/.failed/.secureInput) right after the
    /// kill switch.
    @Test("Latch goes up after observing: the observation is discarded (live, recovered and secureInput alike)")
    func latchRaisedAfterObservationDiscardsIt() {
        // .live: reads ①→③, 2 of them, so it goes up at ③.
        #expect(
            EventTapController.watchdogTick(
                isKillRequested: latch(raisedFromRead: 1),
                isEnabled: { true },
                enableAndVerify: { true },
                isSecureInput: { false }) == nil)
        // .secureInput: only reached when the revival fails, so the path is ①→②→③, 3 reads.
        #expect(
            EventTapController.watchdogTick(
                isKillRequested: latch(raisedFromRead: 2),
                isEnabled: { false },
                enableAndVerify: { false },
                isSecureInput: { true }) == nil)
        // .recovered: reads ①→②→③, 3 of them. The latch goes up after passing ② and actually reviving.
        #expect(
            EventTapController.watchdogTick(
                isKillRequested: latch(raisedFromRead: 2),
                isEnabled: { false },
                enableAndVerify: { true },
                isSecureInput: { false }) == nil)
    }

    // MARK: - applyWatchdogResult guards

    @Test("Late hop while the toggle is off: status unchanged + no crash on a nil port")
    func lateHopWhileInterceptionOffIsIgnored() {
        withTemporaryDefaults { defaults in
            let controller = EventTapController(defaults: defaults)
            controller.isInterceptionEnabled = false
            let before = controller.status

            // The off guard consumes it first — status is untouched whatever the observation.
            controller.applyWatchdogResult(.live)
            controller.applyWatchdogResult(.recovered)
            controller.applyWatchdogResult(.dead)
            controller.applyWatchdogResult(.secureInput)
            #expect(controller.status == before)
        }
    }

    @Test("Late hop with no port (before install): status unchanged")
    func lateHopWithoutPortIsIgnored() {
        withTemporaryDefaults { defaults in
            let controller = EventTapController(defaults: defaults)
            #expect(controller.status == .waitingForPermission)

            // Even with the toggle on, the nil-port guard blocks it — keeps status clean before
            // install / after removal.
            controller.applyWatchdogResult(.live)
            #expect(controller.status == .waitingForPermission)
            controller.applyWatchdogResult(.dead)
            #expect(controller.status == .waitingForPermission)
        }
    }
}
