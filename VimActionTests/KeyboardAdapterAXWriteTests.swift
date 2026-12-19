//
//  KeyboardAdapterAXWriteTests.swift
//  VimActionTests
//

import ApplicationServices
import Carbon.HIToolbox
import CoreGraphics
import Foundation
import Testing
import VimActionConfig
import VimEngine

@testable import VimAction

/// Observation of one AX write — ignores the element and looks only at the range (the element contract belongs to `AXWriterTests`).
private struct AXCall {
    let range: NSRange
}

private func range(from value: CFTypeRef) -> NSRange? {
    guard CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
    let axValue = value as! AXValue
    guard AXValueGetType(axValue) == .cfRange else { return nil }
    var cfRange = CFRange()
    guard AXValueGetValue(axValue, .cfRange, &cfRange) else { return nil }
    return NSRange(location: cfRange.location, length: cfRange.length)
}

/// A comparable fingerprint of posted events — only checks whether two runs **produced the same keys**.
private func signature(of events: [CGEvent]) -> [String] {
    events.map {
        "\($0.type.rawValue):\($0.getIntegerValueField(.keyboardEventKeycode)):\($0.flags.rawValue)"
    }
}

/// The last written range — material for the default read-back to mimic **an app that lands immediately** (measured in TextEdit).
private final class LandedRange: @unchecked Sendable {
    var value: NSRange?
}

/// An adapter with the AX execution path turned on — **all five seams are injected.**
///
/// The element is `AXUIElementCreateApplication` (purely local construction, no IPC or TCC), and the messaging that follows is
/// intercepted entirely by the read and write seams, so it never reaches the real AX tree. With the real writer attached,
/// the tests would **write a selection range into the developer's actual document** (the same comment as in `AXWriterTests`).
///
/// The `readback` default is "exactly the written value", so tests not concerned with read-back verification never get caught in polling
/// — only the verification scenarios inject their own re-read and `now`.
private func makeAXAdapter(
    axText: FocusedText?,
    element: AXUIElement? = AXUIElementCreateApplication(99_999),
    clipboard: PasteWise? = .charwise,
    // Only tests that observe the wise memory of `.selection` edits inject their own resolver —
    // without `noteSelectionWise`, `recordSelectionEdit` returns without recording.
    pasteWise: PasteWiseResolver? = nil,
    visualAnchor: VisualAnchorTracker = VisualAnchorTracker(),
    writeError: @escaping @Sendable () -> AXError = { .success },
    readback: (@Sendable () -> NSRange?)? = nil,
    now: @escaping @Sendable () -> TimeInterval = { 0 },
    reportFailure: @escaping @Sendable (TimeInterval) -> Void = { _ in },
    onAutoAXUnavailable: @escaping @Sendable (pid_t, String?, TimeInterval) -> Void = { _, _, _ in },
    onWrite: @escaping @Sendable (AXCall) -> Void = { _ in },
    collecting posted: @escaping @Sendable (CGEvent) -> Void = { _ in }
) -> KeyboardAdapter {
    let landed = LandedRange()
    return KeyboardAdapter(
        executor: ActionExecutor(postEvent: posted),
        pasteWise: pasteWise
            ?? PasteWiseResolver(readClipboard: { clipboard }, readChangeCount: { 0 }),
        reader: FocusedTextReader { _ in nil },
        visualAnchor: visualAnchor,
        viewportReader: ViewportReader { _ in nil },
        axWindow: { _ in axText },
        axSelection: { _ in readback?() ?? landed.value },
        writer: AXWriter { _, _, value in
            let written = range(from: value) ?? NSRange(location: -1, length: -1)
            landed.value = written
            onWrite(AXCall(range: written))
            return writeError()
        },
        axElement: { _ in element },
        reportExecutionFailure: reportFailure,
        reportAutoAXUnavailable: onAutoAXUnavailable,
        now: now)
}

/// A `strategy: accessibility` profile. The other fields are defaults, so only this axis varies.
private let axProfile = ResolvedProfile(AppProfile(strategy: .accessibility))

/// `"foo.bar  baz"` — offsets: f0 o1 o2 .3 b4 a5 r6 ␣7 ␣8 b9 a10 z11, document end 12.
private let axText = focusedText("foo.bar  baz", caret: 0)

/// The pid must exist for the snapshot to call the seam (with a `nil` `processID` the read itself is skipped).
private let anyPID: pid_t = 99_999

/// **A session pinned to AX** — injects the state and path the entry sets up as is.
/// The contract is that `j`/`k` skip when `desiredColumn` is left empty, so the column is an explicit argument.
private func axSession(
    anchor: Int, wise: VisualAnchorState.Wise = .charwise,
    side: VisualAnchorState.Side = .left, pinnedEnd: Int? = nil, column: Int? = nil,
    originalCaret: Int? = nil
) -> VisualAnchorTracker {
    VisualAnchorTracker(
        state: VisualAnchorState(
            anchor: anchor, wise: wise, side: side, pinnedEnd: pinnedEnd ?? anchor,
            processID: anyPID, originalCaret: originalCaret, focusLineDistance: nil,
            desiredColumn: column),
        sessionPath: .accessibility)
}

struct KeyboardAdapterAXWriteTests {
    /// A proven motion is **one AX caret write**, and no synthetic event goes out at all.
    @Test("Under strategy: accessibility a proven motion is an AX caret write")
    func provenMotionWritesCaret() {
        nonisolated(unsafe) var calls: [AXCall] = []
        nonisolated(unsafe) var posted: [CGEvent] = []
        let adapter = makeAXAdapter(
            axText: axText, onWrite: { calls.append($0) }, collecting: { posted.append($0) })

        adapter.execute(
            [.move(.wordForward)], profile: axProfile, processID: anyPID)

        #expect(calls.map(\.range) == [NSRange(location: 3, length: 0)])
        #expect(posted.isEmpty, "The AX path produces no synthetic events")
    }

    /// **The `.empty` sentinel is keyboard** — zero behavior diff for strategy-agnostic callers (the bundled default is auto — pending before folding is keyboard too, so the zero diff holds).
    @Test("Without a strategy the write seam is never called")
    func defaultStrategyDelegates() {
        nonisolated(unsafe) var writes = 0
        nonisolated(unsafe) var posted: [CGEvent] = []
        let adapter = makeAXAdapter(
            axText: axText, onWrite: { _ in writes += 1 }, collecting: { posted.append($0) })

        adapter.execute([.move(.wordForward)], processID: anyPID)

        #expect(writes == 0, "The write seam not being called is the evidence of delegation — not a content comparison")
        #expect(!posted.isEmpty)
    }

    /// **auto is judged only by the folded value.** What execution sees is not `profile.strategy` but
    /// the effective strategy the callback folded and passed in, so an auto app before its verdict (pending) runs as keyboard,
    /// byte-identical to an app without a strategy — the basis for auto's zero behavior diff until a verdict source exists.
    @Test("auto before its verdict runs as keyboard")
    func pendingAutoDelegates() {
        nonisolated(unsafe) var writes = 0
        nonisolated(unsafe) var posted: [CGEvent] = []
        nonisolated(unsafe) var delegated: [CGEvent] = []
        let autoProfile = ResolvedProfile(AppProfile(strategy: .auto))
        let adapter = makeAXAdapter(
            axText: axText, onWrite: { _ in writes += 1 }, collecting: { posted.append($0) })
        let control = makeAXAdapter(axText: axText, collecting: { delegated.append($0) })

        adapter.execute(
            [.move(.wordForward)], profile: autoProfile,
            effectiveStrategy: effectiveStrategy(autoProfile.strategy, verdict: .pending),
            processID: anyPID)
        control.execute([.move(.wordForward)], processID: anyPID)

        #expect(writes == 0, "The write seam not being called is the evidence of delegation")
        #expect(signature(of: posted) == signature(of: delegated), "Byte-identical to an app without a strategy")
        #expect(!posted.isEmpty, "It is delegation, not a skip")
    }

    /// With a trusted verdict, the same auto profile goes to AX — evidence that folding is the only fork in the road.
    @Test("auto folded to trusted is an AX write")
    func trustedAutoWritesCaret() {
        nonisolated(unsafe) var calls: [AXCall] = []
        let autoProfile = ResolvedProfile(AppProfile(strategy: .auto))
        let adapter = makeAXAdapter(axText: axText, onWrite: { calls.append($0) })

        adapter.execute(
            [.move(.wordForward)], profile: autoProfile,
            effectiveStrategy: effectiveStrategy(autoProfile.strategy, verdict: .trusted),
            processID: anyPID)

        #expect(calls.map(\.range) == [NSRange(location: 3, length: 0)])
    }

    /// Non-text and unknown families are **demoted to keyboard for every action** — AX assignment presumes a text element.
    @Test("nonText and unresolved families do not go to AX", arguments: [ElementFamily.nonText, .unresolved])
    func nonTextFamilyDelegates(_ family: ElementFamily) {
        nonisolated(unsafe) var writes = 0
        let adapter = makeAXAdapter(axText: axText, onWrite: { _ in writes += 1 })

        adapter.execute(
            [.move(.wordForward)], family: family, profile: axProfile, processID: anyPID)

        #expect(writes == 0)
    }

    /// `j`/`k` stay delegated — assigning an offset loses the desired column.
    @Test("j and k do not go to AX", arguments: [Motion.lineUp, .lineDown])
    func verticalMotionsDelegate(_ motion: Motion) {
        nonisolated(unsafe) var writes = 0
        nonisolated(unsafe) var posted: [CGEvent] = []
        let adapter = makeAXAdapter(
            axText: axText, onWrite: { _ in writes += 1 }, collecting: { posted.append($0) })

        adapter.execute([.move(motion)], profile: axProfile, processID: anyPID)

        #expect(writes == 0)
        #expect(!posted.isEmpty, "It is delegation, not a skip")
    }

