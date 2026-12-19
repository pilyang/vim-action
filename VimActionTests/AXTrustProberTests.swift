//
//  AXTrustProberTests.swift
//  VimActionTests
//

import Foundation
import Testing
import VimActionConfig

@testable import VimAction

/// Injects an isolated `NotificationCenter` + no-op seams to avoid both the live `NSWorkspace` subscription and AX
/// contact (the same rule as `FocusedElementResolverTests`). The point is that the `schedule` default **drops** —
/// a test that only looks at trigger bookkeeping never runs the probe body by accident.
@MainActor
private func makeProber(
    collect: @escaping @Sendable (pid_t) -> AXTrustProbeSignals = { _ in AXTrustProbeSignals() },
    wake: @escaping @Sendable (pid_t) -> Void = { _ in },
    schedule: @escaping @Sendable (@escaping @Sendable () -> Void) -> Void = { _ in },
    browsers: Set<String> = []
) -> AXTrustProber {
    AXTrustProber(
        notificationCenter: NotificationCenter(), collectSignals: collect, wakeTree: wake,
        coldRetryPause: { _ in }, schedule: schedule, browserBundleIDs: browsers)
}

/// The all-layers-pass signal — the only shape of trusted.
private let trustedSignals = AXTrustProbeSignals(
    focusedElementFound: true, exposesSelectedTextRange: true, hasVisibleExtent: true,
    readsSucceeded: true, selectedTextRangeSettable: true)

/// The element proof (layer 2) failure signal — the shape that triggers wake and retries.
private let elementFailureSignals = AXTrustProbeSignals()

/// Trigger decision — a pure-function table (the same kind as the `isDisabled` gate, verified independently of the cache).
@Suite("auto probe trigger decision")
struct ProbeDecisionTests {
    struct Row: Sendable, CustomTestStringConvertible {
        var name: String
        var declared: ProfileStrategy
        var denyListed = false
        var verdict: AXTrustVerdict = .pending
        var reArmed = false
        var reProbeCount = 0
        var inFlight = false
        var overrideLogged = false
        var expected: AXTrustProber.ProbeDecision

        var testDescription: String { name }
    }

    static let table: [Row] = [
        // Explicit strategies are not probed — no verdict is consulted (folding) and there is no probe.
        Row(name: "explicit keyboard", declared: .keyboard, expected: .none),
        Row(name: "explicit keyboard + deny list", declared: .keyboard, denyListed: true, expected: .none),
        Row(name: "explicit accessibility", declared: .accessibility, expected: .none),
        // Explicit accessibility + deny list — the user's instruction wins, and only one observation is logged.
        Row(
            name: "explicit accessibility + deny list → override observation",
            declared: .accessibility, denyListed: true, expected: .logDenyListOverride),
        Row(
            name: "the override observation happens only once",
            declared: .accessibility, denyListed: true, overrideLogged: true, expected: .none),
        // Deny-listed auto — untrusted immediately without AX contact, no repeated apply.
        Row(
            name: "deny-listed auto is untrusted immediately",
            declared: .auto, denyListed: true, expected: .applyDenyListVerdict),
        Row(
            name: "the deny list verdict is not repeated",
            declared: .auto, denyListed: true, verdict: .untrusted, expected: .none),
        // The probe lifetime of auto.
        Row(name: "first dispatch while pending probes", declared: .auto, expected: .probe),
        Row(name: "no duplicate while in flight", declared: .auto, inFlight: true, expected: .none),
        Row(name: "trusted is sticky — no reconfirmation round trip", declared: .auto, verdict: .trusted, expected: .none),
        Row(
            name: "untrusted without re-arm does not re-probe",
            declared: .auto, verdict: .untrusted, expected: .none),
        Row(
            name: "re-armed untrusted re-probes",
            declared: .auto, verdict: .untrusted, reArmed: true, expected: .probe),
        Row(
            name: "re-armed but at the cap: stop",
            declared: .auto, verdict: .untrusted, reArmed: true,
            reProbeCount: AXTrustProber.reProbeAttemptCap, expected: .none),
        Row(
            name: "re-armed but in flight: no duplicate",
            declared: .auto, verdict: .untrusted, reArmed: true, inFlight: true, expected: .none),
    ]

