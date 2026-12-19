//
//  ExecutionAbortLatchTests.swift
//  VimActionTests
//

import Testing
@testable import VimAction

/// The execution abort latch contract — "an execution is valid only while it is the latest".
///
/// This shows why a generation counter is used: whoever invalidates (kill switch, toggle off,
/// new input) need not know when to release, and with no release API the failure mode of the
/// kill request latch — **a forgotten release that holds forever** — cannot happen by construction.
struct ExecutionAbortLatchTests {
    @Test("A started execution is immediately the latest")
    func newRunIsCurrent() {
        let latch = ExecutionAbortLatch()

        let run = latch.beginRun()

        #expect(latch.isCurrent(run))
    }

    /// A new execution pushes out the previous one — the user pressed the next key mid-burst.
    @Test("Starting a new execution invalidates the previous one")
    func laterRunSupersedesEarlier() {
        let latch = ExecutionAbortLatch()

        let first = latch.beginRun()
        let second = latch.beginRun()

        #expect(!latch.isCurrent(first))
        #expect(latch.isCurrent(second))
    }

    /// The path for the kill switch, toggle off, and user keys that produce no decision
    /// (passthrough/swallow) — it cuts off the running execution without starting a new one.
    @Test("invalidate cuts off the running execution without a new one")
    func invalidateStopsRunningWork() {
        let latch = ExecutionAbortLatch()
        let run = latch.beginRun()

        latch.invalidate()

        #expect(!latch.isCurrent(run))
    }

    /// Invalidation **does not accumulate** — an execution that was pushed out stays invalid
    /// however many more times it is invalidated, and an execution started after that is
    /// the latest as normal (why the latch never "locks forever" even without a release API).
    @Test("After repeated invalidation the next execution still starts normally")
    func invalidationDoesNotLatchPermanently() {
        let latch = ExecutionAbortLatch()
        let stale = latch.beginRun()

        latch.invalidate()
        latch.invalidate()
        let fresh = latch.beginRun()

        #expect(!latch.isCurrent(stale))
        #expect(latch.isCurrent(fresh))
    }
}