    /// If the profile overrides that motion, AX does not overwrite it — the user's instruction comes first.
    @Test("With a motion override, that sequence goes out instead of AX")
    func motionOverrideWins() {
        nonisolated(unsafe) var writes = 0
        nonisolated(unsafe) var posted: [CGEvent] = []
        let profile = ResolvedProfile(
            AppProfile(
                strategy: .accessibility,
                motions: [.wordForward: .strokes([ConfigKeyStroke(.end)])]))
        let adapter = makeAXAdapter(
            axText: axText, onWrite: { _ in writes += 1 }, collecting: { posted.append($0) })

        adapter.execute([.move(.wordForward)], profile: profile, processID: anyPID)

        #expect(writes == 0)
        #expect(
            posted.map { $0.getIntegerValueField(.keyboardEventKeycode) }
                == [Int64(kVK_End), Int64(kVK_End)])
    }

    /// A proof failure (`unproven`) is **delegation** — it happens before any write attempt, so double execution is impossible.
    @Test("An offset proof failure is keyboard delegation")
    func unprovenDelegates() {
        nonisolated(unsafe) var writes = 0
        nonisolated(unsafe) var posted: [CGEvent] = []
        // The window is only part of the document, so the line start cannot be proven.
        let truncated = FocusedText(
            selection: NSRange(location: 102, length: 0), characterCount: 999,
            window: "cdef", windowRange: NSRange(location: 100, length: 4))
        let adapter = makeAXAdapter(
            axText: truncated, onWrite: { _ in writes += 1 }, collecting: { posted.append($0) })

        adapter.execute([.move(.lineStart)], profile: axProfile, processID: anyPID)

        #expect(writes == 0)
        #expect(!posted.isEmpty, "A proof failure is delegation, not a skip")
    }

    /// Vim-invalid (`invalid`) is an **honest skip** — delegating would actually move the caret.
    @Test("Vim-invalid is a skip with neither write nor post")
    func invalidIsHonestSkip() {
        nonisolated(unsafe) var writes = 0
        nonisolated(unsafe) var posted: [CGEvent] = []
        let adapter = makeAXAdapter(
            axText: focusedText("foo.bar  baz", caret: 0), onWrite: { _ in writes += 1 },
            collecting: { posted.append($0) })

        // At the document start, `h` is a Vim no-op.
        adapter.execute([.move(.charLeft)], profile: axProfile, processID: anyPID)

        #expect(writes == 0)
        #expect(posted.isEmpty, "Delegating would send `←` and cross to the previous line")
    }

    /// In apps that do not expose the focused element (Slack and the like), **the rest of that execute is folded too** — otherwise
    /// `100j` would hold the posting queue for 100×50ms.
    @Test("Without an element or read, the rest of the execute is skipped entirely")
    func missingElementEndsExecute() {
        nonisolated(unsafe) var writes = 0
        nonisolated(unsafe) var posted: [CGEvent] = []
        let adapter = makeAXAdapter(
            axText: nil, element: nil, onWrite: { _ in writes += 1 },
            collecting: { posted.append($0) })

        adapter.execute(
            [.move(.wordForward), .move(.wordForward)], profile: axProfile, processID: anyPID)

        #expect(writes == 0)
        #expect(posted.isEmpty, "Not delegation either — a failure at the read stage is a skip")
    }

    /// **The first non-`.success` skips the rest of the execute entirely** — the point where "at most one report per
    /// key press" is guaranteed by structure.
    @Test("Actions after the first failure are not executed")
    func firstFailureEndsExecute() {
        nonisolated(unsafe) var writes = 0
        nonisolated(unsafe) var reports = 0
        let adapter = makeAXAdapter(
            axText: axText, writeError: { .failure }, reportFailure: { _ in reports += 1 },
            onWrite: { _ in writes += 1 })

        adapter.execute(
            [.move(.wordForward), .move(.wordForward), .move(.wordForward)], profile: axProfile,
            processID: anyPID)

        #expect(writes == 1, "Cut off at the first write")
        #expect(reports == 1, "Reported once as well")
    }

    /// An unsupported skip (`.attributeUnsupported`) follows the same rule but is **not reported**.
    @Test("An unsupported response cuts the rest but is not reported")
    func unsupportedEndsExecuteWithoutReport() {
        nonisolated(unsafe) var writes = 0
        nonisolated(unsafe) var reports = 0
        let adapter = makeAXAdapter(
            axText: axText, writeError: { .attributeUnsupported },
            reportFailure: { _ in reports += 1 }, onWrite: { _ in writes += 1 })

        adapter.execute(
            [.move(.wordForward), .move(.wordForward)], profile: axProfile, processID: anyPID)

        #expect(writes == 1)
        #expect(reports == 0, "Unsupported is a static property of the app, not a failure of our execution")
    }

    /// The abort latch also stands **right before a destructive write** — the AX path has no chunks, so this is the only
    /// query point.
    @Test("An aborted run produces no AX write")
    func abortedExecuteDoesNotWrite() {
        nonisolated(unsafe) var writes = 0
        let adapter = makeAXAdapter(axText: axText, onWrite: { _ in writes += 1 })

        adapter.execute(
            [.move(.wordForward)], profile: axProfile, processID: anyPID, isCurrent: { false })

        #expect(writes == 0)
    }

    /// **Order seal** — the unposted events of an earlier delegated action must go out before the synchronous AX write.
    /// Posting only queues delivery and returns, while an AX write goes synchronously into the target app's run loop, so writing
    /// with unposted events pending would reverse the on-screen order relative to the action order.
    @Test("Events of a delegated action are posted before the AX write")
    func pendingKeyboardEventsFlushBeforeWrite() {
        nonisolated(unsafe) var trace: [String] = []
        let adapter = makeAXAdapter(
            axText: axText, onWrite: { _ in trace.append("ax") },
            collecting: { _ in trace.append("post") })

        // `j` is delegated (desired column), `w` is AX — the only shape where the two mix within one execute.
        adapter.execute(
            [.move(.lineDown), .move(.wordForward)], profile: axProfile, processID: anyPID)

        #expect(trace.first == "post")
        #expect(trace.last == "ax")
    }
}

// MARK: - auto-originated `.axUnavailable` signal (PR-D2 session 3)

/// A `strategy: auto` profile — an execution auto routed to trusted also carries the folded strategy
/// `.accessibility` (exactly the snapshot shape of the callback fold).
private let autoProfile = ResolvedProfile(AppProfile(strategy: .auto))

/// Telling the source of the demotion signal — `.axUnavailable` signals **only from executions auto routed**, and
/// does not mix in either direction on the explicit accessibility or keyboard paths (decision wording
/// `20260813_auto-verdict-pid-lifetime-and-runtime-demotion.md`).
struct KeyboardAdapterAutoAXUnavailableTests {
    @Test("An auto-originated element or read failure is reported once with the pid and time")
    func autoOriginFailureReportsOnce() {
        nonisolated(unsafe) var reported: [(pid_t, String?, TimeInterval)] = []
        let adapter = makeAXAdapter(
            axText: nil, element: nil, now: { 42 },
            onAutoAXUnavailable: { reported.append(($0, $1, $2)) })

        // Even with several actions, `.axUnavailable` folds the execute, so there is at most one signal per key press.
        adapter.execute(
            [.move(.wordForward), .move(.wordForward)], profile: autoProfile,
            effectiveStrategy: .accessibility, processID: anyPID, bundleID: "com.example")

        #expect(reported.count == 1)
        #expect(reported.first?.0 == anyPID)
        #expect(reported.first?.1 == "com.example")
        #expect(reported.first?.2 == 42, "The time is captured from the posting queue's now seam")
    }

    /// Half of the no-mixing rule — the same failure under explicit accessibility is the user's instruction, so there is no verdict
    /// to demote (it mixes with auto in neither the label nor the signal).
    @Test("Element or read failures under explicit accessibility are not reported")
    func explicitAccessibilityFailureDoesNotReport() {
        nonisolated(unsafe) var reports = 0
        let adapter = makeAXAdapter(
            axText: nil, element: nil, onAutoAXUnavailable: { _, _, _ in reports += 1 })

        adapter.execute(
            [.move(.wordForward)], profile: axProfile, processID: anyPID,
            bundleID: "com.example")

        #expect(reports == 0)
    }

    /// An execution auto folded to keyboard (pending, untrusted) has no AX path at all — and no signal.
    @Test("auto's keyboard-folded executions are not reported")
    func autoFoldedToKeyboardDoesNotReport() {
        nonisolated(unsafe) var reports = 0
        nonisolated(unsafe) var posted: [CGEvent] = []
        let adapter = makeAXAdapter(
            axText: nil, element: nil, onAutoAXUnavailable: { _, _, _ in reports += 1 },
            collecting: { posted.append($0) })

        adapter.execute(
            [.move(.wordForward)], profile: autoProfile, effectiveStrategy: .keyboard,
            processID: anyPID, bundleID: "com.example")

        #expect(reports == 0)
        #expect(!posted.isEmpty, "The keyboard path produces synthetic events as usual")
    }

    @Test("Even when auto-originated, the AX success path is not reported")
    func autoOriginSuccessDoesNotReport() {
        nonisolated(unsafe) var reports = 0
        nonisolated(unsafe) var writes = 0
        let adapter = makeAXAdapter(
            axText: axText, onAutoAXUnavailable: { _, _, _ in reports += 1 },
            onWrite: { _ in writes += 1 })

        adapter.execute(
            [.move(.wordForward)], profile: autoProfile, effectiveStrategy: .accessibility,
            processID: anyPID, bundleID: "com.example")

        #expect(writes == 1, "The AX caret write went out")
        #expect(reports == 0, "Success is not a demotion signal")
    }
}

// MARK: - Hybrid edits (PR-D1b session 2)

/// `"l1\nl2\nl3"` — offsets: l0 1:1 \n2 l3 1:4 \n5 l6 3:7, document end 8.
/// The same document as `threeLines` in `FocusedTextOffsetsTests`, so both tables stand on the same model.
private let axLines = "l1\nl2\nl3"

/// (keycode, flags) keeping only keyDowns — strokes are down/up pairs, so even indices are downs.
private func downStrokes(_ events: [CGEvent]) -> [(code: Int64, flags: CGEventFlags)] {
    stride(from: 0, to: events.count, by: 2).map {
        (events[$0].getIntegerValueField(.keyboardEventKeycode), events[$0].flags)
    }
}

private let cutStroke = (code: Int64(kVK_ANSI_X), flags: CGEventFlags.maskCommand)
private let copyStroke = (code: Int64(kVK_ANSI_C), flags: CGEventFlags.maskCommand)

struct KeyboardAdapterHybridEditTests {
    /// The hybrid's prefix write range — must give **the same answer** as session 1's pure-function table.
    /// If the answers diverged, the verdict (whether to skip) and the execution (the range written) would look at different tables.
    @Test(
        "AX edits write the computed range",
        arguments: [
            (caret: 0, action: VimAction.edit(.delete, .motion(.charRight, count: 1)),
                written: NSRange(location: 0, length: 1)),  // x
            (caret: 0, action: .edit(.delete, .motion(.wordForward, count: 1)),
                written: NSRange(location: 0, length: 2)),  // dw — does not cross the newline
            (caret: 0, action: .edit(.change, .motion(.wordForward, count: 1)),
                written: NSRange(location: 0, length: 2)),  // cw → ce retarget
            (caret: 0, action: .edit(.delete, .textObject(.word(.inner))),
                written: NSRange(location: 0, length: 2)),  // diw
            (caret: 3, action: .edit(.delete, .line(count: 1)),
                written: NSRange(location: 3, length: 3)),  // dd — includes the terminator
            (caret: 6, action: .edit(.delete, .line(count: 1)),
                written: NSRange(location: 6, length: 2)),  // last-line dd — through the document end
            (caret: 3, action: .edit(.change, .line(count: 1)),
                written: NSRange(location: 3, length: 2)),  // cc — keeps the line
        ])
    func hybridWritesComputedSpan(_ fixture: (caret: Int, action: VimAction, written: NSRange)) {
        nonisolated(unsafe) var calls: [AXCall] = []
        nonisolated(unsafe) var posted: [CGEvent] = []
        let adapter = makeAXAdapter(
            axText: focusedText(axLines, caret: fixture.caret), onWrite: { calls.append($0) },
            collecting: { posted.append($0) })

        adapter.execute([fixture.action], profile: axProfile, processID: anyPID)

        #expect(calls.map(\.range) == [fixture.written])
        // The destructive step is **delegation as is** — we are not writing the text.
        #expect(downStrokes(posted).map(\.code) == [cutStroke.code])
        #expect(downStrokes(posted).allSatisfy { $0.flags == cutStroke.flags })
    }