    @Test("Decision table", arguments: table)
    func decides(row: Row) {
        let decision = AXTrustProber.probeDecision(
            declaredStrategy: row.declared, isDenyListed: row.denyListed, verdict: row.verdict,
            reArmed: row.reArmed, reProbeCount: row.reProbeCount, inFlight: row.inFlight,
            overrideLogged: row.overrideLogged)
        #expect(decision == row.expected)
    }
}

/// The synchronous orchestration of one probe — the order and count of collection, wake and bounded retries.
@Suite("Probe orchestration")
struct RunProbeTests {
    @Test("If the first collection succeeds there is neither retry nor wake")
    func succeedsFirstTry() {
        var collects = 0
        var wakes = 0
        let run = AXTrustProber.runProbe(
            processID: 1, alreadyWokeTree: false,
            collect: { _ in
                collects += 1
                return trustedSignals
            },
            wake: { _ in wakes += 1 }, retryPause: { _ in })
        #expect(collects == 1)
        #expect(wakes == 0)
        #expect(run.wokeTree == false)
        #expect(classifyAXTrustProbe(run.signals).verdict == .trusted)
    }

    @Test("An element proof failure gets one wake + extended bounded retries")
    func elementFailureWakesOnceAndRetries() {
        var collects = 0
        var wakes = 0
        let run = AXTrustProber.runProbe(
            processID: 1, alreadyWokeTree: false,
            collect: { _ in
                collects += 1
                return elementFailureSignals
            },
            wake: { _ in wakes += 1 }, retryPause: { _ in })
        #expect(collects == 1 + AXTrustProber.postWakeRetryCount, "A run that used the wake gets the extended budget")
        #expect(wakes == 1, "Wake happens once no matter how many retries")
        #expect(run.wokeTree, "The fact of waking is carried in the result and becomes once-per-pid bookkeeping")
        #expect(classifyAXTrustProbe(run.signals).failedLayer == .element)
    }

    @Test("Success during retries stops there — the path where the wake woke the tree")
    func retrySucceedsAfterWake() {
        nonisolated(unsafe) var script = [elementFailureSignals, trustedSignals]
        var wakes = 0
        let run = AXTrustProber.runProbe(
            processID: 1, alreadyWokeTree: false,
            collect: { _ in script.removeFirst() },
            wake: { _ in wakes += 1 }, retryPause: { _ in })
        #expect(script.isEmpty, "Two collections — stops at the successful retry")
        #expect(wakes == 1)
        #expect(classifyAXTrustProbe(run.signals).verdict == .trusted)
    }

    @Test("A cold read failure (element proven) also gets a wake — the half-cold shape")
    func readFailureAlsoWakes() {
        var collects = 0
        var wakes = 0
        let coldReads = AXTrustProbeSignals(
            focusedElementFound: true, exposesSelectedTextRange: true, hasVisibleExtent: true,
            readsSucceeded: false, selectedTextRangeSettable: true)
        let run = AXTrustProber.runProbe(
            processID: 1, alreadyWokeTree: false,
            collect: { _ in
                collects += 1
                return coldReads
            },
            wake: { _ in wakes += 1 }, retryPause: { _ in })
        #expect(collects == 1 + AXTrustProber.postWakeRetryCount, "A run that used the wake gets the extended budget")
        #expect(wakes == 1, "The wake triggers on cold-shaped failures in general — the half-cold of Chromium auto-disable")
        #expect(run.wokeTree)
    }

    @Test("Retry waits back off exponentially — the index rises in order")
    func retryPausesBackOff() {
        nonisolated(unsafe) var pauses: [Int] = []
        _ = AXTrustProber.runProbe(
            processID: 1, alreadyWokeTree: false,
            collect: { _ in elementFailureSignals },
            wake: { _ in }, retryPause: { pauses.append($0) })
        #expect(pauses == Array(0..<AXTrustProber.postWakeRetryCount), "the nth wait = base << n")
    }

    @Test("settable=false alone is a definite answer — no retry")
    func settableFalseDoesNotRetry() {
        var collects = 0
        let readOnly = AXTrustProbeSignals(
            focusedElementFound: true, exposesSelectedTextRange: true, hasVisibleExtent: true,
            readsSucceeded: true, selectedTextRangeSettable: false)
        let run = AXTrustProber.runProbe(
            processID: 1, alreadyWokeTree: false,
            collect: { _ in
                collects += 1
                return readOnly
            },
            wake: { _ in }, retryPause: { _ in })
        #expect(collects == 1)
        #expect(classifyAXTrustProbe(run.signals).failedLayer == .readWrite)
    }

