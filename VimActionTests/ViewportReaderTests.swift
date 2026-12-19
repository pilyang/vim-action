//
//  ViewportReaderTests.swift
//  VimActionTests
//

import Foundation
import Testing

@testable import VimAction

/// A fake that records the pid the reader was called with — observes the seam without real AX
/// (the same shape as `recordingReader` in `FocusedTextReaderTests`).
private func recordingReader(
    returning value: Int? = 40,
    onRead: @escaping @Sendable (pid_t) -> Void
) -> ViewportReader {
    ViewportReader { processID in
        onRead(processID)
        return value
    }
}

/// The contract of the lazy per-execute snapshot — the mirror of `FocusedTextSnapshotTests`. **Only the lifetime differs**
/// (once per execute rather than per action — the viewport height is unchanged during a burst): that difference is pinned by
/// `KeyboardAdapterViewportTests`; this covers the snapshot's own timing, count and context.
struct ViewportSnapshotTests {
    @Test("Constructing alone does not read — lazy")
    func constructionDoesNotRead() {
        nonisolated(unsafe) var reads = 0
        let snapshot = ViewportSnapshot(
            processID: 42, reader: recordingReader { _ in reads += 1 })

        withExtendedLifetime(snapshot) {}

        #expect(reads == 0)
    }

    @Test("The first question reads exactly once with the given pid")
    func firstQueryReadsOnceWithGivenProcessID() {
        nonisolated(unsafe) var seen: [pid_t] = []
        let snapshot = ViewportSnapshot(
            processID: 42, reader: recordingReader { seen.append($0) })

        #expect(snapshot.value() == 40)
        #expect(seen == [42])
    }

    @Test("The second question returns the remembered value")
    func repeatedQueriesReuseTheFirstRead() {
        nonisolated(unsafe) var reads = 0
        let snapshot = ViewportSnapshot(
            processID: 42, reader: recordingReader { _ in reads += 1 })

        #expect(snapshot.value() == 40)
        #expect(snapshot.value() == 40)
        #expect(reads == 1)
    }

    /// **Failure is remembered too** — otherwise apps that time out (50ms cap) pay the cap once per question.
    @Test("A read failure is nil and that failure is remembered")
    func failedReadIsMemoizedAsNil() {
        nonisolated(unsafe) var reads = 0
        let snapshot = ViewportSnapshot(
            processID: 42,
            reader: recordingReader(returning: nil) { _ in reads += 1 })

        #expect(snapshot.value() == nil)
        #expect(snapshot.value() == nil)
        #expect(reads == 1, "Without remembering the failure, every question repeats an AX round trip")
    }

    @Test("Without a pid the reader is not called at all")
    func missingProcessIDSkipsTheReader() {
        nonisolated(unsafe) var reads = 0
        let snapshot = ViewportSnapshot(
            processID: nil, reader: recordingReader { _ in reads += 1 })

        #expect(snapshot.value() == nil)
        #expect(reads == 0)
    }

    /// **The code-side guarantee of the no-AX-on-callback-or-main invariant** — the same contract as `FocusedTextSnapshot`.
    @Test("The reader runs synchronously on the asking queue — no hop")
    func readerRunsSynchronouslyOnTheCallingQueue() {
        let key = DispatchSpecificKey<String>()
        let queue = DispatchQueue(label: "dev.pilyang.VimActionTests.viewportPosting")
        queue.setSpecific(key: key, value: "posting")

        nonisolated(unsafe) var observedQueue: String?
        nonisolated(unsafe) var observedMainThread = true
        let snapshot = ViewportSnapshot(
            processID: 42,
            reader: ViewportReader { _ in
                observedQueue = DispatchQueue.getSpecific(key: key)
                observedMainThread = Thread.isMainThread
                return 40
            })

        let finished = DispatchSemaphore(value: 0)
        queue.async {
            _ = snapshot.value()
            finished.signal()
        }
        #expect(finished.wait(timeout: .now() + 5) == .success)

        #expect(observedQueue == "posting", "The reader left the asking queue")
        #expect(observedMainThread == false, "AX never enters the main thread")
    }
}

/// Viewport proof is a pure function, so it is verified with a table — **rejecting whole-document visibility** is this table's
/// reason to exist: Notion was measured misreporting visible as the whole document (198 lines — it cannot be
/// one screen), and with clamping alone the failure direction is "overscroll". The AX calls themselves are for the real machine.
struct ViewportProvenTests {
    @Test("A viewport-sized range passes through as is")
    func viewportScaleRangePasses() {
        #expect(
            ViewportReader.provenViewport(
                NSRange(location: 0, length: 6_372), characterCount: 27_000)
                == NSRange(location: 0, length: 6_372))
        // Scrolled down — location > 0; even if the end reaches the document end, it is a viewport unless it is the whole.
        #expect(
            ViewportReader.provenViewport(
                NSRange(location: 23_880, length: 11_940), characterCount: 35_820)
                == NSRange(location: 23_880, length: 11_940))
    }

    @Test("Whole-document visibility fails the proof — Notion misreport guard")
    func wholeDocumentVisibleFails() {
        // Exactly as measured in Notion — visible = the whole document.
        #expect(
            ViewportReader.provenViewport(
                NSRange(location: 0, length: 5_486), characterCount: 5_486) == nil)
        // A short document that really is fully visible falls on the same side — in such a document the arrows
        // saturate at the document end, so scroll precision does not matter anyway.
        #expect(
            ViewportReader.provenViewport(NSRange(location: 0, length: 27), characterCount: 27)
                == nil)
    }

    @Test("Nonsensical ranges are nil — empty, negative, outside the document")
    func nonsensicalRangesFail() {
        #expect(
            ViewportReader.provenViewport(NSRange(location: 0, length: 0), characterCount: 100)
                == nil)
        #expect(
            ViewportReader.provenViewport(NSRange(location: -1, length: 50), characterCount: 100)
                == nil)
        // A report whose range end exceeds the document length — lineForIndex cannot be asked about an index outside the document.
        #expect(
            ViewportReader.provenViewport(NSRange(location: 80, length: 50), characterCount: 100)
                == nil)
    }
}