    /// yank appends a **posted `←`** after the operator — it was measured that an AX caret write always beats the post,
    /// resulting in an empty copy (`20260809_ax-writes-position-delegates-commands.md`).
    /// It is one group, so nothing can cut in between.
    @Test("The yank collapse is a ← in the same posted stream")
    func yankCollapseStaysPosted() {
        nonisolated(unsafe) var calls: [AXCall] = []
        nonisolated(unsafe) var posted: [CGEvent] = []
        let adapter = makeAXAdapter(
            axText: focusedText(axLines, caret: 3), onWrite: { calls.append($0) },
            collecting: { posted.append($0) })

        adapter.execute([.edit(.yank, .line(count: 1))], profile: axProfile, processID: anyPID)

        #expect(calls.map(\.range) == [NSRange(location: 3, length: 3)])
        #expect(downStrokes(posted).map(\.code) == [copyStroke.code, Int64(kVK_LeftArrow)])
    }

    /// **The `.empty` sentinel is keyboard** — edits from strategy-agnostic callers have zero behavior diff.
    /// The write seam not being called is the evidence of delegation (not a content comparison — a same-byte regression would not be caught).
    @Test("Without a strategy, edits do not call the write seam either")
    func defaultStrategyDelegatesEdit() {
        nonisolated(unsafe) var writes = 0
        nonisolated(unsafe) var posted: [CGEvent] = []
        let adapter = makeAXAdapter(
            axText: focusedText(axLines, caret: 3), onWrite: { _ in writes += 1 },
            collecting: { posted.append($0) })

        adapter.execute([.edit(.delete, .line(count: 1))], processID: anyPID)

        #expect(writes == 0)
        #expect(!posted.isEmpty)
    }

    /// For non-text and unknown families, edits are stopped at the filtering gate — neither AX nor delegation.
    @Test("Edits in nonText and unresolved families do not go to AX", arguments: [ElementFamily.nonText, .unresolved])
    func nonTextFamilyDoesNotWriteEdits(_ family: ElementFamily) {
        nonisolated(unsafe) var writes = 0
        nonisolated(unsafe) var posted: [CGEvent] = []
        let adapter = makeAXAdapter(
            axText: focusedText(axLines, caret: 3), onWrite: { _ in writes += 1 },
            collecting: { posted.append($0) })

        adapter.execute(
            [.edit(.delete, .line(count: 1))], family: family, profile: axProfile,
            processID: anyPID)

        #expect(writes == 0)
        #expect(posted.isEmpty, "The filtering gate comes first")
    }

    /// An override of **the motion the range names** beats AX — the user's instruction comes first.
    @Test("A word_forward override for dw falls through to delegation")
    func namedMotionOverrideDelegatesEdit() {
        nonisolated(unsafe) var writes = 0
        nonisolated(unsafe) var posted: [CGEvent] = []
        let profile = ResolvedProfile(
            AppProfile(
                strategy: .accessibility,
                motions: [.wordForward: .strokes([ConfigKeyStroke(.end)])]))
        let adapter = makeAXAdapter(
            axText: focusedText(axLines, caret: 0), onWrite: { _ in writes += 1 },
            collecting: { posted.append($0) })

        adapter.execute(
            [.edit(.delete, .motion(.wordForward, count: 1))], profile: profile, processID: anyPID)

        #expect(writes == 0)
        #expect(downStrokes(posted).map(\.code) == [Int64(kVK_End), cutStroke.code])
    }

    /// An override of **a motion the range does not name** does not block AX — the `line_start` that `dd` uses
    /// internally is not an instruction on "how to do `dd` in this app".
    @Test("dd goes to AX even with a line_start override")
    func unnamedMotionOverrideStillUsesAX() {
        nonisolated(unsafe) var calls: [AXCall] = []
        let profile = ResolvedProfile(
            AppProfile(
                strategy: .accessibility,
                motions: [.lineStart: .strokes([ConfigKeyStroke(.home)])]))
        let adapter = makeAXAdapter(
            axText: focusedText(axLines, caret: 3), onWrite: { calls.append($0) })

        adapter.execute([.edit(.delete, .line(count: 1))], profile: profile, processID: anyPID)

        #expect(calls.map(\.range) == [NSRange(location: 3, length: 3)])
    }

    /// Vim-invalid is an **honest skip** — delegating would actually delete a different line.
    @Test(
        "When the range is Vim-invalid there is neither write nor post",
        arguments: [
            (caret: 0, range: VimAction.TextRange.linewiseMotion(.lineUp, count: 1)),  // dk on the first line
            (caret: 6, range: .linewiseMotion(.lineDown, count: 1)),  // dj on the last line
        ])
    func invalidSpanIsHonestSkip(_ fixture: (caret: Int, range: VimAction.TextRange)) {
        nonisolated(unsafe) var writes = 0
        nonisolated(unsafe) var posted: [CGEvent] = []
        let adapter = makeAXAdapter(
            axText: focusedText(axLines, caret: fixture.caret), onWrite: { _ in writes += 1 },
            collecting: { posted.append($0) })

        adapter.execute([.edit(.delete, fixture.range)], profile: axProfile, processID: anyPID)

        #expect(writes == 0)
        #expect(posted.isEmpty)
    }

    /// A proof failure (`.selection`, `aw`) is **delegation**, and its sequence must be byte-identical to the keyboard path
    /// — compared against the output of the real keyboard adapter (not hard-coded constants).
    @Test(
        "An unproven fall-through is byte-identical to the current keyboard sequence",
        arguments: [
            VimAction.edit(.delete, .selection), .edit(.yank, .selection),
            .edit(.delete, .textObject(.word(.around))),
        ])
    func unprovenDelegationMatchesKeyboard(_ action: VimAction) {
        nonisolated(unsafe) var writes = 0
        nonisolated(unsafe) var hybrid: [CGEvent] = []
        nonisolated(unsafe) var keyboard: [CGEvent] = []
        let text = focusedText(axLines, caret: 3)
        let axAdapter = makeAXAdapter(
            axText: text, onWrite: { _ in writes += 1 }, collecting: { hybrid.append($0) })
        // An adapter fed the same read on the keyboard path — only the strategy differs.
        let keyboardAdapter = KeyboardAdapter(
            executor: ActionExecutor(postEvent: { keyboard.append($0) }),
            pasteWise: PasteWiseResolver(readClipboard: { .charwise }, readChangeCount: { 0 }),
            reader: FocusedTextReader { _ in text },
            viewportReader: ViewportReader { _ in nil })

        axAdapter.execute([action], profile: axProfile, processID: anyPID)
        keyboardAdapter.execute([action], processID: anyPID)

        #expect(writes == 0, "Before any write attempt, so double execution is impossible")
        #expect(downStrokes(hybrid).map(\.code) == downStrokes(keyboard).map(\.code))
        #expect(downStrokes(hybrid).map(\.flags) == downStrokes(keyboard).map(\.flags))
    }

    /// Element or read failures are **a different axis** from `unproven` — a skip, not delegation, and the rest is folded too.
    @Test("Without an element, edits fold the rest of the execute too")
    func missingElementEndsEditExecute() {
        nonisolated(unsafe) var writes = 0
        nonisolated(unsafe) var posted: [CGEvent] = []
        let adapter = makeAXAdapter(
            axText: nil, element: nil, onWrite: { _ in writes += 1 },
            collecting: { posted.append($0) })

        adapter.execute(
            [.edit(.delete, .line(count: 1)), .edit(.delete, .line(count: 1))], profile: axProfile,
            processID: anyPID)

        #expect(writes == 0)
        #expect(posted.isEmpty)
    }

    // MARK: Read-back verification

    /// In apps where a write's `.success` does not mean it was applied (Notion, measured ~10ms async), the destructive step goes out
    /// **once it converges** — with a single immediate read design, this would always have been a spurious skip.
    @Test("Posted once it converges, even after two stale values")
    func readbackConverges() {
        nonisolated(unsafe) var reads = 0
        nonisolated(unsafe) var posted: [CGEvent] = []
        let adapter = makeAXAdapter(
            axText: focusedText(axLines, caret: 3),
            readback: {
                reads += 1
                // The first two are the selection (caret) from **before** the write.
                return reads <= 2
                    ? NSRange(location: 3, length: 0) : NSRange(location: 3, length: 3)
            },
            collecting: { posted.append($0) })

        adapter.execute([.edit(.delete, .line(count: 1))], profile: axProfile, processID: anyPID)

        #expect(reads == 3)
        #expect(downStrokes(posted).map(\.code) == [cutStroke.code])
    }

    /// Reaching the cap (40ms) = verification failure → **no-op + abort the rest of the execute**. It is not reported
    /// (the write was `.success`, and the destruction was not attempted yet).
    @Test("If it is still off at the cap, the destructive step does not go out and the rest is folded")
    func readbackTimeoutSkipsAndEndsExecute() {
        nonisolated(unsafe) var writes = 0
        nonisolated(unsafe) var reports = 0
        nonisolated(unsafe) var posted: [CGEvent] = []
        nonisolated(unsafe) var clock: TimeInterval = 0
        let adapter = makeAXAdapter(
            axText: focusedText(axLines, caret: 3),
            // An app that never lands — the shape of an offset space mismatch.
            readback: { NSRange(location: 0, length: 0) },
            now: {
                clock += 0.01
                return clock
            },
            reportFailure: { _ in reports += 1 },
            onWrite: { _ in writes += 1 },
            collecting: { posted.append($0) })

        adapter.execute(
            [.edit(.delete, .line(count: 1)), .edit(.delete, .line(count: 1))], profile: axProfile,
            processID: anyPID)

        #expect(writes == 1, "Cut off at the first action — the rest is not executed")
        #expect(posted.isEmpty, "The destructive step does not go out")
        #expect(reports == 0, "A verification failure is not an execution failure report")
    }

    // MARK: Atomicity and substitution

    /// The abort latch applies only up to **right before the prefix write**.
    @Test("If superseded right before the write, the prefix is not written either")
    func abortBeforePrefixSkipsWrite() {
        nonisolated(unsafe) var writes = 0
        let adapter = makeAXAdapter(
            axText: focusedText(axLines, caret: 3), onWrite: { _ in writes += 1 })

        adapter.execute(
            [.edit(.delete, .line(count: 1))], profile: axProfile, processID: anyPID,
            isCurrent: { false })

        #expect(writes == 0)
    }

