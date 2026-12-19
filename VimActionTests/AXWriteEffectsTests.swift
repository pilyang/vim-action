//
//  AXWriteEffectsTests.swift
//  VimActionTests
//

import Foundation
import Testing
import VimEngine

@testable import VimAction

/// Any action for the summary log — the effect point puts **only the first action** into the summary
/// and never uses it for the verdict, so which action it is does not matter to the assertions in this file.
private let anyAction = VimAction.move(.charLeft)

/// The contract of the point where the consumer behavior that `AXWriteOutcome` yields as a value becomes a real effect.
///
/// **Assert on whether/how often the report seam is called** — not on content. The summary log (os.Logger)
/// cannot be asserted on, so bucket separation is checked through `count(of:)`.
struct AXWriteEffectsTests {
    @Test("1 `.failure` → report seam called once")
    func failureReportsOnce() {
        nonisolated(unsafe) var reports: [TimeInterval] = []
        var effects = AXWriteEffects(
            bundleID: "com.apple.TextEdit", report: { reports.append($0) }, now: { 3 })

        effects.apply(.failure, action: anyAction)
        effects.logSummary()

        #expect(reports.count == 1)
        #expect(effects.count(of: .failure) == 1)
    }

    /// The time carried in the report is **the value captured on the post queue** — even if the main hop
    /// lands late, counting by that landing time is wrong (bunched landings crowd into the 1-second
    /// window and trip falsely). The clock is advanced after apply to pin that the carried value is the capture-time value.
    @Test("Report time is captured at apply (= post queue) — unchanged when the clock advances afterwards")
    func reportCarriesCaptureTime() {
        nonisolated(unsafe) var clock: TimeInterval = 5
        nonisolated(unsafe) var reports: [TimeInterval] = []
        var effects = AXWriteEffects(
            bundleID: nil, report: { reports.append($0) }, now: { clock })

        effects.apply(.failure, action: anyAction)
        clock = 99  // Equivalent to the main hop landing much later.
        effects.logSummary()

        #expect(reports == [5])
    }

    /// The execution half of default-deny: **`.failure` is the only report case**. A `CaseIterable`
    /// sweep, so new classes join here automatically — a new case cannot silently flow into reporting.
    @Test(
        "Every non-report class: report seam never called",
        arguments: AXWriteOutcome.allCases.filter { $0 != .failure })
    func nonFailureOutcomesNeverReport(outcome: AXWriteOutcome) {
        nonisolated(unsafe) var reports = 0
        var effects = AXWriteEffects(
            bundleID: "com.apple.TextEdit", report: { _ in reports += 1 }, now: { 0 })

        effects.apply(outcome, action: anyAction)
        effects.logSummary()

        #expect(reports == 0)
        #expect(effects.count(of: outcome) == 1)
    }

    /// Pins **structurally** "at most one report per causing key input" (`20260726`) — an instance's
    /// lifetime is exactly one execute, so even several failures in the same execute add only 1 to the counter.
    @Test("3 failures in one execute fold into 1 report (tally is 3)")
    func repeatedFailuresFoldIntoOneReport() {
        nonisolated(unsafe) var reports: [TimeInterval] = []
        var effects = AXWriteEffects(
            bundleID: nil, report: { reports.append($0) }, now: { 1 })

        for _ in 0..<3 { effects.apply(.failure, action: anyAction) }
        effects.logSummary()

        #expect(reports.count == 1)
        #expect(effects.count(of: .failure) == 3)
    }

    /// New execute = new instance = new report. The other side of the evidence that the folding unit is execute.
    @Test("Separate instances (= separate key inputs) report separately")
    func separateExecutesReportSeparately() {
        nonisolated(unsafe) var reports: [TimeInterval] = []
        let report: @Sendable (TimeInterval) -> Void = { reports.append($0) }

        var first = AXWriteEffects(bundleID: nil, report: report, now: { 1 })
        first.apply(.failure, action: anyAction)
        var second = AXWriteEffects(bundleID: nil, report: report, now: { 2 })
        second.apply(.failure, action: anyAction)

        #expect(reports == [1, 2])
    }

    /// The unsupported skip and the contention skip mix **neither with each other nor with other classes** —
    /// mixed, a reviewer could not tell a static property of the app (a demotion signal) from transient contention.
    @Test("The 2 skip kinds are tallied in their own buckets")
    func skipBucketsStaySeparate() {
        var effects = AXWriteEffects(bundleID: "com.apple.TextEdit", report: { _ in }, now: { 0 })

        effects.apply(.unsupportedSkip, action: anyAction)
        effects.apply(.unsupportedSkip, action: anyAction)
        effects.apply(.contentionSkip, action: anyAction)
        effects.apply(.illegalArgument, action: anyAction)
        effects.logSummary()

        #expect(effects.count(of: .unsupportedSkip) == 2)
        #expect(effects.count(of: .contentionSkip) == 1)
        #expect(effects.count(of: .illegalArgument) == 1)
        #expect(effects.count(of: .success) == 0)
        #expect(effects.count(of: .failure) == 0)
    }

