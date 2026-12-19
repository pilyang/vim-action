//
//  FailureBurstCounterTests.swift
//  VimActionTests
//

import Carbon.HIToolbox
import Foundation
import Testing
import VimEngine
@testable import VimAction

/// Window-boundary checks — a pure type with injected time, so nothing waits on a real clock.
struct FailureBurstCounterTests {
    @Test("Below the threshold (4 reports) does not trip")
    func belowThresholdDoesNotTrip() {
        var counter = FailureBurstCounter()
        for i in 0..<4 {
            #expect(counter.record(at: Double(i) * 0.1) == false)
        }
    }

    @Test("Trips on the 5th report inside one window")
    func thresholdInsideWindowTrips() {
        var counter = FailureBurstCounter()
        for i in 0..<4 {
            #expect(counter.record(at: Double(i) * 0.1) == false)
        }
        let tripped = counter.record(at: 0.4)
        #expect(tripped)
    }

    @Test("Reports outside the window do not accumulate — 5 reports 0.3 s apart never fire")
    func reportsSpreadBeyondWindowDoNotAccumulate() {
        var counter = FailureBurstCounter()
        // Spacing at which the window (1 s) cannot hold 4 reports — at every report the window
        // holds at most 4.
        for i in 0..<20 {
            #expect(counter.record(at: Double(i) * 0.3) == false)
        }
    }

    @Test("Window boundary: a report exactly 1 s old drops out of the window")
    func windowBoundaryDropsExpiredReports() {
        var counter = FailureBurstCounter()
        for i in 0..<4 {
            #expect(counter.record(at: Double(i) * 0.1) == false)
        }
        // The t=0.0 report leaves the window (now - t >= 1), leaving 4 inside → no trip.
        #expect(counter.record(at: 1.0) == false)
        // One more right after makes 5 inside the window → trip.
        let tripped = counter.record(at: 1.05)
        #expect(tripped)
    }

    @Test("Tripping clears the window — the same history does not trip again")
    func tripClearsWindow() {
        var counter = FailureBurstCounter()
        for i in 0..<4 { _ = counter.record(at: Double(i) * 0.1) }
        let tripped = counter.record(at: 0.4)
        #expect(tripped)
        // Right after a trip, further reports in the same window count again from 1.
        #expect(counter.record(at: 0.5) == false)
    }

    @Test("Threshold and window are configurable")
    func thresholdAndWindowAreConfigurable() {
        var counter = FailureBurstCounter(window: 10, threshold: 2)
        #expect(counter.record(at: 0) == false)
        let tripped = counter.record(at: 5)
        #expect(tripped)
    }
}

/// A trip reuses the existing soft-off path (the same spot as the off contract in `SafetyToggleTests`).
@MainActor
struct ExecutionFailureBurstTests {
    @Test("Failure burst of 5: interception turns off automatically, with the off side effects (Insert reset, pass-through)")
    func burstDisablesInterception() throws {
        try withTemporaryDefaults { defaults in
            let controller = EventTapController(defaults: defaults)
            _ = controller.handleKeyDown(try keyDown(kVK_Escape))
            #expect(controller.mode == .normal)

            for i in 0..<4 {
                controller.reportExecutionFailure(at: Double(i) * 0.1)
                #expect(controller.isInterceptionEnabled)
            }
            controller.reportExecutionFailure(at: 0.4)

            #expect(controller.isInterceptionEnabled == false)
            // Not a new off path but the didSet reuse — the engine Insert reset and persistence follow.
            #expect(controller.mode == .insert)
            // Presence check first — `bool(forKey:)` returns false for an unset key too, so without
            // it the test passes even with persistence deleted entirely.
            #expect(defaults.object(forKey: PreferenceKeys.interceptionEnabled) != nil)
            #expect(defaults.bool(forKey: PreferenceKeys.interceptionEnabled) == false)
        }
    }

    @Test("Failures spread beyond the window do not turn interception off")
    func spreadFailuresKeepInterceptionOn() {
        withTemporaryDefaults { defaults in
            let controller = EventTapController(defaults: defaults)
            for i in 0..<20 {
                controller.reportExecutionFailure(at: Double(i) * 0.3)
            }
            #expect(controller.isInterceptionEnabled)
        }
    }
}