    /// **Atomic group ④** — there is no query between the prefix write (and its verification) and the first posted group. A cut
    /// in between would leave the AX selection on screen, and the next Normal `x` would cut all of it.
    @Test("Even if superseded during the write, the first group is posted")
    func prefixAndFirstGroupAreAtomic() {
        nonisolated(unsafe) var wrote = false
        nonisolated(unsafe) var posted: [CGEvent] = []
        let adapter = makeAXAdapter(
            axText: focusedText(axLines, caret: 3),
            writeError: {
                wrote = true  // the shape of new input arriving at the same time as the write.
                return .success
            },
            collecting: { posted.append($0) })

        adapter.execute(
            [.edit(.delete, .line(count: 1))], profile: axProfile, processID: anyPID,
            isCurrent: { !wrote })

        #expect(downStrokes(posted).map(\.code) == [cutStroke.code])
    }

    /// Non-QWERTY substitution applies not only to `.groups` but **to hybrid groups too** — without it, on AZERTY
    /// `Cmd-X` would go out as some other command.
    @Test("Hybrid operators are also substituted with reverse-lookup keycodes")
    func hybridGroupIsSubstituted() {
        nonisolated(unsafe) var calls: [AXCall] = []
        nonisolated(unsafe) var posted: [CGEvent] = []
        let landed = LandedRange()
        let adapter = KeyboardAdapter(
            executor: ActionExecutor(postEvent: { posted.append($0) }),
            pasteWise: PasteWiseResolver(readClipboard: { .charwise }, readChangeCount: { 0 }),
            hasQwertyCommandKeys: { false },
            commandKeyCodes: { ["z": 44, "x": 11, "c": 34, "v": 47] },  // measured Dvorak table
            reader: FocusedTextReader { _ in nil },
            viewportReader: ViewportReader { _ in nil },
            axWindow: { _ in focusedText(axLines, caret: 3) },
            axSelection: { _ in landed.value },
            writer: AXWriter { _, _, value in
                let written = range(from: value) ?? NSRange(location: -1, length: -1)
                landed.value = written
                calls.append(AXCall(range: written))
                return .success
            },
            axElement: { _ in AXUIElementCreateApplication(99_999) })

        adapter.execute([.edit(.delete, .line(count: 1))], profile: axProfile, processID: anyPID)

        #expect(calls.map(\.range) == [NSRange(location: 3, length: 3)])
        #expect(downStrokes(posted).map(\.code) == [11], "the Dvorak keycode of x")
        #expect(downStrokes(posted).allSatisfy { $0.flags.contains(.maskCommand) })
    }

    /// The current rule that the paste wise is remembered **when the post is confirmed** applies to hybrids unchanged —
    /// the app is still the one filling the clipboard, so the `PasteWiseResolver` contract is unchanged.
    @Test("A hybrid dd also remembers linewise")
    func hybridRecordsPasteWise() {
        nonisolated(unsafe) var changeCount = 0
        let landed = LandedRange()
        let pasteWise = PasteWiseResolver(
            readClipboard: { .charwise }, readChangeCount: { changeCount })
        let adapter = KeyboardAdapter(
            executor: ActionExecutor(postEvent: { _ in }),
            pasteWise: pasteWise,
            reader: FocusedTextReader { _ in nil },
            viewportReader: ViewportReader { _ in nil },
            axWindow: { _ in focusedText(axLines, caret: 3) },
            axSelection: { _ in landed.value },
            writer: AXWriter { _, _, value in
                landed.value = range(from: value)
                return .success
            },
            axElement: { _ in AXUIElementCreateApplication(99_999) })

        adapter.execute([.edit(.delete, .line(count: 1))], profile: axProfile, processID: anyPID)
        changeCount += 1  // the app handled the cut asynchronously.

        #expect(pasteWise.resolve() == .linewise, "The heuristic yields charwise — the memory must win")
    }

    /// **An edit that did not go out because of a verification failure leaves no memory either.** A hybrid has designed failure stages
    /// (prefix write, read-back verification) between confirming the mapping and posting, so remembering at mapping time would leave
    /// the wise of an edit that never went out — after that, a single external copy making the delta exactly 1 would make `p`
    /// misjudge by that memory (the delta-1 rule cannot self-heal in that case).
    @Test("An edit folded by a verification mismatch does not remember its wise")
    func unverifiedEditRecordsNothing() {
        nonisolated(unsafe) var changeCount = 0
        nonisolated(unsafe) var clock: TimeInterval = 0
        let pasteWise = PasteWiseResolver(
            readClipboard: { .charwise }, readChangeCount: { changeCount })
        let adapter = KeyboardAdapter(
            executor: ActionExecutor(postEvent: { _ in }),
            pasteWise: pasteWise,
            reader: FocusedTextReader { _ in nil },
            viewportReader: ViewportReader { _ in nil },
            axWindow: { _ in focusedText(axLines, caret: 3) },
            axSelection: { _ in NSRange(location: 0, length: 0) },  // never lands
            writer: AXWriter { _, _, _ in .success },
            axElement: { _ in AXUIElementCreateApplication(99_999) },
            now: {
                clock += 0.01
                return clock
            })

        adapter.execute([.edit(.delete, .line(count: 1))], profile: axProfile, processID: anyPID)
        // The user copied charwise in a browser — exactly where the delta becomes 1.
        changeCount += 1

        #expect(pasteWise.resolve() == .charwise, "The wise of an edit that never went out must not remain")
    }

    /// A skipped edit leaves no memory either — a `p` after a `dk` folded as invalid must not be contaminated.
    @Test("An edit skipped as Vim-invalid does not remember its wise")
    func skippedEditRecordsNothing() {
        nonisolated(unsafe) var changeCount = 0
        let pasteWise = PasteWiseResolver(
            readClipboard: { .charwise }, readChangeCount: { changeCount })
        let adapter = KeyboardAdapter(
            executor: ActionExecutor(postEvent: { _ in }),
            pasteWise: pasteWise,
            reader: FocusedTextReader { _ in nil },
            viewportReader: ViewportReader { _ in nil },
            axWindow: { _ in focusedText(axLines, caret: 0) },
            axSelection: { _ in nil },
            writer: AXWriter { _, _, _ in .success },
            axElement: { _ in AXUIElementCreateApplication(99_999) })

        adapter.execute(
            [.edit(.delete, .linewiseMotion(.lineUp, count: 1))], profile: axProfile,
            processID: anyPID)
        changeCount += 1

        #expect(pasteWise.resolve() == .charwise, "With no memory it goes to the heuristic")
    }
}

// MARK: - Insert hybrid (PR-D1b session 3)

private let returnCode = Int64(kVK_Return)
private let pasteCode = Int64(kVK_ANSI_V)
private let upCode = Int64(kVK_UpArrow)

struct KeyboardAdapterHybridInsertionTests {
    /// The prefix of `o`/`O` is the **logical** line end/line start, and the delegated part is only `Return` (+ the return move of `O`).
    /// `Cmd-→`/`Cmd-←` work on visual lines, so the spot where they failed in soft-wrapped paragraphs is resolved here.
    @Test(
        "openLine writes the caret at the logical line end or start and delegates only Return",
        arguments: [
            (caret: 0, above: false, written: 2, delegated: [returnCode]),  // o on the first line
            (caret: 3, above: false, written: 5, delegated: [returnCode]),  // o on the middle line
            (caret: 6, above: false, written: 8, delegated: [returnCode]),  // o on the last line (document end)
            (caret: 0, above: true, written: 0, delegated: [returnCode, upCode]),  // O on the first line
            (caret: 4, above: true, written: 3, delegated: [returnCode, upCode]),
        ])
    func openLineWritesCaret(
        _ fixture: (caret: Int, above: Bool, written: Int, delegated: [Int64])
    ) {
        nonisolated(unsafe) var calls: [AXCall] = []
        nonisolated(unsafe) var posted: [CGEvent] = []
        let adapter = makeAXAdapter(
            axText: focusedText(axLines, caret: fixture.caret), onWrite: { calls.append($0) },
            collecting: { posted.append($0) })

        adapter.execute([.openLine(above: fixture.above)], profile: axProfile, processID: anyPID)

        #expect(calls.map(\.range) == [NSRange(location: fixture.written, length: 0)])
        #expect(downStrokes(posted).map(\.code) == fixture.delegated)
    }

    /// The hybrid cannot bypass the family gate — in a single-line field `Return` is submit.
    @Test("openLine in a textField does not go out via AX either")
    func openLineTextFieldStaysBlocked() {
        nonisolated(unsafe) var writes = 0
        nonisolated(unsafe) var posted: [CGEvent] = []
        let adapter = makeAXAdapter(
            axText: focusedText(axLines, caret: 0), onWrite: { _ in writes += 1 },
            collecting: { posted.append($0) })

        adapter.execute(
            [.openLine(above: false)], family: .textField, profile: axProfile, processID: anyPID)

        #expect(writes == 0)
        #expect(posted.isEmpty)
    }

    /// A `new_line` override must stay in the delegated part — only the prefix is swapped for AX.
    @Test("The openLine hybrid also honors the new_line override")
    func openLineHonorsNewLineOverride() {
        nonisolated(unsafe) var calls: [AXCall] = []
        nonisolated(unsafe) var posted: [CGEvent] = []
        let profile = ResolvedProfile(
            AppProfile(
                strategy: .accessibility,
                actions: [.openLine: .strokes([ConfigKeyStroke(.return, [.shift])])]))
        let adapter = makeAXAdapter(
            axText: focusedText(axLines, caret: 0), onWrite: { calls.append($0) },
            collecting: { posted.append($0) })

        adapter.execute([.openLine(above: false)], profile: profile, processID: anyPID)

        #expect(calls.map(\.range) == [NSRange(location: 2, length: 0)])
        #expect(downStrokes(posted).map(\.code) == [returnCode])
        #expect(downStrokes(posted).allSatisfy { $0.flags.contains(.maskShift) })
    }