    @Test("A hidden input (geometry fail) alone is also a definite answer — no retry or wake")
    func hiddenInputDoesNotRetryOrWake() {
        var collects = 0
        var wakes = 0
        // The shape measured in Docs: element, exposure, read and settable all pass, only the short side is 1pt.
        let hiddenInput = AXTrustProbeSignals(
            focusedElementFound: true, exposesSelectedTextRange: true, hasVisibleExtent: false,
            readsSucceeded: true, selectedTextRangeSettable: true)
        let run = AXTrustProber.runProbe(
            processID: 1, alreadyWokeTree: false,
            collect: { _ in
                collects += 1
                return hiddenInput
            },
            wake: { _ in wakes += 1 }, retryPause: { _ in })
        #expect(collects == 1)
        #expect(wakes == 0)
        #expect(classifyAXTrustProbe(run.signals).failedLayer == .geometry)
    }

    @Test("An app already woken is not woken again — the other half of once per pid, and no budget extension")
    func alreadyWokenAppIsNotWokenAgain() {
        var collects = 0
        var wakes = 0
        let run = AXTrustProber.runProbe(
            processID: 1, alreadyWokeTree: true,
            collect: { _ in
                collects += 1
                return elementFailureSignals
            },
            wake: { _ in wakes += 1 }, retryPause: { _ in })
        #expect(wakes == 0)
        #expect(run.wokeTree == false, "This run is not the one that woke it")
        #expect(collects == 1 + AXTrustProber.coldRetryCount, "The extension is only for runs that used the wake")
    }
}

/// The verdict cache — lookup, trigger bookkeeping, monotonicity, lifetime. Queue and notification wiring are for the real machine; here
/// the update entry points (`update`, `completeProbe`, `noteActivation`) are called directly
/// (the same separation as `FocusedElementResolver.update`).
@MainActor
@Suite("auto verdict cache")
struct AXTrustProberCacheTests {
    @Test("Unknown pid and nil pid are pending")
    func absentIsPending() {
        let prober = makeProber()
        #expect(prober.verdict(for: nil) == .pending)
        #expect(prober.verdict(for: 42) == .pending)
    }

    @Test("The first dispatch while pending enqueues the probe only once")
    func firstDispatchEnqueuesOnce() {
        nonisolated(unsafe) var enqueued = 0
        let prober = makeProber(schedule: { _ in enqueued += 1 })
        prober.noteReplaceDispatch(processID: 7, bundleID: "com.example", declaredStrategy: .auto)
        prober.noteReplaceDispatch(processID: 7, bundleID: "com.example", declaredStrategy: .auto)
        #expect(enqueued == 1, "Rapid dispatches while in flight do not enqueue duplicates")
        #expect(prober.verdict(for: 7) == .pending, "The verdict is carried by completion")
    }

    @Test("Without a pid or bundle id it does nothing")
    func missingIdentityDoesNothing() {
        nonisolated(unsafe) var enqueued = 0
        let prober = makeProber(schedule: { _ in enqueued += 1 })
        prober.noteReplaceDispatch(processID: nil, bundleID: "com.example", declaredStrategy: .auto)
        prober.noteReplaceDispatch(processID: 7, bundleID: nil, declaredStrategy: .auto)
        #expect(enqueued == 0)
    }

    @Test("Apps with an explicit strategy have no probe")
    func explicitStrategiesAreNotProbed() {
        nonisolated(unsafe) var enqueued = 0
        let prober = makeProber(schedule: { _ in enqueued += 1 })
        prober.noteReplaceDispatch(
            processID: 7, bundleID: "com.example", declaredStrategy: .keyboard)
        prober.noteReplaceDispatch(
            processID: 7, bundleID: "com.example", declaredStrategy: .accessibility)
        #expect(enqueued == 0)
        #expect(prober.verdict(for: 7) == .pending)
    }