    /// A read-back verification mismatch is **a dedicated bucket outside `AXWriteOutcome`** — that enum is
    /// the `AXError` classification table itself, and a verification mismatch is not an `AXError` (the write
    /// was `.success`). It does not leak into reporting either: the destructive step has not been attempted yet.
    @Test("The verification-mismatch bucket mixes neither with the classification table nor with reporting")
    func verifyMismatchStaysOutOfOutcomeTable() {
        nonisolated(unsafe) var reports = 0
        var effects = AXWriteEffects(
            bundleID: "com.apple.TextEdit", report: { _ in reports += 1 }, now: { 0 })

        effects.apply(.success, action: anyAction)
        effects.noteVerifyMismatch(action: anyAction)
        effects.noteVerifyMismatch(action: anyAction)
        effects.logSummary()

        #expect(effects.verifyMismatchCount == 2)
        #expect(reports == 0, "the write was `.success` and the destructive step was not attempted yet")
        #expect(AXWriteOutcome.allCases.allSatisfy { effects.count(of: $0) == ($0 == .success ? 1 : 0) })
    }

    /// The only evidence that the adapter actually holds the seam and builds the effect point — the
    /// session 2 driver gets its instance from this factory.
    @Test("The effect point built by the adapter's factory uses the injected report seam and clock")
    func adapterFactoryCarriesInjectedSeams() {
        nonisolated(unsafe) var reports: [TimeInterval] = []
        let adapter = KeyboardAdapter(
            reportExecutionFailure: { reports.append($0) }, now: { 7 })

        var effects = adapter.axWriteEffects(bundleID: "com.apple.TextEdit")
        effects.apply(.failure, action: anyAction)
        effects.logSummary()

        #expect(reports == [7])
    }
}

/// Effect point → `EventTapController.reportExecutionFailure(at:)` → `FailureBurstCounter` coupling.
/// This pins that the automatic cut-off machinery M2 built, which had no real caller, **got its first real
/// caller** (the adapter half of the contract `ExecutionFailureBurstTests` checks from the controller side).
@MainActor
struct AXWriteFailureReportWiringTests {
    /// Wires the effect point's report straight to the controller — in production `keyboardActionSink` plugs in
    /// a closure of the same shape and only adds one main hop inside it (the time is already captured).
    private static func effects(
        controller: EventTapController, at capturedTime: TimeInterval
    ) -> AXWriteEffects {
        AXWriteEffects(
            bundleID: "com.apple.TextEdit",
            report: { failedAt in
                MainActor.assumeIsolated { controller.reportExecutionFailure(at: failedAt) }
            },
            now: { capturedTime })
    }

    @Test("5 in 1 second by post-queue capture time → interception auto off (reuses the existing soft-off path)")
    func fiveCapturedFailuresWithinWindowTrip() throws {
        try withTemporaryDefaults { defaults in
            let controller = EventTapController(defaults: defaults)

            // 1 instance = 1 key input — the folding unit is execute, so 5 failures are 5 instances.
            for i in 0..<5 {
                var effects = Self.effects(controller: controller, at: Double(i) * 0.1)
                effects.apply(.failure, action: anyAction)
                effects.logSummary()
            }

            #expect(controller.isInterceptionEnabled == false)
            // Check existence first — `bool(forKey:)` is false even for an unset key.
            #expect(defaults.object(forKey: PreferenceKeys.interceptionEnabled) != nil)
            #expect(defaults.bool(forKey: PreferenceKeys.interceptionEnabled) == false)
        }
    }

    @Test("Failures scattered outside the window do not trip — 20 at 0.3-second intervals")
    func spreadCapturedFailuresDoNotTrip() {
        withTemporaryDefaults { defaults in
            let controller = EventTapController(defaults: defaults)

            for i in 0..<20 {
                var effects = Self.effects(controller: controller, at: Double(i) * 0.3)
                effects.apply(.failure, action: anyAction)
            }

            #expect(controller.isInterceptionEnabled)
        }
    }

    /// Folding carries through to the counter — several failures of one key input cannot fill the window alone.
    /// (The axis that crossed the threshold at once when `100j` expanded into 100 actions.)
    @Test("10 failures in one execute enter the counter as just 1")
    func foldedReportsCountOnceInCounter() {
        withTemporaryDefaults { defaults in
            let controller = EventTapController(defaults: defaults)

            var effects = Self.effects(controller: controller, at: 0)
            for _ in 0..<10 { effects.apply(.failure, action: anyAction) }

            #expect(controller.isInterceptionEnabled)
        }
    }
}