    /// The paste insertion point — must give the same answer as session 1's pure-function table. The prefix is a caret write, so
    /// **all the arrow workarounds disappear**: no `→` saturation at the line end, no trailing `Cmd-←` for linewise.
    @Test(
        "paste writes the caret at the computed insertion point and delegates only Cmd-V",
        arguments: [
            (caret: 0, before: false, wise: PasteWise.charwise, written: 1),  // p — one to the right
            (caret: 1, before: false, wise: .charwise, written: 2),
            (caret: 2, before: false, wise: .charwise, written: 2),  // xp at the line end — no prefix
            (caret: 8, before: false, wise: .charwise, written: 8),  // document end
            (caret: 1, before: true, wise: .charwise, written: 1),  // P — the caret as is
            (caret: 4, before: true, wise: .linewise, written: 3),  // line start
            (caret: 0, before: false, wise: .linewise, written: 3),  // start of the next line
            (caret: 4, before: false, wise: .linewise, written: 6),
        ])
    func pasteWritesInsertion(
        _ fixture: (caret: Int, before: Bool, wise: PasteWise, written: Int)
    ) {
        nonisolated(unsafe) var calls: [AXCall] = []
        nonisolated(unsafe) var posted: [CGEvent] = []
        let adapter = makeAXAdapter(
            axText: focusedText(axLines, caret: fixture.caret), clipboard: fixture.wise,
            onWrite: { calls.append($0) }, collecting: { posted.append($0) })

        adapter.execute(
            [.paste(before: fixture.before, count: 1)], profile: axProfile, processID: anyPID)

        #expect(calls.map(\.range) == [NSRange(location: fixture.written, length: 0)])
        #expect(downStrokes(posted).map(\.code) == [pasteCode], "Not a single prefix arrow")
        #expect(downStrokes(posted).allSatisfy { $0.flags == .maskCommand })
    }

    /// **The acceptance criterion of this session.** A linewise `p` on the last line (no trailing newline) is a document-end caret +
    /// `[Return, Cmd-V]` — the `P` regression of `ddp` is actually resolved here. A naive document-end caret was
    /// measured to corrupt by merging, and a caret write alone cannot create the separating newline.
    @Test("Linewise p on the last line is a document-end caret + [Return, Cmd-V]")
    func lastLineLinewisePasteSynthesizesReturn() {
        nonisolated(unsafe) var calls: [AXCall] = []
        nonisolated(unsafe) var posted: [CGEvent] = []
        let adapter = makeAXAdapter(
            axText: focusedText(axLines, caret: 6), clipboard: .linewise,
            onWrite: { calls.append($0) }, collecting: { posted.append($0) })

        adapter.execute([.paste(before: false, count: 1)], profile: axProfile, processID: anyPID)

        #expect(calls.map(\.range) == [NSRange(location: 8, length: 0)])
        #expect(downStrokes(posted).map(\.code) == [returnCode, pasteCode])
    }

    /// **On the empty last line of a document with a trailing newline, no newline is synthesized.** The separating newline is already
    /// there, so that spot is the insertion point, and sending `Return` would add one more empty line, worse than the current
    /// keyboard — a `p` after `dd` on the last line of `"l1\nl2\n"` is exactly this spot.
    @Test("Linewise p on the empty line after a trailing newline pastes without Return")
    func trailingNewlineLastLinePasteDoesNotSynthesize() {
        nonisolated(unsafe) var calls: [AXCall] = []
        nonisolated(unsafe) var posted: [CGEvent] = []
        let adapter = makeAXAdapter(
            axText: focusedText("l1\nl2\n", caret: 6), clipboard: .linewise,
            onWrite: { calls.append($0) }, collecting: { posted.append($0) })

        adapter.execute([.paste(before: false, count: 1)], profile: axProfile, processID: anyPID)

        #expect(calls.map(\.range) == [NSRange(location: 6, length: 0)])
        #expect(downStrokes(posted).map(\.code) == [pasteCode])
    }

    /// `open_line: disabled` also blocks the newline synthesis of `.paste` — it is a `.paste` action, so it does not pass the adapter's
    /// `actions:` gate, and if the mapper failed open, a single `p` would send a message in apps where `Return`
    /// sends. The demotion result is the current delegation (the `P` regression).
    @Test("With open_line disabled, p on the last line is also demoted to delegation")
    func openLineDisableDemotesAppendingLine() {
        nonisolated(unsafe) var writes = 0
        nonisolated(unsafe) var posted: [CGEvent] = []
        let profile = ResolvedProfile(
            AppProfile(strategy: .accessibility, actions: [.openLine: .disabled]))
        let adapter = makeAXAdapter(
            axText: focusedText(axLines, caret: 6), clipboard: .linewise,
            onWrite: { _ in writes += 1 }, collecting: { posted.append($0) })

        adapter.execute([.paste(before: false, count: 1)], profile: profile, processID: anyPID)

        #expect(writes == 0)
        #expect(
            !downStrokes(posted).map(\.code).contains(returnCode), "No newline synthesis may go out")
        #expect(!posted.isEmpty, "It is a demotion, not a skip")
    }

    /// The newline of `.appendingLine` also honors the `new_line` hook — it is a line-creating key, like `o`.
    @Test("The newline of appendingLine also honors the new_line override")
    func appendingLineHonorsNewLineOverride() {
        nonisolated(unsafe) var posted: [CGEvent] = []
        let profile = ResolvedProfile(
            AppProfile(
                strategy: .accessibility,
                actions: [.openLine: .strokes([ConfigKeyStroke(.return, [.shift])])]))
        let adapter = makeAXAdapter(
            axText: focusedText(axLines, caret: 6), clipboard: .linewise,
            collecting: { posted.append($0) })

        adapter.execute([.paste(before: false, count: 1)], profile: profile, processID: anyPID)

        #expect(downStrokes(posted).map(\.code) == [returnCode, pasteCode])
        #expect(downStrokes(posted).first?.flags.contains(.maskShift) == true)
    }

    /// A single-line field is **always** "the last line without a terminator", so linewise `p` always falls onto this path
    /// — there `Return` is usually submit, so it is demoted to delegation (the current `P` regression).
    @Test("Linewise p on the last line of a textField is demoted to delegation")
    func appendingLineInTextFieldDelegates() {
        nonisolated(unsafe) var writes = 0
        nonisolated(unsafe) var hybrid: [CGEvent] = []
        nonisolated(unsafe) var keyboard: [CGEvent] = []
        let text = focusedText(axLines, caret: 6)
        let axAdapter = makeAXAdapter(
            axText: text, clipboard: .linewise, onWrite: { _ in writes += 1 },
            collecting: { hybrid.append($0) })
        let keyboardAdapter = KeyboardAdapter(
            executor: ActionExecutor(postEvent: { keyboard.append($0) }),
            pasteWise: PasteWiseResolver(readClipboard: { .linewise }, readChangeCount: { 0 }),
            reader: FocusedTextReader { _ in text },
            viewportReader: ViewportReader { _ in nil })

        axAdapter.execute(
            [.paste(before: false, count: 1)], family: .textField, profile: axProfile,
            processID: anyPID)
        keyboardAdapter.execute(
            [.paste(before: false, count: 1)], family: .textField, processID: anyPID)

        #expect(writes == 0)
        #expect(downStrokes(hybrid).map(\.code) == downStrokes(keyboard).map(\.code))
        #expect(!hybrid.isEmpty, "It is a demotion, not a skip")
    }

    /// A count is **one prefix + `Cmd-V`×count**. Only the first group is atomic and the rest take the normal chunk path, so
    /// the posting order and count keep the same shape as keyboard.
    @Test("3p is one write + three Cmd-V strokes")
    func countedPasteWritesOnce() {
        nonisolated(unsafe) var calls: [AXCall] = []
        nonisolated(unsafe) var posted: [CGEvent] = []
        let adapter = makeAXAdapter(
            axText: focusedText(axLines, caret: 0), clipboard: .charwise,
            onWrite: { calls.append($0) }, collecting: { posted.append($0) })

        adapter.execute([.paste(before: false, count: 3)], profile: axProfile, processID: anyPID)

        #expect(calls.map(\.range) == [NSRange(location: 1, length: 0)])
        #expect(downStrokes(posted).map(\.code) == [pasteCode, pasteCode, pasteCode])
    }

    /// For `3p` on the last line too, `Return` is attached **to the first group only** — the following `Cmd-V`s continue from the end
    /// of the pasted content (after the newline), so there is no reason to create the newline again.
    @Test("Return in 3p on the last line is attached to the first group only")
    func countedAppendingLinePasteSynthesizesOneReturn() {
        nonisolated(unsafe) var posted: [CGEvent] = []
        let adapter = makeAXAdapter(
            axText: focusedText(axLines, caret: 6), clipboard: .linewise,
            collecting: { posted.append($0) })

        adapter.execute([.paste(before: false, count: 3)], profile: axProfile, processID: anyPID)

        #expect(
            downStrokes(posted).map(\.code) == [returnCode, pasteCode, pasteCode, pasteCode])
    }

    /// A proof failure is **delegation**, and its sequence must be byte-identical to the keyboard path —
    /// over a live selection the starting point cannot be proven (the common condition of the refinement table).
    @Test(
        "An unproven fall-through is byte-identical to the current keyboard sequence",
        arguments: [
            VimAction.paste(before: false, count: 1), .paste(before: true, count: 1),
            .openLine(above: false), .openLine(above: true),
        ])
    func unprovenInsertionDelegatesLikeKeyboard(_ action: VimAction) {
        nonisolated(unsafe) var writes = 0
        nonisolated(unsafe) var hybrid: [CGEvent] = []
        nonisolated(unsafe) var keyboard: [CGEvent] = []
        // A live selection — the insertion computation, too, proves only a caret (length 0).
        let text = focusedText(axLines, caret: 3, length: 2)
        let axAdapter = makeAXAdapter(
            axText: text, onWrite: { _ in writes += 1 }, collecting: { hybrid.append($0) })
        let keyboardAdapter = KeyboardAdapter(
            executor: ActionExecutor(postEvent: { keyboard.append($0) }),
            pasteWise: PasteWiseResolver(readClipboard: { .charwise }, readChangeCount: { 0 }),
            reader: FocusedTextReader { _ in text },
            viewportReader: ViewportReader { _ in nil })

        axAdapter.execute([action], profile: axProfile, processID: anyPID)
        keyboardAdapter.execute([action], processID: anyPID)

        #expect(writes == 0, "Before any write attempt, so double execution is impossible")
        #expect(downStrokes(hybrid).map(\.code) == downStrokes(keyboard).map(\.code))
        #expect(downStrokes(hybrid).map(\.flags) == downStrokes(keyboard).map(\.flags))
    }

    /// Element or read failures are **a different axis** from `unproven` — a skip, not delegation, and the rest is folded too.
    @Test("Without an element, inserts fold the rest of the execute too")
    func missingElementEndsInsertionExecute() {
        nonisolated(unsafe) var writes = 0
        nonisolated(unsafe) var posted: [CGEvent] = []
        let adapter = makeAXAdapter(
            axText: nil, element: nil, onWrite: { _ in writes += 1 },
            collecting: { posted.append($0) })

        adapter.execute(
            [.paste(before: false, count: 1), .openLine(above: false)], profile: axProfile,
            processID: anyPID)

        #expect(writes == 0)
        #expect(posted.isEmpty)
    }

    /// **Read-back verification applies to the insert hybrid too** — the prefix is only a caret move, so the destructiveness
    /// is low, but without verification `Cmd-V` or `Return` would fire on a stale caret (splitting a line in
    /// `.appendingLine`). Reaching the cap = no-op + abort the rest of the execute.
    @Test("If the prefix does not land, the paste does not go out either")
    func insertionReadbackTimeoutSkips() {
        nonisolated(unsafe) var writes = 0
        nonisolated(unsafe) var reports = 0
        nonisolated(unsafe) var posted: [CGEvent] = []
        nonisolated(unsafe) var clock: TimeInterval = 0
        let adapter = makeAXAdapter(
            axText: focusedText(axLines, caret: 0),
            readback: { NSRange(location: 99, length: 0) },  // never lands
            now: {
                clock += 0.01
                return clock
            },
            reportFailure: { _ in reports += 1 },
            onWrite: { _ in writes += 1 },
            collecting: { posted.append($0) })

        adapter.execute(
            [.paste(before: false, count: 1), .paste(before: false, count: 1)], profile: axProfile,
            processID: anyPID)

        #expect(writes == 1, "Cut off at the first action")
        #expect(posted.isEmpty)
        #expect(reports == 0, "A verification failure is not an execution failure report")
    }

    /// The abort latch applies only up to right before the prefix write — inserts follow the same rule.
    @Test("If superseded right before the write, the insert prefix is not written either")
    func abortBeforeInsertionPrefixSkipsWrite() {
        nonisolated(unsafe) var writes = 0
        let adapter = makeAXAdapter(
            axText: focusedText(axLines, caret: 0), onWrite: { _ in writes += 1 })

        adapter.execute(
            [.paste(before: false, count: 1)], profile: axProfile, processID: anyPID,
            isCurrent: { false })

        #expect(writes == 0)
    }

    /// Non-QWERTY substitution also applies to the hybrid `Cmd-V` — without it, AZERTY would send some other command.
    @Test("The hybrid Cmd-V is also substituted with the reverse-lookup keycode")
    func hybridPasteIsSubstituted() {
        nonisolated(unsafe) var posted: [CGEvent] = []
        let landed = LandedRange()
        let adapter = KeyboardAdapter(
            executor: ActionExecutor(postEvent: { posted.append($0) }),
            pasteWise: PasteWiseResolver(readClipboard: { .charwise }, readChangeCount: { 0 }),
            hasQwertyCommandKeys: { false },
            commandKeyCodes: { ["z": 44, "x": 11, "c": 34, "v": 47] },  // measured Dvorak table
            reader: FocusedTextReader { _ in nil },
            viewportReader: ViewportReader { _ in nil },
            axWindow: { _ in focusedText(axLines, caret: 0) },
            axSelection: { _ in landed.value },
            writer: AXWriter { _, _, value in
                landed.value = range(from: value)
                return .success
            },
            axElement: { _ in AXUIElementCreateApplication(99_999) })

        adapter.execute([.paste(before: false, count: 1)], profile: axProfile, processID: anyPID)

        #expect(downStrokes(posted).map(\.code) == [47], "the Dvorak keycode of v")
    }

    /// An `actions:` disable comes before every gate and side effect — there must be zero AX round trips too.
    @Test("paste and openLine turned off by the profile do not go out via AX either")
    func disabledActionsSkipAX() {
        nonisolated(unsafe) var writes = 0
        nonisolated(unsafe) var posted: [CGEvent] = []
        let profile = ResolvedProfile(
            AppProfile(strategy: .accessibility, actions: [.paste: .disabled, .openLine: .disabled])
        )
        let adapter = makeAXAdapter(
            axText: focusedText(axLines, caret: 0), onWrite: { _ in writes += 1 },
            collecting: { posted.append($0) })

        adapter.execute(
            [.paste(before: false, count: 1), .openLine(above: false)], profile: profile,
            processID: anyPID)

        #expect(writes == 0)
        #expect(posted.isEmpty)
    }

    /// For non-text and unknown families the filtering gate comes first — neither AX nor delegation.
    @Test(
        "Inserts in nonText and unresolved families do not go to AX",
        arguments: [ElementFamily.nonText, .unresolved])
    func nonTextFamilyDoesNotWriteInsertions(_ family: ElementFamily) {
        nonisolated(unsafe) var writes = 0
        nonisolated(unsafe) var posted: [CGEvent] = []
        let adapter = makeAXAdapter(
            axText: focusedText(axLines, caret: 0), onWrite: { _ in writes += 1 },
            collecting: { posted.append($0) })

        adapter.execute(
            [.paste(before: false, count: 1), .openLine(above: false)], family: family,
            profile: axProfile, processID: anyPID)

        #expect(writes == 0)
        #expect(posted.isEmpty)
    }

    /// **The `.empty` sentinel is keyboard** — inserts from strategy-agnostic callers have zero behavior diff.
    @Test("Without a strategy, inserts do not call the write seam either")
    func defaultStrategyDelegatesInsertion() {
        nonisolated(unsafe) var writes = 0
        nonisolated(unsafe) var posted: [CGEvent] = []
        let adapter = makeAXAdapter(
            axText: focusedText(axLines, caret: 0), onWrite: { _ in writes += 1 },
            collecting: { posted.append($0) })

        adapter.execute(
            [.paste(before: false, count: 1), .openLine(above: false)], processID: anyPID)

        #expect(writes == 0)
        #expect(!posted.isEmpty)
    }

    /// A clipboard without text is an honest skip on the AX path too — writing only the prefix would be a silent
    /// misbehavior that "moves the caret without pasting".
    @Test("An empty clipboard is a skip on the AX path too")
    func emptyClipboardSkipsBeforeWrite() {
        nonisolated(unsafe) var writes = 0
        nonisolated(unsafe) var posted: [CGEvent] = []
        let adapter = makeAXAdapter(
            axText: focusedText(axLines, caret: 0), clipboard: nil,
            onWrite: { _ in writes += 1 }, collecting: { posted.append($0) })

        adapter.execute([.paste(before: false, count: 1)], profile: axProfile, processID: anyPID)

        #expect(writes == 0)
        #expect(posted.isEmpty)
    }

}