    @Test("Deny-listed auto is untrusted immediately without AX contact — and not a re-arm target either")
    func denyListedAppIsImmediatelyUntrusted() {
        nonisolated(unsafe) var enqueued = 0
        let prober = makeProber(schedule: { _ in enqueued += 1 })
        prober.noteReplaceDispatch(processID: 7, bundleID: "notion.id", declaredStrategy: .auto)
        #expect(enqueued == 0, "No probe — the list verdict has no AX contact")
        #expect(prober.verdict(for: 7) == .untrusted)

        // Activation re-arm does not apply to a list fail — the list is static, so retrying is pointless.
        prober.noteActivation(processID: 7)
        prober.noteReplaceDispatch(processID: 7, bundleID: "notion.id", declaredStrategy: .auto)
        #expect(enqueued == 0)
    }

    @Test("Explicit accessibility wins over the deny list — neither probe nor verdict")
    func explicitAccessibilityBeatsDenyList() {
        nonisolated(unsafe) var enqueued = 0
        let prober = makeProber(schedule: { _ in enqueued += 1 })
        prober.noteReplaceDispatch(
            processID: 7, bundleID: "notion.id", declaredStrategy: .accessibility)
        prober.noteReplaceDispatch(
            processID: 7, bundleID: "notion.id", declaredStrategy: .accessibility)
        #expect(enqueued == 0)
        #expect(prober.verdict(for: 7) == .pending, "The verdict cache is untouched — override only leaves an observation")
    }

    @Test("Browser-class auto is the same terminal as the deny list — no AX contact, no re-arm")
    func browserAppIsImmediatelyUntrustedAndTerminal() {
        nonisolated(unsafe) var enqueued = 0
        let prober = makeProber(schedule: { _ in enqueued += 1 }, browsers: ["com.example.browser"])
        prober.noteReplaceDispatch(
            processID: 7, bundleID: "com.example.browser", declaredStrategy: .auto)
        #expect(enqueued == 0, "No probe — layer 1 has no AX contact")
        #expect(prober.verdict(for: 7) == .untrusted)

        prober.noteActivation(processID: 7)
        prober.noteReplaceDispatch(
            processID: 7, bundleID: "com.example.browser", declaredStrategy: .auto)
        #expect(enqueued == 0, "Not a re-arm target — a browser is a class, so retrying is pointless")

        // A late-landing probe result cannot overwrite the terminal either (the same guard as the deny list).
        prober.update(verdict: .trusted, failedLayer: nil, for: 7, bundleID: "com.example.browser")
        #expect(prober.verdict(for: 7) == .untrusted)
    }

    @Test("Explicit accessibility wins over the browser class too — neither probe nor verdict")
    func explicitAccessibilityBeatsBrowserClass() {
        nonisolated(unsafe) var enqueued = 0
        let prober = makeProber(schedule: { _ in enqueued += 1 }, browsers: ["com.example.browser"])
        prober.noteReplaceDispatch(
            processID: 7, bundleID: "com.example.browser", declaredStrategy: .accessibility)
        #expect(enqueued == 0)
        #expect(prober.verdict(for: 7) == .pending, "Override only leaves an observation — the user's instruction comes first")
    }

    @Test("The browser set is exactly what is injected — the default is empty (inert), so machine state does not leak in")
    func browserSetIsInjectedNotLive() {
        nonisolated(unsafe) var enqueued = 0
        let prober = makeProber(schedule: { _ in enqueued += 1 })
        // Safari is a real browser on every macOS, but it was not injected, so it is probed like an ordinary app.
        prober.noteReplaceDispatch(processID: 7, bundleID: "com.apple.Safari", declaredStrategy: .auto)
        #expect(enqueued == 1)
    }

    @Test("The LaunchServices lookup knows Safari is a browser — the minimal proof of the production set")
    func launchServicesFindsSafari() {
        // A live lookup, but read-only and unrelated to TCC. Safari is a macOS system app, so it is always registered.
        #expect(AXTrustProber.browsersViaLaunchServices().contains("com.apple.Safari"))
    }

