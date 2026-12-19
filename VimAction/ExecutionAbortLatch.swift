//
//  ExecutionAbortLatch.swift
//  VimAction
//

import os

/// Execution abort latch — the signal that cuts a burst of synthetic events off mid-post.
///
/// It solves a problem found by measurement (a 12,000-line file in TextEdit, DEBUG build): `100j`
/// took under 1 s, `999j` 1–3 s, and a count burst (then capped at `9999j`) was a multi-second,
/// unstoppable runaway that reached the beach ball. Meanwhile the kill switch fired instantly but
/// only stopped "intercepting new keys" — events already posted drained to the end, and `i`+`abc`
/// typed right after the burst were scattered between burst events before the caret arrived —
/// a document-integrity problem, not a latency one.
///
/// **It is a generation counter, not a Bool flag.** Each run gets its own generation from
/// `beginRun()` and asks between chunks "is my generation still the latest?". When a new run starts
/// or someone calls `invalidate()`, the generation goes up and **all** earlier runs are invalidated
/// at once. The point of this shape is that **there is no clear API at all** — the failure mode the
/// kill request latch (`killSwitchRequested`) carries, "forget to clear it and it silently holds
/// forever", cannot exist structurally. A Bool flag would need two clear rules (next run starts /
/// toggle on), and when a large burst is queued behind another, the first one would not be cut.
/// `DispatchWorkItem.cancel()` on the post queue was also rejected — its cancel unit is a single
/// dispatch, so it cannot cut inside a single `1000j` burst.
///
/// A lock is needed for the same reason as `TapPortBox` — one of the setters is the kill tap's
/// **dedicated thread**, so no isolation can be assumed.
nonisolated final class ExecutionAbortLatch: Sendable {
    private let generation = OSAllocatedUnfairLock(initialState: UInt64(0))

    /// Starts one run and returns its generation — every earlier run is invalidated at this point.
    ///
    /// **Call it before enqueueing on the post queue (= on the tap callback thread).** Called inside
    /// the queue, the generation goes up only after the running burst finishes, so it cuts nothing.
    func beginRun() -> UInt64 {
        generation.withLock { current in
            current += 1
            return current
        }
    }

    /// Invalidates every run in progress — kill switch, master toggle off, new user input.
    func invalidate() {
        generation.withLock { $0 += 1 }
    }

    /// Whether this run is still the latest. The adapter asks between chunks.
    func isCurrent(_ run: UInt64) -> Bool {
        generation.withLock { $0 == run }
    }
}
