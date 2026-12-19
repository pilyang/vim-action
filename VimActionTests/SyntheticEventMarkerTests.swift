//
//  SyntheticEventMarkerTests.swift
//  VimActionTests
//

import Carbon.HIToolbox
import CoreGraphics
import Testing
import VimEngine
@testable import VimAction

struct ActionExecutorTests {
    @Test("Every posted event carries the marker")
    func postMarksEveryEvent() throws {
        // Real posting would inject keys into the test machine, so the post function is intercepted — what is checked
        // is "is it marked at post time".
        nonisolated(unsafe) var posted: [CGEvent] = []
        let executor = ActionExecutor { posted.append($0) }

        let events = [try keyDown(kVK_Escape), try keyDown(kVK_Space)]
        #expect(events.allSatisfy { !SyntheticEventMarker.isMarked($0) })  // precondition

        executor.post(events)

        #expect(posted.count == 2)
        #expect(posted.allSatisfy { SyntheticEventMarker.isMarked($0) })
    }

    @Test("An unmarked event is not recognized as marked")
    func unmarkedEventIsNotDetected() throws {
        let event = try keyDown(kVK_Escape)
        #expect(!SyntheticEventMarker.isMarked(event))
    }
}

/// Tap-side marker guard — marked events must pass through without translation or engine reinterpretation.
/// It is the invariant that prevents infinite loops, so it holds regardless of the toggle state.
@MainActor
struct MarkerGuardTests {
    @Test("Marked Esc: pass-through + not interpreted by the engine (stays in Insert)", arguments: [true, false])
    func markedEventBypassesEngine(interceptionEnabled: Bool) throws {
        try withTemporaryDefaults { defaults in
            let controller = EventTapController(defaults: defaults)
            controller.isInterceptionEnabled = interceptionEnabled

            let event = try keyDown(kVK_Escape)
            SyntheticEventMarker.mark(event)

            // Without the marker, Esc in Insert would have been swallowed (nil) and switched to Normal.
            #expect(controller.handleKeyDown(event) != nil)
            #expect(controller.mode == .insert)
        }
    }

    @Test("Control — the same Esc without the marker is swallowed + switches to Normal")
    func unmarkedEventStillReachesEngine() throws {
        try withTemporaryDefaults { defaults in
            let controller = EventTapController(defaults: defaults)
            let result = controller.handleKeyDown(try keyDown(kVK_Escape))
            #expect(result == nil)
            #expect(controller.mode == .normal)
        }
    }

    @Test("A marked Esc never reaches the engine — the next real key exposes any contamination")
    func markedEventDoesNotContaminateEngineState() throws {
        try withTemporaryDefaults { defaults in
            let controller = EventTapController(defaults: defaults)

            let marked = try keyDown(kVK_Escape)
            SyntheticEventMarker.mark(marked)
            _ = controller.handleKeyDown(marked)

            // `mode` is a delayed copy synced on the line after engine.handle, so if the guard slipped between those two
            // lines the contamination would be hidden. The next real key exposes the engine's internal state —
            // had the engine eaten the marked Esc, it would be in Normal and would have swallowed Space.
            #expect(controller.handleKeyDown(try keyDown(kVK_Space)) != nil)
            #expect(controller.mode == .insert)
        }
    }

    @Test("A marked event arriving in Normal does not disturb the mode")
    func markedEventDoesNotDisturbNormalMode() throws {
        try withTemporaryDefaults { defaults in
            let controller = EventTapController(defaults: defaults)
            _ = controller.handleKeyDown(try keyDown(kVK_Escape))  // enter Normal
            #expect(controller.mode == .normal)

            // Space in Normal is normally swallowed — with the marker it passes through and the mode is unchanged.
            let event = try keyDown(kVK_Space)
            SyntheticEventMarker.mark(event)
            #expect(controller.handleKeyDown(event) != nil)
            #expect(controller.mode == .normal)
        }
    }
}
