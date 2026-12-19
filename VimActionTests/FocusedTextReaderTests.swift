//
//  FocusedTextReaderTests.swift
//  VimActionTests
//

import Foundation
import Testing

@testable import VimAction

/// An arbitrary read result — the value itself means nothing. This file pins **when, how often and
/// where** the read happens, not what is read (verifying real AX values is the device's job).
private let sampleText = FocusedText(
    selection: NSRange(location: 10, length: 0), characterCount: 100,
    window: "hello", windowRange: NSRange(location: 0, length: 5))

/// A fake that records the pid the reader was called with — observes the seam without real AX.
private func recordingReader(
    returning value: FocusedText? = sampleText,
    onRead: @escaping @Sendable (pid_t) -> Void
) -> FocusedTextReader {
    FocusedTextReader { processID in
        onRead(processID)
        return value
    }
}

/// The contract of the per-action lazy snapshot — **read timing, count and context** are everything.
///
/// These three axes are exactly why the decision document chose this shape: timing (lazy) because
/// the caret moves within a burst, count (once per action) because Notion's `selectedRange` takes
/// 7–16 ms even warm, and context (the posting queue) because of the invariant that callbacks and
/// main never touch AX.
struct FocusedTextSnapshotTests {
    @Test("Construction alone does not read — lazy")
    func constructionDoesNotRead() {
        nonisolated(unsafe) var reads = 0
        let snapshot = FocusedTextSnapshot(
            processID: 42, reader: recordingReader { _ in reads += 1 })

        withExtendedLifetime(snapshot) {}

        #expect(reads == 0)
    }

    @Test("The first query reads exactly once with the given pid")
    func firstQueryReadsOnceWithGivenProcessID() {
        nonisolated(unsafe) var seen: [pid_t] = []
        let snapshot = FocusedTextSnapshot(
            processID: 42, reader: recordingReader { seen.append($0) })

        #expect(snapshot.value() == sampleText)
        #expect(seen == [42])
    }

    /// Even when several consumers ask within one action (motion refinement + boundary saturation check
    /// and so on), there must be one AX round trip — one round trip in Notion is 7 ms.
    @Test("The second query returns the remembered value — one read per action")
    func repeatedQueriesReuseTheFirstRead() {
        nonisolated(unsafe) var reads = 0
        let snapshot = FocusedTextSnapshot(
            processID: 42, reader: recordingReader { _ in reads += 1 })

        #expect(snapshot.value() == sampleText)
        #expect(snapshot.value() == sampleText)
        #expect(snapshot.value() == sampleText)
        #expect(reads == 1)
    }

    /// The point is that **failure is remembered too**. Without it, in an app that times out (cap 50 ms)
    /// one action pays 50 ms times the number of queries.
    @Test("A failed read is nil, and that failure is remembered too")
    func failedReadIsMemoizedAsNil() {
        nonisolated(unsafe) var reads = 0
        let snapshot = FocusedTextSnapshot(
            processID: 42,
            reader: recordingReader(returning: nil) { _ in reads += 1 })

        #expect(snapshot.value() == nil)
        #expect(snapshot.value() == nil)
        #expect(reads == 1, "without remembering the failure, the AX round trip repeats on every query")
    }

    /// Without a pid there is nothing to read — the **same `nil`** as a failed read. Consumers have
    /// only one fallback, so there is no reason to tell them apart.
    @Test("Without a pid the reader is never called")
    func missingProcessIDSkipsTheReader() {
        nonisolated(unsafe) var reads = 0
        let snapshot = FocusedTextSnapshot(
            processID: nil, reader: recordingReader { _ in reads += 1 })

        #expect(snapshot.value() == nil)
        #expect(reads == 0)
    }