    @Test("Completion carries the verdict and clears in-flight — trusted is sticky")
    func completionLandsVerdictAndTrustedSticks() {
        nonisolated(unsafe) var enqueued = 0
        let prober = makeProber(schedule: { _ in enqueued += 1 })
        prober.noteReplaceDispatch(processID: 7, bundleID: "com.example", declaredStrategy: .auto)
        prober.completeProbe(
            processID: 7, bundleID: "com.example", wokeTree: false, verdict: .trusted,
            failedLayer: nil, generation: prober.probeGeneration)
        #expect(prober.verdict(for: 7) == .trusted)

        prober.noteReplaceDispatch(processID: 7, bundleID: "com.example", declaredStrategy: .auto)
        prober.noteActivation(processID: 7)
        prober.noteReplaceDispatch(processID: 7, bundleID: "com.example", declaredStrategy: .auto)
        #expect(enqueued == 1, "trusted has no reconfirmation round trip — the only refutation is session 3's runtime demotion")
    }

    @Test("untrusted re-probes only after an activation re-arm, and the cap bounds the total")
    func untrustedReProbesOnlyAfterActivationUpToCap() {
        nonisolated(unsafe) var enqueued = 0
        let prober = makeProber(schedule: { _ in enqueued += 1 })
        let fail = {
            prober.completeProbe(
                processID: 7, bundleID: "com.example", wokeTree: false, verdict: .untrusted,
                failedLayer: .element, generation: prober.probeGeneration)
        }
        prober.noteReplaceDispatch(processID: 7, bundleID: "com.example", declaredStrategy: .auto)
        fail()
        #expect(enqueued == 1)

        // A dispatch without a re-arm does not re-probe.
        prober.noteReplaceDispatch(processID: 7, bundleID: "com.example", declaredStrategy: .auto)
        #expect(enqueued == 1)

        // Activation re-arm → the next dispatch re-probes. Only up to the cap.
        for attempt in 1...AXTrustProber.reProbeAttemptCap {
            prober.noteActivation(processID: 7)
            prober.noteReplaceDispatch(
                processID: 7, bundleID: "com.example", declaredStrategy: .auto)
            #expect(enqueued == 1 + attempt)
            fail()
        }
        prober.noteActivation(processID: 7)
        prober.noteReplaceDispatch(processID: 7, bundleID: "com.example", declaredStrategy: .auto)
        #expect(enqueued == 1 + AXTrustProber.reProbeAttemptCap, "Cap reached — no more re-probes")
    }

    @Test("A re-arm is consumed — one activation is one re-probe")
    func reArmIsConsumed() {
        nonisolated(unsafe) var enqueued = 0
        let prober = makeProber(schedule: { _ in enqueued += 1 })
        prober.noteReplaceDispatch(processID: 7, bundleID: "com.example", declaredStrategy: .auto)
        prober.completeProbe(
            processID: 7, bundleID: "com.example", wokeTree: false, verdict: .untrusted,
            failedLayer: .element, generation: prober.probeGeneration)
        prober.noteActivation(processID: 7)
        prober.noteReplaceDispatch(processID: 7, bundleID: "com.example", declaredStrategy: .auto)
        prober.completeProbe(
            processID: 7, bundleID: "com.example", wokeTree: false, verdict: .untrusted,
            failedLayer: .element, generation: prober.probeGeneration)
        prober.noteReplaceDispatch(processID: 7, bundleID: "com.example", declaredStrategy: .auto)
        #expect(enqueued == 2, "The same activation does not re-probe twice")
    }

    /// Monotonicity — probe results cannot pull trusted down (exactly as the no-flip-flop wording says).
    /// The demotion edge is a separate entry point for runtime evidence only, `noteAutoAXUnavailable` — the test right below
    /// is the contrast ("a probe cannot lower it, runtime evidence does").
    @Test("Probe results cannot pull trusted down")
    func probeResultNeverDemotesTrusted() {
        let prober = makeProber()
        prober.update(verdict: .trusted, failedLayer: nil, for: 7, bundleID: "com.example")
        prober.update(verdict: .untrusted, failedLayer: .element, for: 7, bundleID: "com.example")
        #expect(prober.verdict(for: 7) == .trusted)
    }