// MARK: - Visual session path pinning (PR-D1b session 4)

/// Visual is not a hybrid but **pure `.ax`** (the selection itself is the output), so it is a separate struct from the insert
/// hybrid — the struct boundaries in this file follow the `Mapping` cases.
struct KeyboardAdapterVisualAXTests {
    /// Entry is **one range write**, and not a single synthetic event goes out — Visual is not prefix + delegation;
    /// the selection itself is the output. The session path is pinned here, and the `side`, `pinnedEnd` and desired column
    /// that keyboard left as estimates are filled with exact read-based values.
    @Test("v entry writes the caret character as an AX range")
    func charwiseEntryWritesRange() {
        nonisolated(unsafe) var calls: [AXCall] = []
        nonisolated(unsafe) var posted: [CGEvent] = []
        let tracker = VisualAnchorTracker()
        let adapter = makeAXAdapter(
            axText: focusedText(axLines, caret: 0), visualAnchor: tracker,
            onWrite: { calls.append($0) }, collecting: { posted.append($0) })

        adapter.execute([.beginSelection(linewise: false)], profile: axProfile, processID: anyPID)

        #expect(calls.map(\.range) == [NSRange(location: 0, length: 1)])
        #expect(posted.isEmpty, "The post seam not being called is the evidence of no delegation")
        #expect(tracker.sessionPath == .accessibility)
        #expect(
            tracker.current
                == VisualAnchorState(
                    anchor: 0, wise: .charwise, side: .left, pinnedEnd: 0, processID: anyPID,
                    originalCaret: nil, focusLineDistance: nil, desiredColumn: 0))
    }

    /// `V` entry is the whole logical line and keeps **the original caret as an exact value** — keyboard ⑦ only had a column
    /// approximation of this value, so this exact value makes `V`→`v` work unconditionally.
    @Test("V entry writes the logical line and keeps the original caret exactly")
    func linewiseEntryKeepsOriginalCaret() {
        nonisolated(unsafe) var calls: [AXCall] = []
        let tracker = VisualAnchorTracker()
        let adapter = makeAXAdapter(
            axText: focusedText(axLines, caret: 1), visualAnchor: tracker,
            onWrite: { calls.append($0) })

        adapter.execute([.beginSelection(linewise: true)], profile: axProfile, processID: anyPID)

        #expect(calls.map(\.range) == [NSRange(location: 0, length: 3)])
        #expect(tracker.current?.originalCaret == 1)
        #expect(tracker.current?.desiredColumn == 1)
        #expect(tracker.current?.wise == .linewise)
    }

    /// **An entry proof failure pins the session to keyboard** — a spot with no character to take, like an empty line.
    /// The rest of the session runs the verified re-anchor machinery as is.
    @Test("An unproven entry pins the session to keyboard")
    func unprovenEntryPinsKeyboard() {
        nonisolated(unsafe) var writes = 0
        nonisolated(unsafe) var posted: [CGEvent] = []
        let tracker = VisualAnchorTracker()
        let adapter = makeAXAdapter(
            axText: focusedText("a\n\nb", caret: 2), visualAnchor: tracker,
            onWrite: { _ in writes += 1 }, collecting: { posted.append($0) })

        adapter.execute(
            [.beginSelection(linewise: false), .extendSelection(.charRight)], profile: axProfile,
            processID: anyPID)

        #expect(writes == 0)
        #expect(!posted.isEmpty, "A fallback session is the current stateless sequence as is")
        #expect(tracker.sessionPath == .keyboard)
    }

    /// A session extension is also one range write, and the state is updated with the anchor and column the computation produced.
    @Test("An extension in an AX session is a range write")
    func sessionExtensionWritesRange() {
        nonisolated(unsafe) var calls: [AXCall] = []
        nonisolated(unsafe) var posted: [CGEvent] = []
        let tracker = axSession(anchor: 0, column: 0)
        let adapter = makeAXAdapter(
            axText: focusedText(axLines, caret: 0, length: 1), visualAnchor: tracker,
            onWrite: { calls.append($0) }, collecting: { posted.append($0) })

        adapter.execute([.extendSelection(.charRight)], profile: axProfile, processID: anyPID)

        #expect(calls.map(\.range) == [NSRange(location: 0, length: 2)])
        #expect(posted.isEmpty)
        #expect(tracker.current?.side == .left)
        #expect(tracker.current?.pinnedEnd == 0)
    }

    /// **charwise `j`/`k` is not delegation in an AX session** — the state holds the column, removing the reason for delegation
    /// (losing the desired column). Without a known column it does not approximate but skips (the second assertion below).
    @Test("j in a charwise session writes a range only when the desired column is known")
    func charwiseVerticalMotionUsesDesiredColumn() {
        nonisolated(unsafe) var calls: [AXCall] = []
        nonisolated(unsafe) var posted: [CGEvent] = []
        let known = axSession(anchor: 0, column: 0)
        makeAXAdapter(
            axText: focusedText(axLines, caret: 0, length: 1), visualAnchor: known,
            onWrite: { calls.append($0) }, collecting: { posted.append($0) }
        ).execute([.extendSelection(.lineDown)], profile: axProfile, processID: anyPID)

        #expect(calls.map(\.range) == [NSRange(location: 0, length: 4)])
        #expect(posted.isEmpty)

        nonisolated(unsafe) var unknownWrites = 0
        nonisolated(unsafe) var unknownPosted: [CGEvent] = []
        makeAXAdapter(
            axText: focusedText(axLines, caret: 0, length: 1), visualAnchor: axSession(anchor: 0),
            onWrite: { _ in unknownWrites += 1 }, collecting: { unknownPosted.append($0) }
        ).execute([.extendSelection(.lineDown)], profile: axProfile, processID: anyPID)

        #expect(unknownWrites == 0)
        #expect(unknownPosted.isEmpty, "Unproven in an AX session is a skip, not delegation")
    }

    /// charwise motions in a `V` session do not change the range in Vim — neither write nor post.
    @Test("charwise motions in a V session neither write nor post", arguments: [Motion.charRight, .wordForward, .lineEnd])
    func linewiseSessionSkipsCharwiseMotions(_ motion: Motion) {
        nonisolated(unsafe) var writes = 0
        nonisolated(unsafe) var posted: [CGEvent] = []
        let adapter = makeAXAdapter(
            axText: focusedText(axLines, caret: 0, length: 3),
            visualAnchor: axSession(anchor: 0, wise: .linewise, column: 0),
            onWrite: { _ in writes += 1 }, collecting: { posted.append($0) })

        adapter.execute([.extendSelection(motion)], profile: axProfile, processID: anyPID)

        #expect(writes == 0)
        #expect(posted.isEmpty)
    }

    /// **A motion the profile names is an honest skip** — the override sequence is also a stateless sequence, so over a range
    /// AX wrote, its destructive direction is undetermined, and not using that key is itself the user's instruction.
    @Test("Overridden motions in an AX session neither write nor post")
    func overriddenMotionSkipsInAXSession() {
        nonisolated(unsafe) var writes = 0
        nonisolated(unsafe) var posted: [CGEvent] = []
        let profile = ResolvedProfile(
            AppProfile(
                strategy: .accessibility,
                motions: [.charRight: .strokes([ConfigKeyStroke(.end)])]))
        let adapter = makeAXAdapter(
            axText: focusedText(axLines, caret: 0, length: 1),
            visualAnchor: axSession(anchor: 0, column: 0), onWrite: { _ in writes += 1 },
            collecting: { posted.append($0) })

        adapter.execute([.extendSelection(.charRight)], profile: profile, processID: anyPID)

        #expect(writes == 0)
        #expect(posted.isEmpty, "The override sequence does not go out either")
    }

    /// When self-verification breaks, the state is discarded but **the session path remains** — every later action is a skip too.
    /// The selection left on screen may be a range AX wrote (normalized or clamped by the app), so a stateless fallback
    /// would be a coin toss on the destructive direction.
    @Test("An AX session does not fall back even after a verification mismatch")
    func validationFailureKeepsSessionPinned() {
        nonisolated(unsafe) var writes = 0
        nonisolated(unsafe) var posted: [CGEvent] = []
        // The state expects anchor 0, but the on-screen selection is [4,5) — a pinnedEnd mismatch.
        let tracker = axSession(anchor: 0, column: 0)
        let adapter = makeAXAdapter(
            axText: focusedText(axLines, caret: 4, length: 1), visualAnchor: tracker,
            onWrite: { _ in writes += 1 }, collecting: { posted.append($0) })

        adapter.execute(
            [.extendSelection(.charRight), .extendSelection(.charRight)], profile: axProfile,
            processID: anyPID)

        #expect(writes == 0)
        #expect(posted.isEmpty)
        #expect(tracker.current == nil, "A verification failure discards the state")
        #expect(tracker.sessionPath == .accessibility, "The path is not erased by the discard")
    }

    /// Element or read failures are a different axis from `unproven` — a skip, but **the rest of the execute is folded too**.
    @Test("Visual also folds the rest of the execute on a read failure")
    func visualReadFailureEndsExecute() {
        nonisolated(unsafe) var writes = 0
        nonisolated(unsafe) var posted: [CGEvent] = []
        let adapter = makeAXAdapter(
            axText: nil, visualAnchor: axSession(anchor: 0, column: 0),
            onWrite: { _ in writes += 1 }, collecting: { posted.append($0) })

        adapter.execute(
            [.extendSelection(.charRight), .move(.wordForward)], profile: axProfile,
            processID: anyPID)

        #expect(writes == 0)
        #expect(posted.isEmpty)
    }

    /// The confirming side effects come **after the write succeeds** — if a failed entry left state and path behind, the next action
    /// would compute on the premise of a selection that does not exist.
    ///
    /// **Injecting the old session's pin is the point of this test**: with the default (`.keyboard`), it would pass
    /// even if the forgetting at the start of entry were removed entirely (the same shape as the `defaults.bool` trap).
    @Test("An entry whose write failed leaves neither state nor path")
    func failedEntryLeavesNoState() {
        let tracker = VisualAnchorTracker(sessionPath: .accessibility)
        let adapter = makeAXAdapter(
            axText: focusedText(axLines, caret: 0), visualAnchor: tracker,
            writeError: { .failure })

        adapter.execute([.beginSelection(linewise: false)], profile: axProfile, processID: anyPID)

        #expect(tracker.current == nil)
        #expect(tracker.sessionPath == .keyboard)
    }

    /// **A session that never became AX does not inherit the old pin.** If the entry folds on an element or read failure,
    /// AX wrote nothing on screen, so the keyboard fallback is safe; inheriting would leave that session entirely
    /// unresponsive (pinning only after confirmation would miss this spot).
    @Test("After an entry folded by a read failure, the keyboard fallback runs")
    func failedEntryFallsBackToKeyboardSession() {
        nonisolated(unsafe) var posted: [CGEvent] = []
        let tracker = VisualAnchorTracker(sessionPath: .accessibility)
        let adapter = makeAXAdapter(
            axText: nil, visualAnchor: tracker, collecting: { posted.append($0) })

        adapter.execute([.beginSelection(linewise: false)], profile: axProfile, processID: anyPID)
        #expect(posted.isEmpty, "Element or read failures fold the rest of the execute")
        #expect(tracker.sessionPath == .keyboard)

        adapter.execute([.extendSelection(.charRight)], profile: axProfile, processID: anyPID)
        #expect(!posted.isEmpty, "A session that never became AX continues with the stateless sequence")
    }

    /// collapse is a **posted `←`** in an AX session too — it was measured that a synchronous AX write always beats the posted `Cmd-C`,
    /// resulting in an empty copy.
    @Test("clearSelection in an AX session keeps the posted ←")
    func clearSelectionStaysPosted() {
        nonisolated(unsafe) var writes = 0
        nonisolated(unsafe) var posted: [CGEvent] = []
        let tracker = axSession(anchor: 0, column: 0)
        let adapter = makeAXAdapter(
            axText: focusedText(axLines, caret: 0, length: 1), visualAnchor: tracker,
            onWrite: { _ in writes += 1 }, collecting: { posted.append($0) })

        adapter.execute([.clearSelection], profile: axProfile, processID: anyPID)

        #expect(writes == 0)
        #expect(
            posted.map { $0.getIntegerValueField(.keyboardEventKeycode) }
                == [Int64(kVK_LeftArrow), Int64(kVK_LeftArrow)])
        #expect(tracker.current == nil)
    }

    /// A session pinned to keyboard is **the current behavior as is** — the re-anchor machinery runs even when the strategy is accessibility.
    @Test("A keyboard-pinned session takes the posting path even in an AX app")
    func keyboardPinnedSessionStaysDelegated() {
        nonisolated(unsafe) var writes = 0
        nonisolated(unsafe) var posted: [CGEvent] = []
        let tracker = VisualAnchorTracker(
            state: VisualAnchorState(
                anchor: 0, wise: .charwise, side: .left, pinnedEnd: 0, processID: anyPID,
                originalCaret: nil, focusLineDistance: nil),
            sessionPath: .keyboard)
        let adapter = makeAXAdapter(
            axText: focusedText(axLines, caret: 0, length: 1), visualAnchor: tracker,
            onWrite: { _ in writes += 1 }, collecting: { posted.append($0) })

        adapter.execute([.extendSelection(.charRight)], profile: axProfile, processID: anyPID)

        #expect(writes == 0)
        #expect(!posted.isEmpty)
    }

    /// `v`→`V` rounds the anchor to the line too and keeps the charwise anchor — that kept value makes `V`→`v` work
    /// unconditionally (the value keyboard ⑥ withdrew because of the column approximation).
    @Test("v→V rounds to logical lines and keeps the original anchor")
    func switchToLinewiseKeepsCharwiseAnchor() {
        nonisolated(unsafe) var calls: [AXCall] = []
        let tracker = axSession(anchor: 0, column: 1)
        let adapter = makeAXAdapter(
            axText: focusedText(axLines, caret: 0, length: 2), visualAnchor: tracker,
            onWrite: { calls.append($0) })

        adapter.execute([.switchSelectionWise(linewise: true)], profile: axProfile, processID: anyPID)

        #expect(calls.map(\.range) == [NSRange(location: 0, length: 3)])
        #expect(tracker.current?.wise == .linewise)
        #expect(tracker.current?.originalCaret == 0)
    }

    /// `V`→`v` connects the original caret and the desired column of the focus line — AX has exact values for both, so keyboard's
    /// conditional support (line distance tracking, cap 32) is not needed.
    @Test("V→v connects the original caret and the focus column")
    func switchToCharwiseRestoresSelection() {
        nonisolated(unsafe) var calls: [AXCall] = []
        let tracker = axSession(
            anchor: 0, wise: .linewise, pinnedEnd: 0, column: 1, originalCaret: 1)
        let adapter = makeAXAdapter(
            axText: focusedText(axLines, caret: 0, length: 6), visualAnchor: tracker,
            onWrite: { calls.append($0) })

        adapter.execute(
            [.switchSelectionWise(linewise: false)], profile: axProfile, processID: anyPID)

        // `[P, column position on the focus line +1)` — inclusive from P=1 (`1`) to column 1 (`2`) of the second line.
        #expect(calls.map(\.range) == [NSRange(location: 1, length: 4)])
        #expect(tracker.current?.wise == .charwise)
        #expect(tracker.current?.anchor == 1)
    }
}