    /// **The code-side guarantee of the no-AX-on-callbacks-or-main invariant**: the read runs
    /// synchronously on the asking context and hops nowhere. The moment a hop appears, "AX only on
    /// the posting queue" quietly breaks, so it is pinned as a contract.
    ///
    /// `async` + semaphore rather than `sync`, because `sync` may run the block on the calling thread
    /// (main here), which would make "not main" impossible to confirm.
    @Test("The reader runs synchronously on the asking queue — no hop")
    func readerRunsSynchronouslyOnTheCallingQueue() {
        let key = DispatchSpecificKey<String>()
        let queue = DispatchQueue(label: "dev.pilyang.VimActionTests.posting")
        queue.setSpecific(key: key, value: "posting")

        nonisolated(unsafe) var observedQueue: String?
        nonisolated(unsafe) var observedMainThread = true
        let snapshot = FocusedTextSnapshot(
            processID: 42,
            reader: FocusedTextReader { _ in
                observedQueue = DispatchQueue.getSpecific(key: key)
                observedMainThread = Thread.isMainThread
                return sampleText
            })

        let finished = DispatchSemaphore(value: 0)
        queue.async {
            _ = snapshot.value()
            finished.signal()
        }
        #expect(finished.wait(timeout: .now() + 5) == .success)

        #expect(observedQueue == "posting", "the reader left the asking queue")
        #expect(observedMainThread == false, "AX never enters the main thread")
    }
}

/// Window computation is a pure function, so it is checked as a table — the document-bound clamp is
/// the floor PR-B's boundary saturation check stands on. The AX calls themselves (attribute queries,
/// parameterized attributes) are the device's job; what is pinned here is "what is requested".
struct FocusedTextWindowTests {
    @Test("Takes the radius on both sides of the caret, clipped at the document bounds")
    func windowIsClampedToDocumentBounds() {
        let radius = FocusedTextReader.windowRadius

        // Middle of the document — the full radius on both sides.
        #expect(
            FocusedTextReader.window(
                around: NSRange(location: 1_000, length: 0), characterCount: 5_000)
                == NSRange(location: 1_000 - radius, length: radius * 2))

        // Start of the document — the left side is clipped at 0.
        #expect(
            FocusedTextReader.window(around: NSRange(location: 0, length: 0), characterCount: 5_000)
                == NSRange(location: 0, length: radius))

        // End of the document — the right side is clipped at the document length (last-line `dgg`,
        // last-word `dw` checks).
        #expect(
            FocusedTextReader.window(
                around: NSRange(location: 5_000, length: 0), characterCount: 5_000)
                == NSRange(location: 5_000 - radius, length: radius))

        // A document shorter than the radius is taken whole.
        #expect(
            FocusedTextReader.window(around: NSRange(location: 3, length: 0), characterCount: 10)
                == NSRange(location: 0, length: 10))
    }

    /// A selection is a range, not a point — the radius must extend outward from **both ends of the
    /// selection** so the text on the Visual anchor side lands in the window too.
    @Test("A selection takes the radius outward from both ends")
    func windowSurroundsTheWholeSelection() {
        let radius = FocusedTextReader.windowRadius

        #expect(
            FocusedTextReader.window(
                around: NSRange(location: 1_000, length: 50), characterCount: 5_000)
                == NSRange(location: 1_000 - radius, length: 50 + radius * 2))
    }

    /// An empty document is an empty window and **not a failure** — a normal state, like an empty
    /// search field.
    @Test("An empty document is a zero-length window")
    func emptyDocumentYieldsEmptyWindow() {
        #expect(
            FocusedTextReader.window(around: NSRange(location: 0, length: 0), characterCount: 0)
                == NSRange(location: 0, length: 0))
    }

    /// A report that does not fit the document sides with a failed read — the contract of not
    /// splitting by error code holds here too.
    @Test("Nonsensical ranges are nil")
    func nonsensicalRangesFail() {
        #expect(
            FocusedTextReader.window(around: NSRange(location: -1, length: 0), characterCount: 10)
                == nil)
        #expect(
            FocusedTextReader.window(around: NSRange(location: 5, length: 0), characterCount: -1)
                == nil)
    }
}