    /// The contrast to the monotonicity above — runtime evidence (the in-window threshold of auto-originated `.axUnavailable`) does
    /// lower trusted. Demotion is what folds the next key to keyboard (`effectiveStrategy`).
    @Test("Runtime evidence pulls trusted down — the in-window threshold is reached")
    func runtimeEvidenceDemotesTrusted() {
        let prober = makeProber()
        prober.update(verdict: .trusted, failedLayer: nil, for: 7, bundleID: "com.example")
        for tick in 0..<AXTrustProber.demotionThreshold {
            #expect(prober.verdict(for: 7) == .trusted, "Before the threshold the verdict stands")
            prober.noteAutoAXUnavailable(
                processID: 7, bundleID: "com.example", at: TimeInterval(tick))
        }
        #expect(prober.verdict(for: 7) == .untrusted)
        #expect(
            effectiveStrategy(.auto, verdict: prober.verdict(for: 7)) == .keyboard,
            "After demotion the fold is keyboard")
    }

    @Test("Signals scattered outside the window cannot demote — sliding window expiry")
    func demotionSignalsExpireOutsideWindow() {
        let prober = makeProber()
        prober.update(verdict: .trusted, failedLayer: nil, for: 7, bundleID: "com.example")
        // A third one a full window length after two — the first two expire and the threshold is not reached.
        prober.noteAutoAXUnavailable(processID: 7, bundleID: "com.example", at: 0)
        prober.noteAutoAXUnavailable(processID: 7, bundleID: "com.example", at: 1)
        prober.noteAutoAXUnavailable(
            processID: 7, bundleID: "com.example", at: AXTrustProber.demotionWindow + 1)
        #expect(prober.verdict(for: 7) == .trusted, "Sporadic failures, not sustained ones — no demotion")
    }

    /// An absent entry = evidence of termination reclaim or clear — a signal must not create an entry
    /// (the same defense as the absent-entry drop in `completeProbe`).
    @Test("A demotion signal with no entry is dropped — it does not create an entry")
    func demotionSignalWithoutEntryIsDropped() {
        nonisolated(unsafe) var enqueued = 0
        let prober = makeProber(schedule: { _ in enqueued += 1 })
        prober.noteAutoAXUnavailable(processID: 7, bundleID: "com.example", at: 0)
        #expect(prober.verdict(for: 7) == .pending)

        prober.noteReplaceDispatch(processID: 7, bundleID: "com.example", declaredStrategy: .auto)
        #expect(enqueued == 1, "The next dispatch is a clean first probe — the signal left no bookkeeping")
    }

    /// A signal while running as pending or untrusted is a stale hop — it touches neither the verdict nor the failing layer.
    @Test("A demotion signal for an entry that is not trusted is ignored")
    func demotionSignalOnNonTrustedIsIgnored() {
        nonisolated(unsafe) var enqueued = 0
        let prober = makeProber(schedule: { _ in enqueued += 1 })
        // Probe-failed untrusted (.element) — even if a demotion signal arrives, it must stay eligible for re-arm.
        prober.update(verdict: .untrusted, failedLayer: .element, for: 7, bundleID: "com.example")
        for tick in 0..<AXTrustProber.demotionThreshold {
            prober.noteAutoAXUnavailable(
                processID: 7, bundleID: "com.example", at: TimeInterval(tick))
        }
        #expect(prober.verdict(for: 7) == .untrusted)
        prober.noteActivation(processID: 7)
        prober.noteReplaceDispatch(processID: 7, bundleID: "com.example", declaredStrategy: .auto)
        #expect(enqueued == 1, "Had the signal changed the failing layer to .runtime, the re-arm would have been blocked")
    }

    /// "Re-promotion only by relaunching the app = re-probe" — demotion is not an activation re-arm target
    /// (a pid-lifetime terminal, like the deny list).
    @Test("A demoted app is not re-armed by activation")
    func demotedAppIsNotReArmedByActivation() {
        nonisolated(unsafe) var enqueued = 0
        let prober = makeProber(schedule: { _ in enqueued += 1 })
        prober.update(verdict: .trusted, failedLayer: nil, for: 7, bundleID: "com.example")
        for tick in 0..<AXTrustProber.demotionThreshold {
            prober.noteAutoAXUnavailable(
                processID: 7, bundleID: "com.example", at: TimeInterval(tick))
        }
        #expect(prober.verdict(for: 7) == .untrusted)

        prober.noteActivation(processID: 7)
        prober.noteReplaceDispatch(processID: 7, bundleID: "com.example", declaredStrategy: .auto)
        #expect(enqueued == 0, "Demotion is sticky for the pid lifetime — there is no re-probe path")
    }

    /// The terminality of demotion — even if a probe that was enqueued before the demotion (a mismatched pair) lands later,
    /// it cannot overwrite the demotion with an upward edge (the same axis as the deny list terminal).
    @Test("The demotion verdict is terminal — a late-landing probe result cannot overwrite it")
    func runtimeDemotionIsTerminal() {
        let prober = makeProber()
        prober.update(verdict: .trusted, failedLayer: nil, for: 7, bundleID: "com.example")
        for tick in 0..<AXTrustProber.demotionThreshold {
            prober.noteAutoAXUnavailable(
                processID: 7, bundleID: "com.example", at: TimeInterval(tick))
        }
        prober.update(verdict: .trusted, failedLayer: nil, for: 7, bundleID: "com.example")
        #expect(prober.verdict(for: 7) == .untrusted, "Re-promotion only comes from relaunching the app (a clean entry)")
    }

    /// The demotion counter shares the entry's lifetime too — after termination reclaim, a new app with the same pid starts with a clean counter.
    @Test("Termination reclaim also clears the demotion counter")
    func terminationResetsDemotionCounter() {
        let prober = makeProber()
        prober.update(verdict: .trusted, failedLayer: nil, for: 7, bundleID: "com.example")
        prober.noteAutoAXUnavailable(processID: 7, bundleID: "com.example", at: 0)
        prober.noteAutoAXUnavailable(processID: 7, bundleID: "com.example", at: 1)
        prober.noteTermination(processID: 7)

        // A new app that inherited the same pid — after trusted is re-established, a single signal must not demote it.
        prober.update(verdict: .trusted, failedLayer: nil, for: 7, bundleID: "com.other")
        prober.noteAutoAXUnavailable(processID: 7, bundleID: "com.other", at: 2)
        #expect(prober.verdict(for: 7) == .trusted, "The previous process's two signals must not carry over")
    }

    @Test("untrusted → trusted is allowed — the path where wake or re-probe succeeded")
    func untrustedCanBecomeTrusted() {
        let prober = makeProber()
        prober.update(verdict: .untrusted, failedLayer: .element, for: 7, bundleID: "com.example")
        prober.update(verdict: .trusted, failedLayer: nil, for: 7, bundleID: "com.example")
        #expect(prober.verdict(for: 7) == .trusted)
    }

    @Test("update has no pending — a probe cannot empty the verdict")
    func updateIgnoresPending() {
        let prober = makeProber()
        prober.update(verdict: .untrusted, failedLayer: .element, for: 7, bundleID: "com.example")
        prober.update(verdict: .pending, failedLayer: nil, for: 7, bundleID: "com.example")
        #expect(prober.verdict(for: 7) == .untrusted)
    }

    @Test("Config reload clear — back to pending, re-probe bookkeeping reset too")
    func clearResetsVerdictsAndBookkeeping() {
        nonisolated(unsafe) var enqueued = 0
        let prober = makeProber(schedule: { _ in enqueued += 1 })
        prober.noteReplaceDispatch(processID: 7, bundleID: "com.example", declaredStrategy: .auto)
        prober.completeProbe(
            processID: 7, bundleID: "com.example", wokeTree: false, verdict: .trusted,
            failedLayer: nil, generation: prober.probeGeneration)
        prober.clearVerdicts()
        #expect(prober.verdict(for: 7) == .pending)

        prober.noteReplaceDispatch(processID: 7, bundleID: "com.example", declaredStrategy: .auto)
        #expect(enqueued == 2, "The first dispatch after the clear is a new probe")
    }

    /// The other half of "lifetime = one run of the app" — without reclaim, the real lifetime would become "the pid value",
    /// and pid reuse would hand a stale verdict (especially trusted, which has no recovery edge) to an unrelated new app.
    @Test("App termination reclaims the entry — the next process with the same pid starts clean")
    func terminationReclaimsEntry() {
        nonisolated(unsafe) var enqueued = 0
        let prober = makeProber(schedule: { _ in enqueued += 1 })
        prober.update(verdict: .trusted, failedLayer: nil, for: 7, bundleID: "com.example")
        prober.noteTermination(processID: 7)
        #expect(prober.verdict(for: 7) == .pending)

        prober.noteReplaceDispatch(processID: 7, bundleID: "com.example", declaredStrategy: .auto)
        #expect(enqueued == 1, "The first dispatch of a reused pid is a new probe")
    }

    @Test("A completion landing after termination is dropped — the verdict of a dead pid is not revived")
    func completionAfterTerminationIsDropped() {
        let prober = makeProber(schedule: { _ in })
        prober.noteReplaceDispatch(processID: 7, bundleID: "com.example", declaredStrategy: .auto)
        prober.noteTermination(processID: 7)
        prober.completeProbe(
            processID: 7, bundleID: "com.example", wokeTree: false, verdict: .trusted,
            failedLayer: nil, generation: prober.probeGeneration)
        #expect(prober.verdict(for: 7) == .pending, "An absent entry = evidence of reclaim — the result is dropped")
    }

    /// The terminality of "immediately untrusted, no retry" — even if a probe enqueued before the verdict (a pair mismatched
    /// at the moment of an app switch) lands later, it cannot overwrite the list verdict with an upward edge.
    @Test("The deny list verdict is terminal — a late-landing probe result cannot overwrite it")
    func denyListVerdictIsTerminal() {
        let prober = makeProber()
        prober.update(verdict: .untrusted, failedLayer: .denyList, for: 7, bundleID: "notion.id")
        prober.update(verdict: .trusted, failedLayer: nil, for: 7, bundleID: "notion.id")
        #expect(prober.verdict(for: 7) == .untrusted)
    }

    @Test("A completion from the generation before the clear is dropped")
    func staleCompletionIsDropped() {
        nonisolated(unsafe) var enqueued = 0
        let prober = makeProber(schedule: { _ in enqueued += 1 })
        prober.noteReplaceDispatch(processID: 7, bundleID: "com.example", declaredStrategy: .auto)
        let stale = prober.probeGeneration
        prober.clearVerdicts()
        prober.completeProbe(
            processID: 7, bundleID: "com.example", wokeTree: false, verdict: .trusted,
            failedLayer: nil, generation: stale)
        #expect(prober.verdict(for: 7) == .pending, "A stale verdict does not contaminate the new cache")
    }

    /// The once-per-wake bookkeeping carries over to re-probes — a re-probe does not wake again an app the first probe woke.
    @Test("Wake happens once per pid — carried over to re-probes")
    func wakeHappensOncePerProcessAcrossProbes() {
        nonisolated(unsafe) var pending: [@Sendable () -> Void] = []
        nonisolated(unsafe) var wakes = 0
        let prober = makeProber(
            collect: { _ in elementFailureSignals },
            wake: { _ in wakes += 1 },
            schedule: { pending.append($0) })

        prober.noteReplaceDispatch(processID: 7, bundleID: "com.example", declaredStrategy: .auto)
        pending.removeFirst()()  // the first probe body — an element failure, so one wake
        #expect(wakes == 1)
        // The completion hop is main.async, so it never arrives inside the test — call the entry point directly to carry the inheritance.
        prober.completeProbe(
            processID: 7, bundleID: "com.example", wokeTree: true, verdict: .untrusted,
            failedLayer: .element, generation: prober.probeGeneration)

        prober.noteActivation(processID: 7)
        prober.noteReplaceDispatch(processID: 7, bundleID: "com.example", declaredStrategy: .auto)
        pending.removeFirst()()  // the re-probe body
        #expect(wakes == 1, "An app already woken is not woken again by a re-probe")
    }

    /// One pass through the queue plumbing — trigger → probe body → main hop completion actually carries the verdict.
    /// (Inline execution instead of the queue + draining the main queue — this path also covers the generation capture in the plumbing glue.)
    @Test("Through the plumbing — completion lands via the main hop")
    func probeCompletionLandsThroughPlumbing() async {
        let prober = makeProber(collect: { _ in trustedSignals }, schedule: { $0() })
        prober.noteReplaceDispatch(processID: 7, bundleID: "com.example", declaredStrategy: .auto)
        // Completion sits behind main.async — drain the main queue once to wait for it to land.
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.async { continuation.resume() }
        }
        #expect(prober.verdict(for: 7) == .trusted)
    }
}