/// force-text × AX — a regression pin for the decision that the substitution reaches only the keyboard execution side, while
/// `usesAXWrite` and the family verdict of the AX branch keep **the original family**
/// (architecture `keyboard-adapter.md`). On each of the two paths the decision names —
/// AX demotion (`.nonText`, `.unresolved` → falling to keyboard) and re-entry through `unproven` delegation —
/// it asserts that force_text applies. The keyboard-only axis is `KeyboardAdapterForceTextTests`.
struct KeyboardAdapterForceTextAXTests {
    private let axForceText = ResolvedProfile(
        AppProfile(strategy: .accessibility, keyboardFamily: .forceText))

    /// **Demotion path regression**: the original family demotes AX (the write seam is not called — if the substitution leaked into
    /// the AX verdict, an AX write would go to a non-text element), and the keyboard execution that falls through sees the substituted value
    /// (without substitution the filtering gate swallows the edit entirely — the axis that fails on the old code).
    @Test(
        "AX demotion path: no write + the edit is posted as the TextArea sequence",
        arguments: [ElementFamily.nonText, .unresolved])
    func demotionAppliesForceText(_ family: ElementFamily) {
        nonisolated(unsafe) var writes = 0
        nonisolated(unsafe) var posted: [CGEvent] = []
        let adapter = makeAXAdapter(
            axText: axText, onWrite: { _ in writes += 1 }, collecting: { posted.append($0) })

        adapter.execute(
            [.edit(.delete, .line(count: 1))], family: family, profile: axForceText,
            processID: anyPID)

        #expect(writes == 0, "usesAXWrite looks at the original family — it must not leak into AX")
        #expect(!posted.isEmpty, "The substitution applies to the keyboard execution that fell through")
    }

