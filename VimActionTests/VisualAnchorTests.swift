//
//  VisualAnchorTests.swift
//  VimActionTests
//

import Foundation
import Testing

@testable import VimAction

/// Base form of the state under test — a charwise session entered with `v` at offset 3 (c) in the document "ab\ncd".
private func charwiseState(
    side: VisualAnchorState.Side = .left, anchor: Int = 3, pinnedEnd: Int = 3,
    processID: pid_t = 42
) -> VisualAnchorState {
    VisualAnchorState(
        anchor: anchor, wise: .charwise, side: side, pinnedEnd: pinnedEnd,
        processID: processID, originalCaret: nil, focusLineDistance: nil)
}

struct VisualAnchorTests {
    // MARK: - Self-verification (`agrees`)

    /// `.left` (forward form `[A, F+1)`) requires the **left end** of the read selection to be the app anchor.
    @Test("Forward form passes when the left end matches pinnedEnd")
    func leftSideAgreesOnLeftEnd() {
        let state = charwiseState(side: .left, pinnedEnd: 3)
        let read = focusedText("ab\ncd", caret: 3, length: 2)  // [3, 5) — after extending forward

        #expect(state.agrees(with: read, processID: 42))
    }

    /// `.right` (backward form `[F, A+1)`) requires the **right end** of the read selection to be the app anchor.
    @Test("Backward form passes when the right end matches pinnedEnd")
    func rightSideAgreesOnRightEnd() {
        let state = charwiseState(side: .right, pinnedEnd: 4)
        let read = focusedText("ab\ncd", caret: 1, length: 3)  // [1, 4) — after extending backward

        #expect(state.agrees(with: read, processID: 42))
    }

    /// The anchor-side end is off = the screen differs from the state (mouse, app lag, ...) — discard, whatever the cause.
    @Test("A mismatch at the anchor-side end fails verification")
    func mismatchedAnchorEndFailsValidation() {
        let state = charwiseState(side: .left, pinnedEnd: 3)
        let read = focusedText("ab\ncd", caret: 1, length: 2)  // left end 1 ≠ 3

        #expect(!state.agrees(with: read, processID: 42))
    }

    /// The focus-side end is **not verified** — motion landing is known only to the app and cannot
    /// be predicted; verifying only the predictable side keeps false failures to a minimum. With the
    /// same left end, the forward form passes even with a different length.
    @Test("The focus-side end is not verified")
    func focusEndIsNotValidated() {
        let state = charwiseState(side: .left, pinnedEnd: 3)

        #expect(state.agrees(with: focusedText("ab\ncd", caret: 3, length: 1), processID: 42))
        #expect(state.agrees(with: focusedText("ab\ncd", caret: 3, length: 2), processID: 42))
    }

    @Test("A pid mismatch fails verification — including a nil pid")
    func mismatchedProcessIDFailsValidation() {
        let state = charwiseState(pinnedEnd: 3)
        let read = focusedText("ab\ncd", caret: 3, length: 1)

        #expect(!state.agrees(with: read, processID: 43))
        #expect(!state.agrees(with: read, processID: nil))
    }

    /// While a Visual session is live the selection cannot be empty (entry already takes 1 character) —
    /// an empty selection is proof the session died on screen. Discarding is right even if the caret sits on pinnedEnd.
    @Test("An empty selection (caret) fails verification")
    func emptySelectionFailsValidation() {
        let state = charwiseState(side: .left, pinnedEnd: 3)
        let read = focusedText("ab\ncd", caret: 3)  // length 0 — the left end matches

        #expect(!state.agrees(with: read, processID: 42))
    }

    // MARK: - Tracker lifetime (`validated` / `apply`)

    @Test("Passing verification keeps the state and returns it as is")
    func validationSuccessKeepsState() {
        let state = charwiseState(side: .left, pinnedEnd: 3)
        let tracker = VisualAnchorTracker(state: state)

        let validated = tracker.validated(
            against: focusedText("ab\ncd", caret: 3, length: 2), processID: 42)

        #expect(validated == state)
        #expect(tracker.current == state)
    }

    /// Failed verification = **discard immediately + nil** — from that action on it is the stateless
    /// fallback, and the next action has no state so it skips the read entirely (hasState is that cheap check).
    @Test("Failed verification discards the state immediately")
    func validationFailureDiscardsState() {
        let tracker = VisualAnchorTracker(state: charwiseState(side: .left, pinnedEnd: 3))

        let validated = tracker.validated(
            against: focusedText("ab\ncd", caret: 1, length: 2), processID: 42)

        #expect(validated == nil)
        #expect(tracker.current == nil)
        #expect(!tracker.hasState)
    }

    @Test("apply — unchanged keeps, set replaces, discard removes")
    func applyLifecycle() {
        let initial = charwiseState(side: .left, pinnedEnd: 3)
        let reanchored = charwiseState(side: .right, pinnedEnd: 4)
        let tracker = VisualAnchorTracker(state: initial)

        tracker.apply(.unchanged)
        #expect(tracker.current == initial)

        tracker.apply(.set(reanchored))
        #expect(tracker.current == reanchored)

        tracker.apply(.discard)
        #expect(tracker.current == nil)
    }

    @Test("Tracker without state — hasState false, verification returns nil")
    func emptyTrackerHasNoState() {
        let tracker = VisualAnchorTracker()

        #expect(!tracker.hasState)
        #expect(
            tracker.validated(against: focusedText("ab", caret: 0, length: 1), processID: 42)
                == nil)
    }
}