    /// **`unproven` delegation path regression**: a keyboard execution that fell through because the window could not answer also sees the substitution —
    /// openLine for the original `.textField` is filtered out (the `Return` = submit gate), but force_text
    /// does not trust that role report itself.
    @Test("unproven delegation path: openLine is posted without a write")
    func unprovenDelegationAppliesForceText() {
        nonisolated(unsafe) var writes = 0
        nonisolated(unsafe) var posted: [CGEvent] = []
        // The window is only part of the document, so the line end cannot be proven (the same fixture as `unprovenDelegates`).
        let truncated = FocusedText(
            selection: NSRange(location: 102, length: 0), characterCount: 999,
            window: "cdef", windowRange: NSRange(location: 100, length: 4))
        let adapter = makeAXAdapter(
            axText: truncated, onWrite: { _ in writes += 1 }, collecting: { posted.append($0) })

        adapter.execute(
            [.openLine(above: false)], family: .textField, profile: axForceText,
            processID: anyPID)

        #expect(writes == 0, "A proof failure is delegation — there is no prefix write")
        #expect(
            posted.contains {
                $0.getIntegerValueField(.keyboardEventKeycode) == Int64(kVK_Return)
            }, "Without substitution the .textField gate swallows openLine entirely")
    }

    /// **Hybrid delegated-part entry point regression**: the prefix is AX (the original `.textField` passes the AX verdict),
    /// and the delegated `Return` holds thanks to the substituted value — the only hybrid spot where the two values diverge.
    @Test("Hybrid path: o with a TextField report + force_text is a prefix write + Return")
    func hybridDelegatedEntryAppliesForceText() {
        nonisolated(unsafe) var writes: [AXCall] = []
        nonisolated(unsafe) var posted: [CGEvent] = []
        let adapter = makeAXAdapter(
            axText: focusedText("foo.bar  baz", caret: 0),
            onWrite: { writes.append($0) }, collecting: { posted.append($0) })

        adapter.execute(
            [.openLine(above: false)], family: .textField, profile: axForceText,
            processID: anyPID)

        #expect(writes.map(\.range) == [NSRange(location: 12, length: 0)], "the logical line end prefix")
        #expect(
            posted.contains {
                $0.getIntegerValueField(.keyboardEventKeycode) == Int64(kVK_Return)
            }, "If the delegated part were nil there would be no prefix write at all — the post is the evidence of substitution")
    }

    /// Control: where the original is `.textArea`, force_text does not change the AX path —
    /// the substitution is harmless because the value is the same, and the AX caret write goes out as is.
    @Test("force_text does not change the normal AX path")
    func forceTextKeepsAXPathIntact() {
        nonisolated(unsafe) var writes = 0
        nonisolated(unsafe) var posted: [CGEvent] = []
        let adapter = makeAXAdapter(
            axText: axText, onWrite: { _ in writes += 1 }, collecting: { posted.append($0) })

        adapter.execute(
            [.move(.wordForward)], family: .textArea, profile: axForceText, processID: anyPID)

        #expect(writes == 1)
        #expect(posted.isEmpty)
    }
}

/// The re-verification guard right before delegating `.edit(op, .selection)` in a Visual session pinned to AX
/// (architecture `ax-adapter.md`) — closes the destructive path where a bare `Cmd-X` over a range the app
/// re-normalized or clamped cuts **the app's selection**.
/// The predicate reuses the existing self-verification (anchor-side end + pid + non-empty).
struct KeyboardAdapterVisualSelectionEditGuardTests {
    /// Mismatch = honest skip — no post, write or wise memory at all; the state is discarded but the pin survives.
    @Test("A re-verification mismatch is a skip — no side effects, state discarded, pin kept")
    func mismatchSkipsDelegation() {
        nonisolated(unsafe) var writes = 0
        nonisolated(unsafe) var posted: [CGEvent] = []
        nonisolated(unsafe) var changeCountReads = 0
        let tracker = axSession(anchor: 4)
        // The session wise must be noted for the memory path to be observable — a `.selection` edit without a note
        // records nothing anyway, so the assertion below would spin idle (the `recordSelectionEdit` contract).
        let pasteWise = PasteWiseResolver(
            readClipboard: { .charwise },
            readChangeCount: {
                changeCountReads += 1
                return 0
            })
        pasteWise.noteSelectionWise(.charwise)
        // On-screen selection [5, 8) — does not match the anchor-side end (4).
        let adapter = makeAXAdapter(
            axText: focusedText("foo.bar  baz", caret: 5, length: 3),
            pasteWise: pasteWise, visualAnchor: tracker,
            onWrite: { _ in writes += 1 }, collecting: { posted.append($0) })

        adapter.execute([.edit(.delete, .selection)], profile: axProfile, processID: anyPID)

        #expect(posted.isEmpty, "A bare Cmd-X cuts the app's selection — skipping is the answer")
        #expect(writes == 0)
        #expect(changeCountReads == 0, "A skipped edit leaves no wise memory either")
        #expect(tracker.current == nil, "A mismatch discards the state — the existing self-verification contract")
        #expect(tracker.sessionPath == .accessibility, "The pin outlives the state discard")
    }

    /// A read failure is not a discard trigger — only that action is skipped and the state remains. That it is not
    /// `.axUnavailable`, which folds the rest of the execute, is also the decision wording ("mismatch or read failure = honest skip").
    @Test("A re-verification read failure is a skip but keeps the state and the rest of the execute")
    func readFailureSkipsButKeepsState() {
        nonisolated(unsafe) var writes = 0
        nonisolated(unsafe) var posted: [CGEvent] = []
        let tracker = axSession(anchor: 4)
        let adapter = makeAXAdapter(
            axText: nil, visualAnchor: tracker,
            onWrite: { _ in writes += 1 }, collecting: { posted.append($0) })

        adapter.execute(
            [.edit(.delete, .selection), .move(.lineDown)], profile: axProfile,
            processID: anyPID)

        #expect(writes == 0)
        #expect(tracker.current != nil, "A read failure is not a discard trigger")
        #expect(!posted.isEmpty, "The skip is one action — the following delegated motion (j) goes out as is")
    }

    /// Match = delegation as before — `Cmd-X` goes out and the session wise is consumed.
    @Test("A re-verification match is the current delegation as is")
    func matchDelegatesAsBefore() {
        nonisolated(unsafe) var writes = 0
        nonisolated(unsafe) var posted: [CGEvent] = []
        nonisolated(unsafe) var changeCountReads = 0
        let tracker = axSession(anchor: 4)
        // It doubles as a control — this test, with the same wiring, proves with one memory record that the "no memory"
        // assertion of the mismatch test is a valid means of observation.
        let pasteWise = PasteWiseResolver(
            readClipboard: { .charwise },
            readChangeCount: {
                changeCountReads += 1
                return 0
            })
        pasteWise.noteSelectionWise(.charwise)
        let adapter = makeAXAdapter(
            axText: focusedText("foo.bar  baz", caret: 4, length: 3),
            pasteWise: pasteWise, visualAnchor: tracker,
            onWrite: { _ in writes += 1 }, collecting: { posted.append($0) })

        adapter.execute([.edit(.delete, .selection)], profile: axProfile, processID: anyPID)

        #expect(
            posted.map { $0.getIntegerValueField(.keyboardEventKeycode) }
                == [Int64(kVK_ANSI_X), Int64(kVK_ANSI_X)], "Cmd-X delegated as one stroke")
        #expect(posted.allSatisfy { $0.flags.contains(.maskCommand) })
        #expect(writes == 0, "A `.selection` edit is delegation, not an AX write")
        #expect(changeCountReads == 1, "Only an edit whose post is confirmed remembers its wise")
        #expect(tracker.current != nil)
    }

    /// Keyboard sessions are outside the guard — a selection made by posted keys keeps its existing risk level and is
    /// delegated without verification (decision wording "keyboard sessions keep the current behavior").
    @Test("selection edits in a keyboard session do not go through the guard")
    func keyboardSessionBypassesGuard() {
        nonisolated(unsafe) var posted: [CGEvent] = []
        // A mismatch fixture that would have been skipped had the guard fired — yet it must be posted.
        let adapter = makeAXAdapter(
            axText: focusedText("foo.bar  baz", caret: 5, length: 3),
            visualAnchor: VisualAnchorTracker(),
            collecting: { posted.append($0) })

        adapter.execute([.edit(.delete, .selection)], profile: axProfile, processID: anyPID)

        #expect(!posted.isEmpty, "A keyboard session delegates as before")
    }

    /// Crossing with runtime demotion: even when the effective strategy folds to keyboard, the on-screen selection of a pinned session
    /// is still a range AX wrote — the guard's criterion is `sessionPath`, not the effective strategy
    /// (the only destructive axis among pinned-session skips is closed here — complementing the architecture open question).
    @Test("Even after runtime demotion, selection edits in a pinned session go through the guard")
    func demotedPinnedSessionStillGuarded() {
        nonisolated(unsafe) var writes = 0
        nonisolated(unsafe) var posted: [CGEvent] = []
        let tracker = axSession(anchor: 4)
        let autoProfile = ResolvedProfile(AppProfile(strategy: .auto))
        let adapter = makeAXAdapter(
            axText: focusedText("foo.bar  baz", caret: 5, length: 3),
            visualAnchor: tracker,
            onWrite: { _ in writes += 1 }, collecting: { posted.append($0) })

        adapter.execute(
            [.edit(.delete, .selection)], profile: autoProfile, effectiveStrategy: .keyboard,
            processID: anyPID)

        #expect(posted.isEmpty, "The guard's criterion is sessionPath, not the effective strategy")
        #expect(writes == 0)
        #expect(tracker.sessionPath == .accessibility)
    }
}
