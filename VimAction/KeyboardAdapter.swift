//
//  KeyboardAdapter.swift
//  VimAction
//

import Carbon.HIToolbox
import CoreGraphics
import Foundation
import os
import VimActionConfig
import VimEngine

/// The execution adapter of the Keyboard strategy — turns the `VimAction`s the engine emits into
/// synthetic `CGEvent`s and sends them out through `ActionExecutor`.
///
/// **Call it on the post serial queue**: `CGEvent` is non-`Sendable`, so it must be posted in the
/// context that created it (so no value ever crosses isolation), and the tap callback is bound by
/// the lightweight invariant. Hence `nonisolated` for the whole type — it assumes no main
/// isolation.
///
/// It executes the whole v1 vocabulary — motion (`.move`), editing (`.edit`), the Visual selection
/// session, and delegation to native commands (`.openLine`, `.paste`, `.undo`, `.redo`, `.scroll`).
/// An action not yet implemented is **not a failure** — it is skipped quietly with only a DEBUG
/// log. Counting unsupported as failure would let normal rapid typing (e.g. `daw`, for which the
/// mapper returns `nil`) trip the 5-per-second burst counter and turn all interception off. The
/// counter measures "the execution code misbehaving", not "a missing feature".
nonisolated struct KeyboardAdapter: Sendable {
    private let executor: ActionExecutor

    /// The paste-unit check. It remembers the wise of the edits we posted, so it is **a stateful
    /// reference type**, owned solely by the post serial queue. Injected for the same reason as
    /// `ActionExecutor.postEvent` — reading the real pasteboard would make tests depend on **the
    /// developer's clipboard** and turn them nondeterministic.
    private let pasteWise: PasteWiseResolver

    /// Whether the physical positions of the synthetic command keys (`Cmd-Z/X/C/V`) match QWERTY.
    /// Injected for the same reason as `pasteWise` — reading the real value
    /// (`KeyTranslator.hasQwertyCommandKeys`) would make tests depend on the layout of the
    /// developer's machine. A closure because the value changes at runtime with layout switches,
    /// so it must be asked again for every action.
    private let hasQwertyCommandKeys: @Sendable () -> Bool

    /// Reverse lookup table of the key codes that produce `z/x/c/v` in the current layout — the
    /// input for replacing the logical ANSI key codes (6/7/8/9) right before posting on non-QWERTY
    /// layouts. Injected, and a closure, for the same reasons as `hasQwertyCommandKeys`
    /// (`20260806_non-qwerty-command-key-handling.md`).
    private let commandKeyCodes: @Sendable () -> [Character: CGKeyCode]

    /// Reader of the text around the caret — the input that refines stateless sequences. Injected
    /// for the same reason as `pasteWise`: reading real AX would make golden tests depend on
    /// device permissions and the focus state of the developer's machine.
    ///
    /// It has **three** consumers: the `.edit` branch, the Visual session branch and the `.paste`
    /// branch of `mapping`. Editing reads it as a **range predicate**, only when the range asks
    /// about the caret's surroundings (`EditKeyMapper.consultsFocusedText`); Visual reads it as a
    /// **session predicate**, to establish and verify the anchor state; paste reads it only for
    /// the line-end proof of charwise `p` (`pasteConsultsFocusedText`) — motions and undo never
    /// ask, so they make zero AX round trips. If the read fails, only the refinement is given up;
    /// the action still executes.
    private let reader: FocusedTextReader

    /// Anchor state of the Visual session — a stateful collaborator of the same shape as
    /// `pasteWise`, owned solely by the post serial queue. Injected for the same reason too: golden
    /// tests build mid-session states without a device
    /// (`20260805_keyboard-visual-anchor-reanchor-stateless-fallback.md`).
    private let visualAnchor: VisualAnchorTracker

    /// Reader of the viewport's visible line count — the input that refines the scroll
    /// approximation (15/30), and **a separate primitive** from `reader` (the window around the
    /// caret). Injected for the same reason as `reader`. Its only consumer is the `.scroll` branch
    /// of `mapping`, and it is not asked when the profile gives an explicit value for that extent
    /// (`CommandKeyMapper.scrollConsultsViewport`).
    private let viewportReader: ViewportReader

    /// **Window-read seam for the AX write path only** — it reads the same primitive
    /// (`FocusedText`), but differs in two ways: it takes an **element**, not a pid (the same
    /// handle as the write — `AXWindowSnapshot` doc), and its radius is 4096.
    ///
    /// It has two consumers: the AX execution plan branch of `mapping` (not asked at all when the
    /// strategy is not accessibility — keyboard-strategy apps make zero AX round trips through
    /// this path), and **the guard right before delegating `.edit(_, .selection)` in a Visual
    /// session pinned to AX**. The latter goes by `sessionPath`, so it asks **even after a runtime
    /// demotion**, for that one action only — the pinned on-screen selection is a range AX wrote,
    /// so the risk stays regardless of strategy (architecture `ax-adapter.md`).
    private let axWindow: @Sendable (AXUIElement) -> FocusedText?

    /// **Re-read seam for read-back verification only** — reads only the selected range. Why it is
    /// split from `axWindow` is the very reason verification exists: the window snapshot is
    /// memoized once per action, so it holds the value **before the write**, and comparing against
    /// it would turn verification into an ornament that checks itself. So this one has no memo and
    /// is called afresh at every polling interval
    /// (`20260809_ax-writes-position-delegates-commands.md`).
    private let axSelection: @Sendable (AXUIElement) -> NSRange?

    /// The single AX write channel. Injected for the same reason as the readers, plus one more —
    /// writing for real would make tests **edit the developer's actual documents** (`AXWriter`
    /// doc).
    private let writer: AXWriter

    /// Seam for getting the write target element. The real implementation is
    /// `AXRead.focusedElement`, the link through which the 50ms messaging timeout is inherited by
    /// the write path. Injected so tests can produce elements without device AX
    /// (`AXElementSnapshot` doc).
    private let axElement: @Sendable (pid_t) -> AXUIElement?

    /// Execution failure report seam — the path from the post serial queue to
    /// `EventTapController.reportExecutionFailure(at:)`. **Carrying the time as an argument is the
    /// contract**: the counter runs only inside MainActor isolation, so reports take a main hop,
    /// and counting by hop landing time would let reports that land bunched after a main stall
    /// crowd into the 1-second window and trip falsely (`AXWriteEffects.apply` comment).
    ///
    /// The no-op default is the same XCTest defusing as the other injections — the only real
    /// wiring is the controller's `keyboardActionSink`, the only thing that can reach the
    /// controller.
    private let reportExecutionFailure: @Sendable (TimeInterval) -> Void

    /// Report seam for auto-originated `.axUnavailable` — the path from the post serial queue to
    /// the runtime demotion entry point of `AXTrustProber` (`noteAutoAXUnavailable`); the hop is the
    /// controller closure's job. **Carrying the time as an argument is the same contract as
    /// `reportExecutionFailure`** — the demotion counter is a sliding window, so counting by hop
    /// landing time would let reports landing bunched after a main stall crowd into the window and
    /// demote falsely. The pid is the key of the verdict cache (the resolver-sourced `processID`);
    /// the bundleID is the label of the demotion log.
    ///
    /// The no-op default is the same XCTest defusing as the other injections — the only real
    /// wiring is the controller's `keyboardActionSink`.
    private let reportAutoAXUnavailable: @Sendable (pid_t, String?, TimeInterval) -> Void

    /// Seam for capturing failure time. Injected for the same reason as `pasteWise` — reading the
    /// real clock would make tests actually wait out the burst window (1 second).
    private let now: @Sendable () -> TimeInterval

    init(
        executor: ActionExecutor = ActionExecutor(),
        pasteWise: PasteWiseResolver = PasteWiseResolver(),
        hasQwertyCommandKeys: @escaping @Sendable () -> Bool = {
            KeyTranslator.hasQwertyCommandKeys
        },
        commandKeyCodes: @escaping @Sendable () -> [Character: CGKeyCode] = {
            KeyTranslator.commandKeyCodes
        },
        reader: FocusedTextReader = FocusedTextReader(),
        visualAnchor: VisualAnchorTracker = VisualAnchorTracker(),
        viewportReader: ViewportReader = ViewportReader(),
        axWindow: @escaping @Sendable (AXUIElement) -> FocusedText? = {
            FocusedTextReader.read($0, radius: FocusedTextReader.axWindowRadius)
        },
        axSelection: @escaping @Sendable (AXUIElement) -> NSRange? = {
            FocusedTextReader.readSelection($0)
        },
        writer: AXWriter = AXWriter(),
        axElement: @escaping @Sendable (pid_t) -> AXUIElement? = AXRead.focusedElement(ofProcess:),
        reportExecutionFailure: @escaping @Sendable (TimeInterval) -> Void = { _ in },
        reportAutoAXUnavailable: @escaping @Sendable (pid_t, String?, TimeInterval) -> Void = {
            _, _, _ in
        },
        now: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    ) {
        self.executor = executor
        self.pasteWise = pasteWise
        self.hasQwertyCommandKeys = hasQwertyCommandKeys
        self.commandKeyCodes = commandKeyCodes
        self.reader = reader
        self.visualAnchor = visualAnchor
        self.viewportReader = viewportReader
        self.axWindow = axWindow
        self.axSelection = axSelection
        self.writer = writer
        self.axElement = axElement
        self.reportExecutionFailure = reportExecutionFailure
        self.reportAutoAXUnavailable = reportAutoAXUnavailable
        self.now = now
    }

    /// The point where the effects of AX write results are carried out — create **one per execute**,
    /// `apply` it on every write, and `logSummary()` at the end (the lifetime of report folding and
    /// the summary buckets is exactly one execute).
    ///
    /// The point is that the adapter holds the two seams and ties them together here: the effects
    /// type stays pure (it only receives injections), and the adapter remains the only place that
    /// knows the wiring.
    func axWriteEffects(bundleID: String?) -> AXWriteEffects {
        AXWriteEffects(bundleID: bundleID, report: reportExecutionFailure, now: now)
    }

    /// Executes the action sequence produced by one key input.
    ///
    /// **It does not post everything at once but in chunks, asking `isCurrent` between chunks.**
    /// The goal is to let the kill switch, new input or interception off cut off a `1000j`- or
    /// `1000p`-sized burst midway (`ExecutionAbortLatch`), and generation is also deferred per
    /// chunk so 2,000 events are not built in full before posting. The moment `isCurrent` returns
    /// false, **the remainder is not posted.**
    ///
    /// The default `{ true }` means "never abort" — for callers that do not care about aborting
    /// (most tests); the production path always gets it injected by
    /// `EventTapController.keyboardActionSink`.
    ///
    /// `family` is **a snapshot at key-input time** — the controller reads the cache in the callback
    /// and passes it. Reading it late on the post queue might come after focus has moved, and then
    /// an already-decided sequence would be filtered or passed against a different element. The
    /// default `.textArea` is for callers that do not care about the family (most tests) and equals
    /// the fallback default.
    ///
    /// `profile` is a snapshot for the same reason — the controller reads the frontmost app's
    /// profile from its cache in the callback and passes it. The default `.empty` is for callers
    /// that do not care about profiles. `effectiveStrategy` is that profile's strategy **folded**
    /// with the probe verdict, and the folding happens once in the callback for the same reason
    /// (routing does not split in the middle of a burst).
    ///
    /// `processID` alone is **a snapshot, but of a target rather than a value** — below, the text
    /// around the caret is re-read through this pid for every action (lazily). Its timing need is
    /// the opposite of family and profile: earlier actions in the same burst move the caret, so
    /// the selected range is accurate only right before execution. The default `nil` is for
    /// callers that do not care about reading (most tests), and then the reader is never called.
    /// `bundleID` is **neither a value nor a target but a label** — used only to identify the app
    /// in the AX write summary log. Its source is `FrontmostAppGate`, so it can differ from
    /// `processID` (the owner of the focused element), but as a log label that difference does not
    /// break the contract (`DispatchContext.bundleID`).
    func execute(
        _ actions: [VimAction], family: ElementFamily = .textArea,
        profile: ResolvedProfile = .empty, effectiveStrategy: ProfileStrategy? = nil,
        processID: pid_t? = nil, bundleID: String? = nil,
        isCurrent: () -> Bool = { true }
    ) {
        // Pushed out by the next key right after dispatch — post not a single event.
        guard isCurrent() else { return }

        // The only strategy the AX execution plan looks at. `nil` is the default for callers that
        // do not care about strategy (most tests), and for profiles other than `.auto` the result
        // equals the folding (`effectiveStrategy(_:verdict:)` returns an explicit strategy as is).
        let strategy = effectiveStrategy ?? profile.strategy

        // The lifetime of the AX write effects (folding into one report, summary buckets) is **one
        // execute**. It is a `defer` because the early `return`s of the abort paths below must not
        // skip the summary; with no writes the buckets are empty and leave nothing, so the keyboard
        // path pays nothing.
        var effects = axWriteEffects(bundleID: bundleID)
        defer { effects.logSummary() }

        #if DEBUG
        var skippedCount = 0
        var firstSkipped: VimAction?
        var layoutBlockedCount = 0
        var firstLayoutBlocked: VimAction?
        var disabledCount = 0
        var firstDisabled: VimAction?
        #endif
        /// Events held back because they have not yet filled a chunk.
        var pending: [CGEvent] = []
        var pendingStrokes = 0
        var postedChunks = 0

        /// Posts the held-back events. From the second chunk on, an interval goes in front.
        ///
        /// The currency re-check comes **after pacing, right before posting** — if invalidation
        /// arrives while sleeping through the interval, this whole chunk is dropped. With the check
        /// before the sleep, one more chunk would go out **even after** invalidation, and its arrows
        /// would interleave with the user's new keys and corrupt the document (proven on a device —
        /// in dogfooding, the 3ms window showed up as an order inversion exactly one chunk wide).
        /// Returns false = this execution was pushed out — the caller stops at once.
        @discardableResult
        func flush() -> Bool {
            guard !pending.isEmpty else { return true }
            if postedChunks > 0 { Thread.sleep(forTimeInterval: Self.chunkInterval) }
            guard isCurrent() else {
                #if DEBUG
                Logger.eventTap.debug("execution aborted — remainder dropped (posted chunks \(postedChunks, privacy: .public))")
                #endif
                return false
            }
            executor.post(pending)
            pending.removeAll(keepingCapacity: true)
            pendingStrokes = 0
            postedChunks += 1
            return true
        }

        /// Posts one group with **a fixed interval between strokes (down/up pairs)** — pure posting,
        /// with neither latch queries nor chunk intervals. In Notion measurements, a zero-interval
        /// burst could digest neither the Shift extension of a re-anchor nor the arrows of a paste
        /// prefix (a 5ms-per-event probe was entirely normal — confirmed as an interval problem).
        /// A group is atomic, so there is no abort check inside (at most a few strokes × 5ms, so
        /// harmless).
        ///
        /// The first group of the hybrid calls this **directly** — atomic group ④ cannot put a latch
        /// query in front of it. The function is shared so the interval rule cannot diverge between
        /// the two paths.
        func postSpaced(_ events: [CGEvent]) {
            for index in stride(from: 0, to: events.count, by: 2) {
                if index > 0 { Thread.sleep(forTimeInterval: Self.pacedStrokeInterval) }
                executor.post(Array(events[index..<min(index + 2, events.count)]))
            }
        }

        /// Posts a paced group under the chunk-boundary rules — the currency check and abort
        /// contract are the same as `flush`. Returns false = this execution was pushed out — the
        /// caller stops at once.
        func postPaced(_ events: [CGEvent]) -> Bool {
            if postedChunks > 0 { Thread.sleep(forTimeInterval: Self.chunkInterval) }
            guard isCurrent() else {
                #if DEBUG
                Logger.eventTap.debug(
                    "execution aborted — paced group dropped (posted chunks \(postedChunks, privacy: .public))")
                #endif
                return false
            }
            postSpaced(events)
            postedChunks += 1
            return true
        }

        /// **Order seal** before an AX write — first drains the keyboard events of the same execute
        /// that have not been posted yet. Posting returns once delivery is queued, while an AX write
        /// is synchronous all the way into the target app's run loop, so writing with events still
        /// held would invert the on-screen order relative to the action order — the code-side
        /// counterpart of the contract that only "synchronous AX write → post" is race-free.
        /// Returns false = this execution was pushed out — the caller stops at once.
        func sealOrder(before action: VimAction) -> Bool {
            guard flush() else {
                visualAnchor.apply(.discard)
                return false
            }
            #if DEBUG
            // `flush` only resolves **what has not been posted** — the order in which the target
            // app consumes already-posted events versus a synchronous AX write is undetermined (the
            // contract guarantees only "AX write → post"). Every execute is either all AX or all
            // delegation, so this should be unreachable; if it shows, that premise is broken.
            if postedChunks > 0 {
                Logger.eventTap.debug(
                    "AX write comes after a delegated post — consumption order not guaranteed: \(String(describing: action), privacy: .public)"
                )
            }
            #endif
            return true
        }

        // The viewport snapshot is **once per execute** — the per-action regeneration contract
        // (`FocusedTextSnapshot`) exists because earlier actions move the caret, but the viewport
        // height does not change during a burst, so re-reading per action only multiplies cost
        // for zero gain (`3Ctrl-f` is replicated by the engine into 3 actions). Creating it alone
        // does not call AX (lazy).
        let viewport = ViewportSnapshot(processID: processID, reader: viewportReader)

        for action in actions {
            // A new snapshot per action — earlier actions moved the caret, so inheriting the
            // previous action's read would compute with stale offsets. Creating it alone does not
            // call AX (lazy).
            let text = FocusedTextSnapshot(processID: processID, reader: reader)
            // The element and read of the AX path are also lazy and memoized once per action. The
            // element always goes through `AXRead.focusedElement`, so it inherits the 50ms cap,
            // and the window read receives that **same handle**, so the element cannot diverge
            // from the write that follows. Creating these alone does not call AX, so
            // keyboard-strategy apps make zero round trips.
            let axTarget = AXElementSnapshot(processID: processID, acquire: axElement)
            let axText = AXWindowSnapshot(element: axTarget, read: axWindow)
            // The layout is also snapshotted once per action — the gate (mapping) and the
            // substitution (right before posting) must read the same value, so a layout switch in
            // between cannot open a window where "the gate passed but the table has no entry". On
            // QWERTY the table is not read (the substitution itself is skipped).
            let layout = LayoutSnapshot(
                isQwerty: hasQwertyCommandKeys(), commandKeyCodes: commandKeyCodes)
            let groups: [[KeyStroke]]
            let paced: Bool
            switch mapping(
                for: action, family: family, profile: profile, strategy: strategy,
                bundleID: bundleID, text: text, axText: axText, viewport: viewport,
                layout: layout) {
            case .ax(let range, let visual):
                // ① Order seal (see the `sealOrder` comment above).
                guard sealOrder(before: action) else { return }
                // ② The abort latch once more **right before the destructive write** — the AX path
                //    has no chunks, so the query points become "between actions + right before the
                //    write", finer than the keyboard 8-stroke chunks.
                guard isCurrent() else {
                    #if DEBUG
                    Logger.eventTap.debug(
                        "execution aborted — AX write dropped: \(String(describing: action), privacy: .public)")
                    #endif
                    return
                }
                // ③ A failure **before** the write (no element, read failure, failing the up-front
                //    bounds check) is neither a report nor a fallback but a **skip** — execution was
                //    never attempted. Folding the rest of that execute along with it rests on the same
                //    grounds as the "first unsupported, first failure" structural rule: within one
                //    key input this failure is not transient, and without folding, `100j` would hold
                //    the post queue for 100×50ms.
                //    (See the `provenTarget` comment below — the memo, bounds proof and failure
                //    logs live there.)
                guard let target = Self.provenTarget(
                    range, element: axTarget, window: axText, action: action)
                else { return }
                // ④ `written` does not decide the flow — the caller looks at the outcome and stops.
                //    Stopping on everything but `.success` structurally guarantees "at most one
                //    execution failure report per key input", and also keeps synchronous round trips
                //    from multiplying in unsupported or contended apps.
                guard written(target, action: action, effects: &effects) == .success else {
                    return
                }
                // ⑤ The confirming side effects come **after a successful write**. Non-Visual
                //    actions are `.unchanged`, so a no-op; there is no read-back verification because
                //    this case posts nothing afterwards — the real line of defense is the
                //    self-verification of the next action's read.
                confirmVisual(action, update: visual, path: .accessibility)
                continue
            case .axUnavailable:
                // If auto sent this execution to AX (originally auto — for mapping to return
                // `.axUnavailable`, the folded value accessibility is guaranteed), this skip is a
                // signal against the verdict and observation data to be collected after the fact in
                // release builds (observation ② — the verdict data for the default-switch gate). The
                // source label ("auto routing") of the always-on `.notice` keeps it distinguishable,
                // even after the fact, from skips under an explicit accessibility — those are the
                // user's instruction, so there is no verdict to demote, and they stay in the current
                // DEBUG summary (wording forbids mixing in either direction). The whole execute is
                // folded, so at most one per key input — this one line is itself the summary, so no
                // `AXWriteEffects` bucket is added. The time is captured on the post queue (the
                // `reportExecutionFailure` precedent — counting by hop landing time would let
                // bunched landings demote falsely).
                if profile.strategy == .auto, let processID {
                    Logger.eventTap.notice(
                        "AX path skipped (no element or read) — auto routing, rest of execute folded [\(bundleID ?? "unknown app", privacy: .public)]: \(String(describing: action), privacy: .public)"
                    )
                    reportAutoAXUnavailable(processID, bundleID, now())
                } else {
                    #if DEBUG
                    Logger.eventTap.debug(
                        "AX path skipped — no focused element or read, rest of execute folded too: \(String(describing: action), privacy: .public)"
                    )
                    #endif
                }
                return
            case .hybrid(let range, let mapped, let pacedGroups):
                // The hybrid also posts a delegated group, so the substitution uses the same place
                // and the same `LayoutSnapshot` as `.groups` (the TOCTOU seal between gate and
                // substitution is inherited as is).
                guard let substituted = Self.substituted(mapped, layout: layout, action: action),
                    let delegated = substituted.first
                else {
                    visualAnchor.apply(.discard)
                    continue
                }
                // ① Order seal — same place and same reason as `.ax`.
                guard sealOrder(before: action) else { return }
                // ② The abort latch applies **only up to right before the prefix write**. From here
                //    through the posted group is atomic group ④, with no query — cut off in between,
                //    the AX selection would linger on screen and the next Normal `x` would cut it out
                //    whole.
                guard isCurrent() else {
                    #if DEBUG
                    Logger.eventTap.debug(
                        "execution aborted — hybrid prefix dropped: \(String(describing: action), privacy: .public)")
                    #endif
                    return
                }
                guard let target = Self.provenTarget(
                    range, element: axTarget, window: axText, action: action)
                else { return }
                // ③ **Pull CGEvent creation ahead of the write.** Writing only the prefix when the
                //    group cannot be built opens exactly that window of a lingering selection — the
                //    second half of the same decision.
                guard let delegatedEvents = Self.events(for: delegated) else {
                    Logger.eventTap.error(
                        "CGEvent creation failed — action dropped without the prefix write: \(String(describing: action), privacy: .public)"
                    )
                    continue
                }
                // ④ The prefix write — failure handling is the same as `.ax` (no fallback, rest of
                //    the execute aborted).
                guard written(target, action: action, effects: &effects) == .success else {
                    return
                }
                // ⑤ Read-back verification — the destructive step goes out only if the written range
                //    landed. A failure is not a report but a no-op + aborting the rest of the execute
                //    (the write was `.success`, and the destruction was not attempted yet).
                guard verifiedSelection(target.element, matches: target.range) else {
                    effects.noteVerifyMismatch(action: action)
                    return
                }
                // ⑥ Post straight away **without a latch query** — atomic group ④. Only the stroke
                //    interval follows the same rule as `.groups` (a paced group of 2+ strokes =
                //    `[Return, Cmd-V]` of `.paste` — apps that lose the first key in a zero-interval
                //    burst were measured).
                if pacedGroups, delegated.count >= 2 {
                    postSpaced(delegatedEvents)
                } else {
                    executor.post(delegatedEvents)
                }
                postedChunks += 1
                // Remember the wise **after the post has actually gone out**. In `.groups`, a
                // confirmed mapping was close to a confirmed post, but the hybrid has several
                // designed failure steps in between (verification mismatch and so on), so recording
                // at mapping time would leave the wise of an edit that never went out — and if one
                // external copy afterwards makes the delta exactly 1, `p` would be misjudged from
                // that memory. Hybrids that are not edits (`.openLine`, `.paste`) have no side
                // effect, so this is a no-op for them.
                recordEditWise(for: action)
                // From the second group on, nothing is atomic — they fall through to **the same
                // chunk and pacing loop** as `.groups` (the remaining `Cmd-V`s of `.paste`). With
                // only one group the array is empty and the loop simply passes.
                groups = Array(substituted.dropFirst())
                paced = pacedGroups

            case .groups(let mapped, let pacedGroups):
                guard let substituted = Self.substituted(mapped, layout: layout, action: action)
                else {
                    visualAnchor.apply(.discard)
                    continue
                }
                groups = substituted
                paced = pacedGroups
            case .unsupported:
                #if DEBUG
                skippedCount += 1
                if firstSkipped == nil { firstSkipped = action }
                #endif
                continue
            case .skipped:
                continue
            case .layoutBlocked:
                #if DEBUG
                layoutBlockedCount += 1
                if firstLayoutBlocked == nil { firstLayoutBlocked = action }
                #endif
                continue
            case .disabledByProfile:
                #if DEBUG
                disabledCount += 1
                if firstDisabled == nil { firstDisabled = action }
                #endif
                continue
            }

            // Visual `y` emits `[.edit(.yank, .selection), .clearSelection]` together. If the gap
            // between them is cut, **a live selection carries over into Normal**, and Normal `x`
            // (`Shift-→, Cmd-X`) cuts it out whole. So no flush happens while this action is being
            // processed, and the hold extends only up to **the first boundary of the next action**
            // (the decision must be made on entering the action — set after the action is fully
            // processed, the cut would already have happened inside it).
            let holdsNextAction = Self.isSelectionEdit(action)

            for group in groups {
                // All-or-nothing per group — if CGEvent creation fails for even one stroke, the
                // whole group is dropped. In editing, a partial sequence becomes a destructive run
                // where "Cmd-X goes out with the selection off" (skip-and-continue was harmless back
                // when only motions ran, costing one missed stroke). For every action except
                // `.paste`, a group is the whole action, so the meaning is the same.
                guard let groupEvents = Self.events(for: group) else {
                    // Unlike the unsupported skip (DEBUG), this is a real anomaly, so always log it.
                    Logger.eventTap.error(
                        "CGEvent creation failed — action dropped: \(String(describing: action), privacy: .public)")
                    // If the Visual state of an action that was never posted remained, it could pass
                    // verification falsely while out of step with the screen — the re-anchor `.set`
                    // is exactly that spot (an entry-style selection happens to match the new
                    // `pinnedEnd`). Discard = stateless demotion, so the safe direction.
                    visualAnchor.apply(.discard)
                    continue
                }
                // A paced group is posted alone, not mixed with pending, with an interval between
                // strokes — what was held back is drained first to keep order. A 1-stroke group has
                // no interval at all, so it takes the normal path.
                if paced, group.count >= 2 {
                    guard flush(), postPaced(groupEvents) else {
                        // Same reason as the flush failure below — the state of Visual actions
                        // carried in a dropped post must not remain.
                        visualAnchor.apply(.discard)
                        return
                    }
                    continue
                }
                pending.append(contentsOf: groupEvents)
                pendingStrokes += group.count
                // Never split an atomic group — boundaries come only **between** groups.
                guard pendingStrokes >= Self.chunkStrokes, !holdsNextAction else { continue }
                guard flush() else {
                    // Same reason as the CGEvent failure above — the state of Visual actions
                    // carried in a dropped chunk must not remain.
                    visualAnchor.apply(.discard)
                    return
                }
            }
        }

        // If the last chunk is dropped by an abort, drop the state of the Visual actions in it too
        // (same as above).
        if !flush() { visualAnchor.apply(.discard) }

        #if DEBUG
        // Count repetition (`1000u`, Visual `1000j`, etc.) can produce hundreds to a thousand
        // actions, so fold them into one summary. The summary uses only the count and the first
        // one, so the actions themselves are not accumulated.
        if let first = firstSkipped {
            // Logging the family alongside is the point — the gate check of step 4 is an
            // exhaustive review of this log, and if filtering skips (family `.nonText`/`.textField`)
            // mixed with genuinely unimplemented ones, a reviewer would read implemented
            // vocabulary as unimplemented.
            Logger.eventTap.debug(
                "unsupported action skipped ×\(skippedCount, privacy: .public) [\(String(describing: family), privacy: .public)]: \(String(describing: first), privacy: .public)"
            )
        }
        if let first = firstLayoutBlocked {
            // Why this is a separate summary from unsupported: see the Mapping.layoutBlocked
            // comment.
            Logger.eventTap.debug(
                "non-QWERTY layout skipped ×\(layoutBlockedCount, privacy: .public): \(String(describing: first), privacy: .public)"
            )
        }
        if let first = firstDisabled {
            // Why this is counted separately from unsupported and layout: see the
            // Mapping.disabledByProfile comment — skips created by user config must not read as
            // unimplemented.
            Logger.eventTap.debug(
                "profile disable skipped ×\(disabledCount, privacy: .public) [\(profile.name ?? "profile", privacy: .public)]: \(String(describing: first), privacy: .public)"
            )
        }
        #endif
    }

    /// The number of keystrokes in one chunk (a stroke = a keyDown+keyUp pair, so twice as many
    /// events).
    ///
    /// This value and `chunkInterval` are **dogfooding tunables** — smaller aborts faster, larger
    /// shortens the total time of a burst.
    ///
    /// Splitting into chunks is the adapter's job, not `ActionExecutor.post`'s — only the adapter
    /// knows atomic groups and action boundaries, and leaving the post primitive untouched keeps
    /// the marker audit point narrow. A low count cap for `.paste` alone was rejected — silently
    /// reducing the number of pastes yields a "wrong result" with different document content,
    /// which is worse than the "slow result" the chunks and the abort latch deal with.
    private static let chunkStrokes = 8

    /// The interval put in front of each chunk from the second chunk on.
    ///
    /// The delay is **what makes aborting possible**: `CGEvent.post` only queues delivery and
    /// returns at once, while the consuming side is the target app, so without an interval
    /// thousands of events would be handed over within tens of ms, leaving no remainder to cut
    /// (step 0 measurement: the kill switch fired at once, but events already posted were drained
    /// to the end). The first chunk goes out without delay, so everyday input (1–3 strokes) stays
    /// as responsive as before. Blocking the post serial queue is itself the throttle; a new key
    /// only raises the latch in the tap callback and queues up behind.
    private static let chunkInterval: TimeInterval = 0.002

    /// The interval between strokes of a paced multi-stroke group (Visual refinement, paste prefix,
    /// single-chunk edit) — a dogfooding tunable (Notion measurement: 5ms confirmed sufficient,
    /// minimum not explored). Unlike `chunkInterval`, it is not an abort device but **time for the
    /// target app to digest what each stroke means (collapse, motion → Shift extension, Cmd-V,
    /// Cmd-C)**.
    private static let pacedStrokeInterval: TimeInterval = 0.005

    /// The edit-group pacing check — **only edit groups that fit in a single chunk** are paced.
    ///
    /// In an edit group, the meaning of the operator (`Cmd-X`/`Cmd-C`) depends on the landing of
    /// the preceding selection strokes, and the yank collapse `←` in turn on the landing of
    /// `Cmd-C` — in a Notion zero-interval burst, if the operator is processed before the selection
    /// lands, the app's own semantics "`Cmd-C`/`Cmd-X` with no selection = copy/cut the whole
    /// block" kick in (`y$` dogfooding measurement — the same weakness and the same remedy as the
    /// re-anchor and the paste prefix). Count bursts (`500x` = a single group of 501 strokes) stay
    /// outside pacing per the "keep count-burst timing as is" constraint — the boundary reuses the
    /// chunk width.
    static func editGroupPaced(strokeCount: Int) -> Bool {
        strokeCount <= chunkStrokes
    }

    /// Polling interval of read-back verification — a dogfooding tunable.
    ///
    /// In Notion, applying an `AXSelectedTextRange` write is **asynchronous** even after it returns
    /// `.success`, so a read-back gives the stale value for up to ~6ms and converges around ~10ms
    /// (session 0 measurement). A design with one immediate read would make every edit in that
    /// app a permanent false skip.
    private static let readbackPollInterval: TimeInterval = 0.002

    /// Total cap of read-back verification — a 3–4× margin over the measured ~10ms convergence.
    /// Reaching it = verification failure.
    ///
    /// It is not shared with `AXRead.messagingTimeout` (50ms) because the meaning differs — that one
    /// is a breaker for pathological stalls, this one waits out the apply delay of a normal app
    /// (`20260809_ax-writes-position-delegates-commands.md`).
    private static let readbackVerifyTimeout: TimeInterval = 0.040

    /// Whether the prefix write landed — **convergence polling of a fresh, selection-only re-read**.
    ///
    /// The first re-read goes out without delay, so in apps that are immediately consistent
    /// (measured in TextEdit) polling costs nothing. Not using the window snapshot
    /// (`AXWindowSnapshot`) memo is the reason this function exists — that value is from **before**
    /// the write, so comparing against it would check itself.
    ///
    /// The cap check uses the `now` seam, so **to reproduce reaching the cap in a test, inject a
    /// `now` that advances** (production `systemUptime` always advances). The converging and
    /// immediately-matching paths never look at the time.
    private func verifiedSelection(_ element: AXUIElement, matches range: NSRange) -> Bool {
        let deadline = now() + Self.readbackVerifyTimeout
        while true {
            if axSelection(element) == range { return true }
            guard now() < deadline else { return false }
            Thread.sleep(forTimeInterval: Self.readbackPollInterval)
        }
    }

    /// The element the prefix or caret write aims at, and the range that **passed the up-front
    /// bounds check**.
    ///
    /// `window` is memoized, so asking again here returns **the very read the range was computed
    /// from** — a separate read would base the up-front check on a different document state than
    /// the range, making it an ornament rather than a defense. The element or read being `nil` here
    /// is impossible on the normal path (the plan already passed both, and both are memoized) — the
    /// optionals are a form the types require, not a branch. The one real branch left is the
    /// bounds proof, and failing it signals that our computation went wrong, so unlike the
    /// unsupported skip (DEBUG) it is always logged.
    private static func provenTarget(
        _ range: NSRange, element: AXElementSnapshot, window: AXWindowSnapshot, action: VimAction
    ) -> (element: AXUIElement, range: NSRange)? {
        guard let handle = element.value(), let focused = window.value(),
            let proven = AXWriteOutcome.provenWriteRange(
                range, characterCount: focused.characterCount)
        else {
            Logger.eventTap.error(
                "AX write range proof failed — skipped [\(range.location, privacy: .public), \(range.upperBound, privacy: .public)): \(String(describing: action), privacy: .public)"
            )
            return nil
        }
        return (handle, proven)
    }

    /// The single substitution step right before posting — only on non-QWERTY layouts, replaces
    /// the logical ANSI command key codes (6/7/8/9) with the reverse-lookup key codes of the
    /// current layout. Skipping it on QWERTY is the proof that current bytes stay identical.
    ///
    /// **Both `.groups` and `.hybrid` going through the same function is the contract** — the
    /// operator group of a hybrid is also `Cmd-X`/`Cmd-C` and needs substitution, and with a
    /// separate copy per branch one side would silently be left out.
    ///
    /// `nil` = drop the action. It is unreachable on the normal path, since the gate has already
    /// checked the required characters (the layout snapshot is shared with the gate), but ANSI
    /// codes going out unchanged on non-QWERTY is the very risk of this axis, so it is dropped
    /// all-or-nothing just like a CGEvent creation failure.
    private static func substituted(
        _ groups: [[KeyStroke]], layout: LayoutSnapshot, action: VimAction
    ) -> [[KeyStroke]]? {
        if layout.isQwerty { return groups }
        guard let rewritten = rewritten(groups, using: layout.commandKeyCodes) else {
            Logger.eventTap.error(
                "reverse-lookup substitution failed — action dropped: \(String(describing: action), privacy: .public)")
            return nil
        }
        return rewritten
    }

    /// One AX write — the channel call and applying its effects must sit **in one place** for
    /// `.ax` and `.hybrid` to share the same audit path (classification, reporting and summary
    /// buckets can never change on only one side).
    ///
    /// It does not decide the flow — the caller looking at the outcome and stopping is exactly
    /// the contract of `AXWriteEffects.apply`.
    private func written(
        _ target: (element: AXUIElement, range: NSRange), action: VimAction,
        effects: inout AXWriteEffects
    ) -> AXWriteOutcome {
        let outcome = AXWriteOutcome.classify(
            writer.writeSelectedTextRange(target.element, target.range))
        effects.apply(outcome, action: action)
        return outcome
    }

    /// Remembers the wise of what this edit leaves on the clipboard — the place that keeps a
    /// following `p` from relying on the trailing-newline heuristic (which is wrong differently
    /// per app).
    ///
    /// **The call timing is the contract: after the post is confirmed.** If a skipped edit left a
    /// memory, a `p` after one external copy would be misjudged with that wise (the delta-1 rule
    /// cannot self-heal in that case). For delegation (`.groups`), a confirmed mapping is a
    /// confirmed post, so it is called right there; the hybrid has failure steps in between
    /// (prefix write, read-back verification), so it is called **after the actual post**.
    private func recordEditWise(for action: VimAction) {
        guard case .edit(let op, let range) = action else { return }
        if case .selection = range {
            // The content wise is decided by the session, not the range — change also cuts the
            // selection as is (no line-keeping rounding as in cc), so the session wise is the
            // content.
            pasteWise.recordSelectionEdit()
        } else if let wise = Self.contentWise(op, range) {
            pasteWise.recordEdit(wise)
        }
    }

    /// The CGEvents of one atomic group. `nil` if creating even one fails — no partial sequence is
    /// emitted.
    private static func events(for strokes: [KeyStroke]) -> [CGEvent]? {
        var events: [CGEvent] = []
        events.reserveCapacity(strokes.count * 2)
        for stroke in strokes {
            guard
                let down = CGEvent(
                    keyboardEventSource: nil, virtualKey: stroke.keyCode, keyDown: true),
                let up = CGEvent(
                    keyboardEventSource: nil, virtualKey: stroke.keyCode, keyDown: false)
            else {
                return nil
            }
            // For an event with a nil source, the default flags are **the actual modifier state at
            // execution time**, so assigning them is mandatory, not optional — keys the user is
            // holding would leak in. An app channel that reads the global modifier state on its own
            // (`CGEventSource.flagsState` and the like) did not reproduce when measured on
            // 2026-07-26 in Notion and TextEdit with `$`, `G` and `A` while holding Shift. Cleaning
            // up by releasing and re-pressing the physical Shift with synthetic flags-changed events
            // was rejected as an invasive hack that makes the whole system misread modifiers. If a
            // motion actually turning into a selection through the global-state channel is
            // observed, revisit it for that app and symptom.
            down.flags = stroke.flags
            up.flags = stroke.flags
            events.append(down)
            events.append(up)
        }
        return events
    }

    /// Whether this is an edit on a selection already on screen — it must not be split from the
    /// `clearSelection` that follows. Not putting an exhaustive switch on `VimAction` is the same
    /// contract as the mappers.
    private static func isSelectionEdit(_ action: VimAction) -> Bool {
        guard case .edit(_, .selection) = action else { return false }
        return true
    }

    /// The mapping result of one action. **Splitting skips into two kinds is the point** — the
    /// release gate check of step 4 is "an exhaustive review of the unsupported-skip log", so if a
    /// supported case with nothing to do for this input were counted as unsupported, a reviewer
    /// would read that vocabulary as unimplemented.
    private enum Mapping {
        /// The list of **atomic groups**. Chunk boundaries can come only between groups — most
        /// actions are one group (the whole action), and only `.paste` comes split by its count.
        ///
        /// `paced` is true only for **Visual refinement groups, `.paste` and single-chunk edit
        /// groups** — a fixed interval goes between the strokes of a multi-stroke group (Notion
        /// measurement: a zero-interval burst digested neither the Shift extension of a re-anchor
        /// nor the arrows of a paste prefix, and a `Cmd-C` before the selection landed became a
        /// copy of the whole block. At 5ms per event everything was normal — confirmed as an
        /// interval problem). Edits are cut at the chunk width (`editGroupPaced`) to keep scrolling
        /// (single arrow groups — up to 200 strokes when derived from the viewport), fallback
        /// count repetition (`500x`) and count bursts as they are, timing included.
        /// Scrolling stays unpaced because the failure direction of a drop is "scrolled less",
        /// which is harmless.
        case groups([[KeyStroke]], paced: Bool)
        /// **AX write plan** — the range to write to `AXSelectedTextRange` (a caret when the length
        /// is 0).
        ///
        /// Being a sibling case of `.groups` (delegation) is the code-side shape of "a single
        /// execution driver": it shares the execute loop (abort latch, snapshots, summary logs),
        /// the three gates and the side effects as they are, and diverges **only inside the action
        /// branch**. "The AX adapter calls the keyboard adapter" (an unaudited second entry point)
        /// and "the dispatcher splits adapters per action" (splitting the per-execute contract)
        /// were both rejected (`20260809_ax-writes-position-delegates-commands.md`).
        ///
        /// Having no `paced:` is also the contract — an AX write is not a synthetic event and has
        /// no drop mode, so it is not subject to pacing, and `paced` remains a delegation-only
        /// property.
        ///
        /// `visual` is the state change of the Visual session (`.unchanged` for other actions). It
        /// cannot be applied at mapping time, so it rides along here — it is confirmed only **after
        /// the write returns `.success`**, and there are several designed failure steps in between
        /// (element, bounds proof, the write itself), so applying at mapping time would leave the
        /// side of an action that never went out (the same trap that moved `recordEditWise` after
        /// the post in the hybrid).
        case ax(NSRange, visual: VisualAnchorUpdate)
        /// **Hybrid** — an AX range/caret prefix write + delegated posted groups. Edits (delete,
        /// change, yank), `.openLine` and `.paste` share this case.
        ///
        /// **There is no abort query between the prefix write (with read-back verification) and
        /// the first posted group** — atomic group ④. Cut off in between, the edit's AX selection
        /// would linger on screen, and the next Normal `x` (`Shift-→, Cmd-X`) would cut it out
        /// whole. `.openLine` and `.paste`, whose prefix is only a caret move, follow the same
        /// rule — splitting per action would turn ④ into a table and gain only one stroke's worth of
        /// responsiveness, and cutting in between followed by a corrective post breaks the meaning
        /// of an abort, "drop the remainder".
        ///
        /// **Only the first group is atomic** — from the second group on, groups take **the same
        /// chunk and pacing path** as `.groups`. The only action with several groups is `.paste`
        /// (`1000p` = 1,000 strokes of `Cmd-V`), and the reason is the same as for `.groups`:
        /// posting it all at once leaves the abort latch no gap to cut in.
        ///
        /// `paced` means the same as in `.groups` (an interval between strokes of 2+-stroke
        /// groups). The only place it takes effect is the single `[Return, Cmd-V]` group of
        /// `.paste` — the other paste groups are single strokes, outside the pacing rule — but
        /// that is exactly where the Notion zero-interval burst weakness reproduces; edits and
        /// openLine are `false`, so the timing confirmed in session 2 stays as is.
        case hybrid(NSRange, [[KeyStroke]], paced: Bool)
        /// The AX path, but **a step before the write attempt** failed — the focused element is not
        /// exposed, or the read timed out.
        ///
        /// A skip, neither a report nor a fallback (execution was not attempted). It is kept apart
        /// from `.skipped` because the flow differs: this one **also folds the rest of the
        /// execute** — within one key input this failure is not transient (apps like Slack that
        /// never expose the element are typical), and without folding, `100j` would hold the post
        /// queue for 100×50ms. The pre-write counterpart of the "skip the remainder at the first
        /// unsupported or first failure" structural rule.
        case axUnavailable
        /// The mapper returned `nil` — this vocabulary is not implemented yet. Counted in the
        /// summary log.
        case unsupported
        /// Supported, but nothing to post this time. **Its own log was already written** at the
        /// place that knows the reason.
        case skipped
        /// Supported, but held back because the current layout is non-QWERTY. Counted separately
        /// from unsupported — mixed together, a gate reviewer would read implemented vocabulary as
        /// unimplemented (the same rule as splitting the two skip kinds).
        case layoutBlocked
        /// Supported, but this app's profile turned it off (a motion disable or an `actions:`
        /// disable). Counted separately from unsupported — if a "no action" created by user config
        /// read as unimplemented, both diagnosing config typos and the gate review would go
        /// wrong.
        case disabledByProfile
    }

    /// Layout state fixed while one action is processed — the gate (`mapping`) and the
    /// substitution (right before posting) reading the same value is the contract. Read
    /// separately, a layout switch in between would open a window where the gate passed but the
    /// substitution table has no entry.
    private struct LayoutSnapshot {
        let isQwerty: Bool
        let commandKeyCodes: [Character: CGKeyCode]

        init(isQwerty: Bool, commandKeyCodes: () -> [Character: CGKeyCode]) {
            self.isQwerty = isQwerty
            // On QWERTY the substitution is skipped, so there is no reason to read the table.
            self.commandKeyCodes = isQwerty ? [:] : commandKeyCodes()
        }
    }

    /// Replaces the logical ANSI command key codes (6/7/8/9 = Z/X/C/V) with the reverse-lookup
    /// key codes. Flags are kept — the `Shift-Cmd` of redo rides on the new key code of z as is.
    ///
    /// There is no way for 6/7/8/9 to appear in a sequence with a meaning other than a command
    /// key: the only other keys we synthesize are arrows, Return and function keys, and the
    /// profile stroke vocabulary (`ConfigKey`) also excludes character keys — a fact that
    /// `KeyboardAdapterLayoutGateTests` pins over every mapper's output.
    ///
    /// `nil` = a key code to substitute is missing from the table — the caller drops the whole
    /// action (a partial substitution is a destructive run of the partial-sequence kind, with ANSI
    /// codes going out unchanged on non-QWERTY).
    private static func rewritten(
        _ groups: [[KeyStroke]], using codes: [Character: CGKeyCode]
    ) -> [[KeyStroke]]? {
        var result: [[KeyStroke]] = []
        result.reserveCapacity(groups.count)
        for group in groups {
            var strokes: [KeyStroke] = []
            strokes.reserveCapacity(group.count)
            for stroke in group {
                guard let character = Self.logicalCommandKeyCharacters[stroke.keyCode] else {
                    strokes.append(stroke)
                    continue
                }
                guard let keyCode = codes[character] else { return nil }
                strokes.append(KeyStroke(Int(keyCode), stroke.flags))
            }
            result.append(strokes)
        }
        return result
    }

    /// Logical ANSI command key code → expected character. The only correspondence table that the
    /// substitution and the gate (`requiredCommandCharacters`) refer to.
    private static let logicalCommandKeyCharacters: [CGKeyCode: Character] = [
        CGKeyCode(kVK_ANSI_Z): "z", CGKeyCode(kVK_ANSI_X): "x",
        CGKeyCode(kVK_ANSI_C): "c", CGKeyCode(kVK_ANSI_V): "v",
    ]

    /// Action → keystrokes to synthesize.
    ///
    /// Not putting an exhaustive switch on `VimAction` is the contract — when the engine gains
    /// cases, the fallback absorbs them, so the adapter does not collapse with compile errors.
    ///
    /// Why the fallback is `@unknown default:` rather than a bare `default:`: with all 11 kinds of
    /// the v1 vocabulary filled in, a bare `default:` is unreachable, so the compiler warns that it
    /// "will never be executed", and that warning, unaware of the contract, invites deleting it.
    /// `@unknown default:` keeps the runtime absorption while removing that warning, and when cases
    /// are added it points here **with a warning, not an error** — "never collapsing, but never
    /// silent either" is what this contract wanted in the first place.
    ///
    /// It is not `static` because `.paste` uses the injected clipboard read.
    ///
    /// `text` is read in **three** places below: the `.edit` branch, the Visual session branch and
    /// the `.paste` branch — without asking there is no AX round trip (lazy). `viewport` is read
    /// only by the `.scroll` branch — a separate primitive, so it differs from `text` in both reader
    /// and lifetime (once per execute).
    private func mapping(
        for action: VimAction, family: ElementFamily, profile: ResolvedProfile,
        strategy: ProfileStrategy, bundleID: String?, text: FocusedTextSnapshot,
        axText: AXWindowSnapshot, viewport: ViewportSnapshot, layout: LayoutSnapshot
    ) -> Mapping {
        // Starting a new Visual session forgets the old session's wise **ahead of the gates** —
        // notes are gated on post confirmation, so this closes the hole where a `.selection` edit
        // after a filtered begin (`.nonText`, `.unresolved`) would be recorded with the previous
        // session's wise. Forgetting is not recording, so it does not break the "gates come before
        // side effects" contract (the conservative direction — if wrong, it only falls back to the
        // heuristic).
        if case .beginSelection = action {
            pasteWise.forgetSelectionWise()
            // **The new session's path is forgotten here too.** Pinning happens after
            // confirmation (`confirmVisual`), but paths that pick the AX branch and then fail before
            // it (element or read failure, bounds-proof failure, write failure) never reach
            // confirmation — without forgetting, **a session that never became AX would inherit the
            // old pin** and every remaining extension would be skipped (nothing was written, so a
            // keyboard fallback is safe here). Forgetting is not recording, so for the same reason
            // as `forgetSelectionWise` above it comes ahead of the gates.
            visualAnchor.pin(.keyboard)
        }
        // The `actions:` disable check comes **ahead of every gate and side effect** — an action
        // the user turned off must not leave side effects such as `recordEdit` or a clipboard read
        // either (the same rule as the filter gate coming before side effects), and it must be
        // classified as `.disabledByProfile`, not unsupported.
        if let configAction = Self.configAction(for: action),
            profile.actionOverrides[configAction] == .disabled {
            return .disabledByProfile
        }
        // The effective family of force-text — the substitution reaches **only the keyboard
        // execution side**: the filter gate below, the mapper calls and the entry point of the
        // hybrid's delegated part look at this value, while `usesAXWrite` and the family checks
        // of the AX branches **keep the original `family`** — if the substitution leaked into AX,
        // AX range writes would go out to non-text elements and the `.unresolved` window (holding
        // back risky vocabulary) would be breached. AX demotion (`.nonText`, `.unresolved` →
        // keyboard) and the keyboard fall-through of an `unproven` delegation are sequential
        // fall-throughs within the same mapping call, so they inherit this value naturally —
        // force-text is the user's instruction "do not trust this app's role reports", so it
        // applies consistently whichever path keyboard execution arrives by (architecture
        // `keyboard-adapter.md`).
        let effectiveFamily =
            profile.keyboardFamily == .forceText ? ElementFamily.textArea : family
        // Non-text filtering happens **in this one place** — there are three reasons it is the
        // adapter rather than the mappers, and all three come down to "the gate must come before
        // side effects":
        //   ① `.move` has no family (motions being family-agnostic is the contract).
        //   ② `.edit` below remembers the wise via `recordEdit` once the post is confirmed —
        //      remembering an edit that will never be posted would pollute the wise of a
        //      following `p`.
        //   ③ `.paste` below reads the clipboard before calling the mapper — in the reverse order,
        //      filtering would be miscounted as "no text on the clipboard" (`.skipped`) and the
        //      distinction between the two skip kinds would collapse.
        guard Self.survivesFilterGate(action, family: effectiveFamily) else { return .unsupported }
        // Non-QWERTY layout gate — looks only at actions that synthesize ANSI **character** key
        // codes. The mappers emit ANSI constants as logical key codes and the target app
        // reinterprets them in the active layout, so without substitution the `Cmd-Z` of `u`
        // becomes `Cmd-W` on AZERTY (close window — data loss). On non-QWERTY, an action passes
        // if the characters it needs are in the reverse lookup table (the substitution right
        // before posting handles it — `execute`), and is held back as before if it needs a
        // character that cannot be found (the last line of defense). Actions using only arrows and
        // Return (motions, scrolling, openLine, selection) need no characters and pass. For the
        // same reason as the filter gate, it comes before side effects (`recordEdit`, clipboard
        // reads).
        guard layout.isQwerty
            || Self.requiredCommandCharacters(action).allSatisfy({
                layout.commandKeyCodes[$0] != nil
            })
        else {
            return .layoutBlocked
        }

        switch action {
        case .move(let motion):
            // **The fork for the AX execution plan is here, in one place.** It comes after the
            // three gates, so its premises match the delegation path, and the wide-window read
            // comes after it — an action stopped at a gate makes zero AX round trips too.
            if Self.usesAXWrite(action, family: family, strategy: strategy, profile: profile) {
                // A read failure (focused element not exposed, timeout) is **a different axis from
                // `unproven`** — not a window that could not answer but no window to ask, so it is
                // a skip, not a delegation, and folds the rest of the execute along with it
                // (`Mapping.axUnavailable`).
                guard let focused = axText.value() else { return .axUnavailable }
                switch FocusedTextOffsets.caretTarget(for: motion, in: focused) {
                case .caret(let offset):
                    return .ax(NSRange(location: offset, length: 0), visual: .unchanged)
                case .invalid:
                    // Not unsupported but "supported, yet invalid in Vim" — on the same side as the
                    // proven no-post of edits (if a first-line `k` and the like were delegated, the
                    // caret would actually move).
                    #if DEBUG
                    Logger.eventTap.debug(
                        "AX motion skipped — the offset proved it invalid in Vim: \(String(describing: action), privacy: .public)"
                    )
                    #endif
                    return .skipped
                case .unproven:
                    // The window could not answer → fall through to the delegation below. It is
                    // **before** the write attempt, so double execution is impossible in principle,
                    // and it is a separate axis from the no-fallback rule for failures **after** a
                    // write attempt (`20260813_ax-write-failure-whitelist-no-fallback-axes.md`).
                    break
                }
            }
            return Self.classify(MotionKeyMapper.keyStrokes(for: motion, profile: profile)) {
                MotionKeyMapper.keyStrokes(for: motion, profile: .empty)
            }

        case .edit(let op, let range):
            // **A `.selection` edit in a Visual session pinned to AX goes through one selection
            // re-validation right before delegation** (M5 PR-D2). A Visual AX range write posts
            // nothing afterwards, so the real line of defense is "the self-verification of the
            // next Visual action's read", but `.edit(op, .selection)` is not a Visual mapper action
            // and goes out as a bare `Cmd-X`/`Cmd-C` without a read — the defense was missing
            // exactly in front of the destructive step. If the app renormalized or clamped the
            // range we wrote, that `Cmd-X` cuts **the app's selection** (a range larger than or
            // different from our intent) (architecture `ax-adapter.md`).
            //
            // The guard goes by `sessionPath`, not the effective strategy — even after a runtime
            // demotion, the on-screen selection of a pinned session is a range AX wrote, so the risk
            // stays (the only destructive axis among pinned-session skips is closed here). Keyboard
            // sessions (selections made by posted keys — the existing risk level) stay outside the
            // guard, unchanged. It comes before `recordEditWise` below (on `.groups`
            // confirmation), so a skipped edit leaves no wise memory either.
            if case .selection = range, visualAnchor.sessionPath == .accessibility {
                // A read failure is not a discard trigger — only that action is an honest skip, and
                // the state stays (the same rule as `anchorContext`). Not folding into
                // `.axUnavailable` is the decision's wording ("mismatch or read failure = honest
                // skip").
                guard let focused = axText.value() else {
                    #if DEBUG
                    Logger.eventTap.debug(
                        "AX Visual edit skipped — read failed in the re-validation before delegation: \(String(describing: action), privacy: .public)"
                    )
                    #endif
                    return .skipped
                }
                // On a mismatch or missing state, `validated` discards the state (the pin stays —
                // later extensions and switches are skipped too, `sessionPath` doc). It is an
                // always-on `.notice` because this frequency is the data for deciding "is the guard
                // right before delegation enough, or revisit convergence polling" — dogfooding runs
                // release builds, so DEBUG could not collect it (the same rule as the read-back
                // verification mismatch bucket).
                guard visualAnchor.validated(against: focused, processID: text.processID) != nil
                else {
                    Logger.eventTap.notice(
                        "AX Visual edit skipped — re-validation mismatch before delegation [\(bundleID ?? "unknown app", privacy: .public)]: \(String(describing: action), privacy: .public), selection read [\(focused.selection.location, privacy: .public), \(focused.selection.upperBound, privacy: .public))"
                    )
                    return .skipped
                }
            }
            // **The first consumer of the read** (M5 PR-B — the second is the Visual session
            // branch). It sits after the gates and before side effects, so it exits without
            // `recordEdit` or clipboard pollution, and if the range does not ask, there is no AX
            // round trip either (the read is lazy, so without calling `value()` there are zero
            // calls). The single exception is the guard above — for `.selection` + an AX-pinned
            // session, the guard has already read the wide window (memoized per action, so still
            // one round trip), and that combination alone makes a round trip even after demotion.
            //
            // A read failure, a timeout and a missing pid are all `nil`, so the mapper emits the
            // stateless sequence — only the refinement is given up; the action still executes. It
            // is neither a skip nor an execution failure report.
            //
            // **The AX execution plan comes first** — if it passes, the wide window (4096) proves
            // the range, and on a fall-through to delegation the same window doubles as the
            // refinement input (one action reads the window only once).
            var axFocused: FocusedText?
            var hybrid: Mapping?
            if Self.usesAXWrite(action, family: family, strategy: strategy, profile: profile) {
                // A read failure is **a different axis** from `unproven` — not a window that could
                // not answer but no window to ask, so it is a skip, not a delegation, and the rest
                // of the execute is folded too.
                guard let focused = axText.value() else { return .axUnavailable }
                axFocused = focused
                switch FocusedTextOffsets.editSpan(for: op, range: range, in: focused) {
                case .range(let span):
                    // The operator group comes from **the same function** as the keyboard path —
                    // profile overrides and disable propagation of the yank collapse `←` cannot
                    // diverge between the two paths. If `nil` (= `char_left` disabled), it falls
                    // through to the delegation below, and the existing path counts it honestly as
                    // `.disabledByProfile`.
                    if let operatorKeys = EditKeyMapper.operatorStrokes(for: op, profile: profile) {
                        // The delegated part stays unpaced as one group, `[Cmd-X]` or
                        // `[Cmd-C, ←]` — keyboard edit-group pacing (`editGroupPaced`) addresses
                        // the axis where, in burst-sensitive apps, the operator is processed before
                        // the selection strokes land; a hybrid's selection has already been
                        // confirmed as landed by the AX write + read-back verification, so that
                        // axis does not exist.
                        hybrid = .hybrid(span, [operatorKeys], paced: false)
                    }
                case .invalid:
                    // Not unsupported but "supported, yet invalid in Vim" — on the same side as the
                    // proven no-post of motions (if a last-line `dj` or first-line `dk` were
                    // delegated, lines would actually be deleted).
                    #if DEBUG
                    Logger.eventTap.debug(
                        "AX edit skipped — the range proved it invalid in Vim: \(String(describing: action), privacy: .public)"
                    )
                    #endif
                    return .skipped
                case .unproven:
                    // The window could not answer → fall through to the delegation below. It is
                    // **before** the write attempt, so double execution is impossible in principle,
                    // and it is a separate axis from the no-fallback rule for failures **after** a
                    // write attempt (`20260813_ax-write-failure-whitelist-no-fallback-axes.md`).
                    break
                }
            }
            // A delegation fall-through feeds **the already-read AX window as is** into the
            // refinement — re-reading the 256 window would double the round trips per action, and
            // the 4096 window is a superset of it, so it gives the predicates the same answers.
            let result: Mapping
            if let hybrid {
                result = hybrid
            } else {
                let focused =
                    axFocused ?? (EditKeyMapper.consultsFocusedText(range) ? text.value() : nil)
                result = Self.classifyEdit(
                    op: op, range: range, family: effectiveFamily, profile: profile, text: focused)
                if case .skipped = result {
                    // Not unsupported but "supported, yet nothing to post for this input", hence
                    // `.skipped` (on the same side as an empty clipboard for `p`) — the own log is
                    // written here, where `op`, `range` and the action are all known.
                    // `classifyEdit` knows the reason but not the action.
                    #if DEBUG
                    Logger.eventTap.debug(
                        "edit skipped — the read proved it invalid in Vim: \(String(describing: action), privacy: .public)"
                    )
                    #endif
                }
            }
            // Every edit uses the clipboard (`Cmd-X` for delete and change, `Cmd-C` for yank) —
            // remember the content's wise so a following `p` does not rely on the trailing-newline
            // heuristic (which is wrong differently per app). It is remembered **only after the
            // post is confirmed** — if an edit skipped by a profile disable left a memory, a `p`
            // after one external copy would be misjudged with that wise (the same rule as the two
            // gates, but a motion disable only shows up inside the mapper, so the check cannot come
            // first and the memory is deferred instead). **The hybrid does not remember here** —
            // the prefix write and read-back verification sit between mapping and posting, so it
            // is called after the actual post (`recordEditWise` doc).
            if case .groups = result { recordEditWise(for: action) }
            return result

        case .beginSelection, .extendSelection, .switchSelectionWise, .clearSelection:
            // **The second consumer of the read** (M5 PR-C1). Unlike the range predicate of
            // editing, Visual is a **session predicate** — establishing the anchor state (entry)
            // and self-verification (mid-session) consume the read, so which actions read is
            // decided by the session state, not the range.
            //
            // The AX path comes **first** — entry decides the session path, and a session pinned
            // to AX does not fall through to the keyboard re-anchor machinery below (no stateless
            // or override sequences). `nil` means "this session is keyboard", and then the code
            // below runs as it does today.
            if let ax = axVisualMapping(
                for: action, family: family, profile: profile, strategy: strategy, text: text,
                axText: axText) {
                return ax
            }
            let context = anchorContext(for: action, text: text)
            let (result, update) = Self.classifyVisual(
                action: action, family: effectiveFamily, profile: profile, anchor: context)
            if case .skipped = result {
                // Not unsupported but "supported, yet nothing to post" — on the same side as an
                // edit whose read proved it invalid. Unreachable in session 1: the first consumer
                // is a charwise motion with no range change in a `V` session
                // (`20260805_keyboard-visual-anchor-reanchor-stateless-fallback.md`).
                #if DEBUG
                Logger.eventTap.debug(
                    "Visual skipped — no range change is the correct behavior: \(String(describing: action), privacy: .public)"
                )
                #endif
            }
            // Leave state only after the post is confirmed — the same rule as `recordEdit`.
            // If a filtered action flipped the side, the next action would compute on the premise
            // of a re-anchor that never happened. For delegation, a confirmed mapping is close to a
            // confirmed post (for AX, after a successful write — `confirmVisual`).
            if case .groups = result {
                confirmVisual(action, update: update, path: .keyboard)
            }
            return result

        case .openLine(let above):
            // The AX prefix is the **logical** line start/end, so the spots where `Cmd-←`/`Cmd-→`
            // (visual line) could not land are resolved along with it — the accepted edge where
            // `O` could not create an empty line in a soft-wrapped paragraph. The delegated part
            // (`Return`, the return trip of `O`) is emitted by the mapper, so the `.textField` gate
            // and the `new_line` override go through the same function as the keyboard path.
            if Self.usesAXWrite(action, family: family, strategy: strategy, profile: profile) {
                guard let focused = axText.value() else { return .axUnavailable }
                if case .at(let offset) = FocusedTextOffsets.openLineInsertion(
                    above: above, in: focused),
                    let delegated = CommandKeyMapper.openLineDelegatedStrokes(
                        above: above, family: effectiveFamily, profile: profile) {
                    return .hybrid(
                        NSRange(location: offset, length: 0), [delegated], paced: false)
                }
                // `.unproven` (the window could not answer) and a `nil` delegated part (family
                // gate, motion disable) fall through to the delegation below. openLine never
                // emits `.appendingLine` of `Insertion`, but if it came, it would be absorbed in
                // the same conservative direction (delegation).
            }
            return Self.classify(
                CommandKeyMapper.keyStrokes(for: action, family: effectiveFamily, profile: profile)
            ) {
                CommandKeyMapper.keyStrokes(for: action, family: effectiveFamily, profile: .empty)
            }

        case .undo, .redo:
            return Self.classify(
                CommandKeyMapper.keyStrokes(for: action, family: effectiveFamily, profile: profile)
            ) {
                CommandKeyMapper.keyStrokes(for: action, family: effectiveFamily, profile: .empty)
            }

        case .scroll(let extent, _):
            // **The fourth consumer of the read** — refines the repeated line count with the
            // viewport's visible line count. Not asked when the profile gives an explicit value
            // for that extent (by precedence AX would lose anyway); a read failure or missing pid
            // is `nil`, so the current ladder (profile → constants 15/30) stays as is. The
            // refinement only changes the line count and never creates a new `nil`, so as with
            // paste there are two probes.
            let lines = CommandKeyMapper.scrollConsultsViewport(extent: extent, profile: profile)
                ? viewport.value() : nil
            #if DEBUG
            if let lines {
                Logger.eventTap.debug(
                    "scroll viewport refinement: \(lines, privacy: .public) lines — \(String(describing: action), privacy: .public)"
                )
            }
            #endif
            return Self.classify(
                CommandKeyMapper.keyStrokes(
                    for: action, family: effectiveFamily, profile: profile, viewportLines: lines)
            ) {
                CommandKeyMapper.keyStrokes(for: action, family: effectiveFamily, profile: .empty)
            }

        case .paste(let before, let count):
            // A clipboard with no text (only an image, say) is not unsupported but "nothing to
            // paste". Posting only the prefix would be a silent malfunction that moves the caret
            // without pasting.
            guard let wise = pasteWise.resolve() else {
                Logger.eventTap.debug("paste skipped — no text on the clipboard")
                return .skipped
            }
            // **The AX execution plan comes first** — since the prefix is no longer an arrow
            // combination, the spots the keyboard covered with workarounds disappear: skipping the
            // prefix at line end (`pasteConsultsFocusedText`) and the idempotent trailing `Cmd-←`
            // corrector of linewise after remain **dedicated to the fallback path**.
            var axFocused: FocusedText?
            if Self.usesAXWrite(action, family: family, strategy: strategy, profile: profile) {
                // A read failure is **a different axis** from `unproven` (the same rule as `.edit`
                // and `.move`).
                guard let focused = axText.value() else { return .axUnavailable }
                axFocused = focused
                switch FocusedTextOffsets.pasteInsertion(before: before, wise: wise, in: focused) {
                case .at(let offset):
                    if let groups = CommandKeyMapper.pasteDelegatedGroups(
                        count: count, appendsLine: false, family: effectiveFamily, profile: profile)
                    {
                        return .hybrid(
                            NSRange(location: offset, length: 0), groups, paced: true)
                    }
                case .appendingLine(let offset):
                    // Linewise `p` on the last line (no trailing newline) — a caret at the end of
                    // the document + the `[Return, Cmd-V]` atomic group. A naive end-of-document
                    // caret was measured to damage the text by merging, and a caret write alone
                    // cannot create the separating newline (measurements in the
                    // `CommandKeyMapper.pasteDelegatedGroups` doc). If the delegated part is `nil`
                    // (single-line field — `Return` submits), it falls through to the delegation
                    // below with the current behavior (degrading to `P`).
                    if let groups = CommandKeyMapper.pasteDelegatedGroups(
                        count: count, appendsLine: true, family: effectiveFamily, profile: profile)
                    {
                        return .hybrid(
                            NSRange(location: offset, length: 0), groups, paced: true)
                    }
                case .unproven:
                    // The window could not answer → fall through to the delegation below. It is
                    // **before** the write attempt, so double execution is impossible in principle
                    // (`20260813_ax-write-failure-whitelist-no-fallback-axes.md`).
                    break
                }
            }
            // **The third consumer of the read** — only charwise `p` asks, for the line-end proof
            // (`P` and linewise keep zero round trips). A read failure or missing pid is `nil`, so
            // the current prefix stays. The refinement only empties the prefix and never creates a
            // new `nil`, so unlike editing and Visual there are still two probes. A delegation
            // fall-through feeds **the already-read AX window as is** — one action reads the window
            // only once.
            let focused =
                axFocused
                ?? (CommandKeyMapper.pasteConsultsFocusedText(before: before, wise: wise)
                    ? text.value() : nil)
            // The only action with several groups — the count multiplies within a single action,
            // so the mapper itself opens gaps for the latch to cut in. The classification rule is
            // the same as `classify`; only the group shape differs. It is `paced` because in a
            // Notion zero-interval burst, the multi-stroke prefix group (4 strokes for linewise,
            // etc.) fails to digest the arrows and `Cmd-V` fires at a stale caret (dogfooding
            // measurement — the same weakness and the same remedy as Visual refinement groups). The
            // following `Cmd-V` groups are single strokes, so they naturally take the normal path.
            if let groups = CommandKeyMapper.pasteStrokeGroups(
                before: before, count: count, wise: wise, family: effectiveFamily,
                profile: profile, text: focused) {
                return .groups(groups, paced: true)
            }
            return CommandKeyMapper.pasteStrokeGroups(
                before: before, count: count, wise: wise, family: effectiveFamily,
                profile: .empty) != nil
                ? .disabledByProfile : .unsupported

        @unknown default:
            return .unsupported
        }
    }

    /// Splits a mapper `nil` into the two skips — if asking again without the profile yields a
    /// value, the profile made the disable; if it is still `nil`, it is truly unsupported. The
    /// re-query happens only on the `nil` path (rare), and the classification rule lives in this
    /// one place, so the counts have nowhere to diverge.
    private static func classify(
        _ strokes: [KeyStroke]?, builtIn: () -> [KeyStroke]?
    ) -> Mapping {
        if let strokes { return .groups([strokes], paced: false) }
        return builtIn() != nil ? .disabledByProfile : .unsupported
    }

    /// Edit-only classification — splits a mapper `nil` into **three skips**. Once the read became
    /// an input to refinement, `nil` took on two meanings, "unsupported" and "invalid as proven by
    /// the read", so one more probe was added.
    ///
    /// **The probe order is the contract, and this function's existence enforces it.** Left open
    /// with closures like `classify` above, the call site would compile whichever probe it passed
    /// `text` to, and a single slip in the order would count refinement results as
    /// `.unsupported`, making the release gate reviewer **read implemented vocabulary as
    /// unimplemented**. A contract that depends on not passing the same argument on two adjacent
    /// lines cannot be audited, so the place that takes `text` is closed down to this one.
    private static func classifyEdit(
        op: VimAction.Operator, range: VimAction.TextRange, family: ElementFamily,
        profile: ResolvedProfile, text: FocusedText?
    ) -> Mapping {
        if let strokes = EditKeyMapper.keyStrokes(
            for: op, range: range, family: family, profile: profile, text: text) {
            // For the pacing reason and the chunk-width boundary see `editGroupPaced`.
            // `.selection` (`Cmd-X`/`Cmd-C`, 1 stroke) may be true but falls under the posting
            // side's "fewer than 2 strokes take the normal path" rule, so it stays as is.
            return .groups([strokes], paced: Self.editGroupPaced(strokeCount: strokes.count))
        }
        // ① Text probe — **ahead of `builtIn`**. If there was an answer without the read, what
        //    made the `nil` was neither unsupported nor the profile but the refinement.
        if text != nil,
            EditKeyMapper.keyStrokes(for: op, range: range, family: family, profile: profile)
                != nil {
            return .skipped
        }
        // ② builtIn probe — **does not take `text`.** If `text` leaked in here, refinement
        //    results would masquerade as profile disables.
        return EditKeyMapper.keyStrokes(for: op, range: range, family: family, profile: .empty)
            != nil ? .disabledByProfile : .unsupported
    }

    /// The **confirming side effects** of a Visual action — applying the state, pinning the session
    /// path and noting the session wise are one body.
    ///
    /// **The call timing is the contract**: for delegation (`.groups`), a confirmed mapping is a
    /// confirmed post, so it is called right there; for AX (`.ax`), after the write is confirmed as
    /// `.success`. Both paths must go through the same function so that neither can alone forget
    /// the note or pin the wrong path (the same precedent as `EditKeyMapper.operatorStrokes` and
    /// the delegated-part entry points of `CommandKeyMapper`).
    ///
    /// Non-Visual actions (`.move` and the like) arrive carrying `.unchanged` and take none of the
    /// branches below.
    private func confirmVisual(
        _ action: VimAction, update: VisualAnchorUpdate, path: VisualAnchorTracker.Path
    ) {
        visualAnchor.apply(update)
        switch action {
        case .beginSelection(let linewise):
            // **The path is decided only at entry** — forbidding a switch mid-session is why the pin
            // exists, and a discard not reverting the path is the other half of that contract
            // (`sessionPath` doc).
            visualAnchor.pin(path)
            pasteWise.noteSelectionWise(linewise ? .linewise : .charwise)
        case .switchSelectionWise(let linewise):
            // Only the wise of a confirmed switch is noted as the session wise — a skipped switch
            // leaves the on-screen selection as it was, so the memory must also stay as it was to
            // match the content.
            pasteWise.noteSelectionWise(linewise ? .linewise : .charwise)
        default:
            break
        }
        #if DEBUG
        // Observing state transitions — the only means in dogfooding to check against the screen
        // which path each action took (establish, re-anchor, discard, stateless).
        switch update {
        case .set(let state):
            Logger.eventTap.debug(
                "Visual anchor updated [\(String(describing: path), privacy: .public), \(String(describing: state.side), privacy: .public), pinned \(state.pinnedEnd, privacy: .public)]: \(String(describing: action), privacy: .public)"
            )
        case .discard:
            Logger.eventTap.debug(
                "Visual anchor discarded (post path): \(String(describing: action), privacy: .public)")
        case .unchanged:
            break
        }
        #endif
    }

    /// **Mapping of a Visual session pinned to AX** — `nil` means this session is keyboard, so the
    /// caller falls through to the current re-anchor path.
    ///
    /// Only entry decides the path: if proven, the whole session is AX; if not, the whole session
    /// is keyboard. Mid-session it **never falls through to delegation** — on top of a range
    /// written by AX it is undefined which end the app treats as the focus, so a stateless
    /// `Shift-→` can grow away from the anchor, and a following `d` deletes the wrong text (not a
    /// demotion but a coin toss in the destructive direction)
    /// (`20260810_ax-visual-session-path-pinned-no-stateless-fallback.md`). So every failure
    /// mid-session is a skip.
    ///
    /// `.clearSelection` not coming here is also a decision — the collapse stays the posted `←`
    /// (it was measured that a synchronous AX write always beats the posted `Cmd-C`, giving an
    /// empty copy; `20260809_ax-writes-position-delegates-commands.md`).
    private func axVisualMapping(
        for action: VimAction, family: ElementFamily, profile: ResolvedProfile,
        strategy: ProfileStrategy, text: FocusedTextSnapshot, axText: AXWindowSnapshot
    ) -> Mapping? {
        switch action {
        case .beginSelection(let linewise):
            guard Self.usesAXWrite(action, family: family, strategy: strategy, profile: profile),
                let processID = text.processID
            else { return nil }
            guard let focused = axText.value() else { return .axUnavailable }
            // Entry has no Vim-invalid case — only `.unproven` comes, and that means pinning a
            // keyboard session.
            guard
                case .range(let range, let anchor, let column) =
                    FocusedTextOffsets.visualEntrySelection(linewise: linewise, in: focused)
            else { return nil }
            // An entry selection is always forward (range start == anchor). The original caret of
            // `V` is **an exact value**, so `V`→`v` holds without the column approximation of
            // keyboard ⑦.
            let state = VisualAnchorState(
                anchor: anchor, wise: linewise ? .linewise : .charwise, side: .left,
                pinnedEnd: anchor, processID: processID,
                originalCaret: linewise ? focused.selection.location : nil,
                focusLineDistance: nil, desiredColumn: column)
            return .ax(range, visual: .set(state))

        case .extendSelection(let motion):
            guard visualAnchor.sessionPath == .accessibility else { return nil }
            // A motion named by the profile is an **honest skip** — an override sequence is also a
            // stateless sequence, so the root of the delegation ban applies as is, and it does not
            // violate the user's instruction ("do not use this key in this app") either
            // (`20260810_ax-visual-session-path-pinned-no-stateless-fallback.md`). A disable is
            // counted under the existing classification.
            if profile.motionOverrides[motion] != nil {
                guard MotionKeyMapper.selectionStrokes(for: motion, profile: profile) != nil else {
                    return .disabledByProfile
                }
                return skippedAXVisual(action, "motion overridden by the profile")
            }
            return axVisualSession(
                action, family: family, profile: profile, strategy: strategy, text: text,
                axText: axText
            ) {
                state, focused in
                FocusedTextOffsets.visualExtendSelection(for: motion, anchor: state, in: focused)
            } state: { state, range, anchor, column in
                state.moved(to: range, anchor: anchor, column: column)
            }

        case .switchSelectionWise(let linewise):
            guard visualAnchor.sessionPath == .accessibility else { return nil }
            return axVisualSession(
                action, family: family, profile: profile, strategy: strategy, text: text,
                axText: axText
            ) {
                state, focused in
                FocusedTextOffsets.visualSwitchSelection(
                    toLinewise: linewise, anchor: state, in: focused)
            } state: { state, range, anchor, column in
                var next = state.moved(to: range, anchor: anchor, column: column)
                next.wise = linewise ? .linewise : .charwise
                // `v`→`V` keeps the charwise anchor — it is the only source for restoring
                // `V`→`v`, and AX holds that value as is rather than as an estimate (unlike what
                // keyboard ⑥ recovers).
                next.originalCaret = linewise ? state.anchor : nil
                return next
            }

        default:
            // `.clearSelection` — see the doc above.
            return nil
        }
    }

    /// Common wiring of an AX-pinned session: gate → window read → self-verification → computation
    /// → state. Every failure is a skip (no delegation); only an element or read failure is
    /// `.axUnavailable` (folding the rest of the execute).
    private func axVisualSession(
        _ action: VimAction, family: ElementFamily, profile: ResolvedProfile,
        strategy: ProfileStrategy, text: FocusedTextSnapshot, axText: AXWindowSnapshot,
        selection: (VisualAnchorState, FocusedText) -> FocusedTextOffsets.Selection,
        state next: (VisualAnchorState, NSRange, Int, Int?) -> VisualAnchorState
    ) -> Mapping {
        // The session is AX but the strategy or family is no longer AX (focus moved to a
        // non-text element, say) — it can neither write nor delegate, so it is a skip.
        guard Self.usesAXWrite(action, family: family, strategy: strategy, profile: profile) else {
            return skippedAXVisual(action, "strategy or family is no longer AX")
        }
        guard let focused = axText.value() else { return .axUnavailable }
        // Self-verification stays on under AX too — delegated actions mid-session (`p`, `u`) can
        // destroy the selection, and every action reads anyway, so it costs nothing. A failure
        // discards the state + skips, and **the path pin stays alive**, so later actions are
        // skipped too (no stateless fallback — `sessionPath` doc).
        guard let state = visualAnchor.validated(against: focused, processID: text.processID)
        else {
            #if DEBUG
            Logger.eventTap.debug(
                "AX Visual skipped — self-verification mismatch (state discarded, session stays AX): selection read [\(focused.selection.location, privacy: .public), \(focused.selection.upperBound, privacy: .public))"
            )
            #endif
            return .skipped
        }
        switch selection(state, focused) {
        case .range(let range, let anchor, let column):
            return .ax(range, visual: .set(next(state, range, anchor, column)))
        case .invalid:
            return skippedAXVisual(action, "no range change is the correct behavior")
        case .unproven:
            // The only point that diverges from the Normal path — there it falls through to
            // delegation, but in an AX session a stateless sequence is itself a destructive risk,
            // so it is a skip.
            return skippedAXVisual(action, "the window could not answer (session is AX, so no delegation)")
        }
    }

    /// One AX Visual skip — the own log is written at the place that knows the reason (the
    /// `.skipped` contract). In dogfooding, this frequency is the data for deciding "does a session
    /// linger dead?".
    private func skippedAXVisual(_ action: VimAction, _ reason: String) -> Mapping {
        #if DEBUG
        Logger.eventTap.debug(
            "AX Visual skipped — \(reason, privacy: .public): \(String(describing: action), privacy: .public)"
        )
        #endif
        return .skipped
    }

    /// The refinement input of one Visual action — the body of the session predicate.
    ///
    /// A read failure, a missing pid and a missing state all fold into `.none`: the mapper emits
    /// the stateless sequence and the action still executes (the always-on path for Slack and
    /// VS Code). **Only a verification failure discards the state** (`validated` clears it at once);
    /// a read failure is not a discard trigger — losing the session on one Notion timeout would
    /// demote the whole rest of the session to the fallback. If the fallback changes the screen in
    /// the meantime, the self-verification of the next successful read catches it
    /// (`20260805_keyboard-visual-anchor-reanchor-stateless-fallback.md`).
    private func anchorContext(
        for action: VimAction, text: FocusedTextSnapshot
    ) -> VisualAnchorContext {
        switch action {
        case .beginSelection:
            // Material for establishing — once the entry sequence is posted the original caret is
            // destroyed, so this read is the only moment. `mapping` comes before posting, so
            // "right before posting" holds by structure.
            guard let processID = text.processID, let read = text.value() else { return .none }
            return .establishing(read, processID)
        case .extendSelection, .switchSelectionWise:
            // No state, nothing to verify — skip the AX round trip altogether (the lazy rule as is).
            guard visualAnchor.hasState else { return .none }
            guard let read = text.value() else {
                // A read failure is not a discard — but the stateless sequence about to be posted
                // moves the focus, so only the linewise focus-line distance is narrowed to unknown.
                // Keeping the known value would let the next verification (which looks only at the
                // anchor side) miss the stale distance.
                visualAnchor.unknowFocusLineDistance()
                #if DEBUG
                Logger.eventTap.debug("Visual read failed — stateless fallback (state kept)")
                #endif
                return .none
            }
            guard let state = visualAnchor.validated(against: read, processID: text.processID)
            else {
                #if DEBUG
                // Log the actual values of the mismatching read — this line is the evidence that
                // tells a stale-read race from an app semantics difference in dogfooding.
                Logger.eventTap.debug(
                    "Visual anchor discarded — verification mismatch: selection read [\(read.selection.location, privacy: .public), \(read.selection.upperBound, privacy: .public))"
                )
                #endif
                return .none
            }
            return .session(state, read)
        default:
            // `clearSelection` — a discard needs no evidence (no read).
            return .none
        }
    }

    /// Visual-only classification — splits a mapper `nil` into **three skips**. Once the anchor state
    /// became an input to refinement, `nil` took on two meanings, "unsupported" and "no-post proven
    /// by the refinement", hence the same three probes as `classifyEdit`.
    ///
    /// The probe order is the contract, and this function's existence enforces it — closing the
    /// place that takes `anchor` down to this one leaves no spot where refinement results get
    /// counted as `.unsupported` or `.disabledByProfile` and a gate reviewer reads implemented
    /// vocabulary as unimplemented.
    private static func classifyVisual(
        action: VimAction, family: ElementFamily, profile: ResolvedProfile,
        anchor: VisualAnchorContext
    ) -> (mapping: Mapping, update: VisualAnchorUpdate) {
        if let mapped = VisualKeyMapper.keyStrokes(
            for: action, family: family, profile: profile, anchor: anchor) {
            return (.groups([mapped.strokes], paced: mapped.paced), mapped.anchor)
        }
        // ① State probe — **ahead of builtIn**. If there was an answer without the state, what
        //    made the `nil` was neither unsupported nor the profile but the refinement.
        if anchor.isRefining,
            VisualKeyMapper.keyStrokes(for: action, family: family, profile: profile) != nil {
            return (.skipped, .unchanged)
        }
        // ② builtIn probe — **does not take `anchor`.** If the state leaked in here, refinement
        //    results would masquerade as profile disables.
        return (
            VisualKeyMapper.keyStrokes(for: action, family: family, profile: .empty) != nil
                ? .disabledByProfile : .unsupported,
            .unchanged
        )
    }

    /// Whether this action executes as an AX write (caret, range) — **the single decision point
    /// of the delegation table**.
    ///
    /// Only with the table in one place in code does the skeleton rule ("command mapper family =
    /// delegation; motion, edit and Visual mapper families = AX") stay a rule as the vocabulary
    /// grows.
    ///
    /// If any one of the four applies, the current keyboard path stays as is:
    /// ① The strategy is not accessibility — **keyboard is the default**, so apps with nothing
    ///    specified see zero behavior diff.
    /// ② The family is `.nonText`/`.unresolved` — **every action is demoted to keyboard**. AX
    ///    assignment presumes a text element, so it would be a no-op in a Finder list, quietly
    ///    killing the filtering decision "motions and scrolling are posted". `.unresolved` extends
    ///    "be conservative while unknown", and an AX write is the riskier direction, so the same
    ///    rule applies even more strongly.
    /// ③ `j`/`k` stay delegated — offset assignment loses the **desired column**. Passing a short
    ///    line would clip the column permanently, a regression worse than today.
    /// ④ If the profile has an entry for **a motion the action names** (a strokes override or a
    ///    disable), it is delegated. An override is the user's instruction "this is how to achieve
    ///    this motion in this app", so AX does not overwrite it, and a disable is counted honestly
    ///    as `.disabledByProfile` by the existing path. The same precedence as the scroll ladder
    ///    ("explicit profile value > exact AX value > constant").
    ///
    /// For edits, the contract is that ④ covers **only the motions the range names** (the `w` of
    /// `dw`, the retargeted `e` of `cw`, the `k` of `dk`). The combinations `dd` and `diw` use
    /// internally (`lineStart`, `wordBackward`, etc.) are not motions the user instructed for that
    /// action, and checking them here would copy the sequence assembly table of `EditKeyMapper`
    /// into the adapter and split it into two places.
    ///
    /// **④ does not apply to Visual.** An override sequence is also a stateless sequence, so
    /// delegating it in an AX-pinned session would directly violate the root of the
    /// no-stateless-fallback rule — the answer is an honest skip, not delegation, and that decision
    /// is made by `axVisualMapping`, which knows the session path
    /// (`20260810_ax-visual-session-path-pinned-no-stateless-fallback.md`). Only strategy and
    /// family are checked here. `.clearSelection` being left out is also a decision — the collapse
    /// stays the posted `←`.
    ///
    /// Putting an exhaustive switch on `ElementFamily` is the same rule as `survivesFilterGate`.
    /// Not putting one on `VimAction` is the same contract as the mappers.
    private static func usesAXWrite(
        _ action: VimAction, family: ElementFamily, strategy: ProfileStrategy,
        profile: ResolvedProfile
    ) -> Bool {
        // Look at **the folded effective strategy** — not `profile.strategy`. `.auto` was already
        // folded with the verdict in the callback (`effectiveStrategy(_:verdict:)`), and the
        // original left in the profile is a label for observation. Either way, anything other
        // than `.accessibility` is keyboard, so the failure direction is safe.
        guard strategy == .accessibility else { return false }
        switch family {
        case .textArea, .textField: break
        case .nonText, .unresolved: return false
        }
        switch action {
        case .move(let motion):
            guard motion != .lineUp, motion != .lineDown else { return false }
            return profile.motionOverrides[motion] == nil
        case .edit(let op, let range):
            return namedMotions(of: range, for: op).allSatisfy {
                profile.motionOverrides[$0] == nil
            }
        case .beginSelection, .extendSelection, .switchSelectionWise:
            // ④ is handled as a skip by the Visual branch, per the doc above.
            return true
        case .openLine, .paste:
            // ④ has nothing to cover — the line end of `o` and the one cell right of `p` are not
            // motions the user instructed for those actions but **the internal decomposition of the
            // prefix** (on the same side as the `lineStart` that `dd` uses). What the user can
            // instruct is the `new_line` and `paste` strokes, and both stay in the delegated part
            // and go through the mapper. An `actions:` disable is already checked first, at the
            // top of `mapping`.
            return true
        default:
            return false
        }
    }

    /// The motions this edit range **names in the user's vocabulary** — the material for the ④
    /// guard. Empty set = no named motion (goes to AX regardless of profile motion overrides).
    /// Not putting an exhaustive switch on `TextRange` is the same contract as the mappers.
    private static func namedMotions(
        of range: VimAction.TextRange, for op: VimAction.Operator
    ) -> [Motion] {
        switch range {
        case .motion(let motion, _):
            // `cw` is retargeted to `ce`, so it actually aims at two motions — the check looks
            // at both (the same condition as `EditKeyMapper.retargeted`).
            guard op == .change, motion == .wordForward else { return [motion] }
            return [motion, .wordEndForward]
        case .linewiseMotion(let motion, _):
            return [motion]
        default:
            // `.line` (`dd`), `iw`, `.selection` — no named motion.
            return []
        }
    }

    /// Whether this action is posted for this family — the body of the filter gate.
    ///
    /// The point is that `.unresolved` stands on the same side as `.nonText`. Right after an app
    /// switch, before the first read lands (cold ~20ms), the element is **unknown**, and deciding
    /// by the fallback at that moment goes wrong in the measured direction — a `u` right after
    /// switching from TextEdit to Finder rode that window and reached Finder as `Cmd-Z`. While
    /// unknown, risky vocabulary is held back and only motions and scrolling flow through
    /// (`20260801_element-family-resolution.md`).
    ///
    /// An exhaustive switch is put on `ElementFamily` — when a family is added, "which side is it
    /// on" must be decided, and a silent default would be a tacit pass-through.
    private static func survivesFilterGate(_ action: VimAction, family: ElementFamily) -> Bool {
        switch family {
        case .textArea, .textField:
            return true
        case .nonText, .unresolved:
            return survivesNonTextGate(action)
        }
    }

    /// Whether the action is posted even on a non-text element.
    ///
    /// The axis that separates risk levels is not "is it non-text" but **"is it a command the app
    /// already knows"**. Arrows flow harmlessly even outside text (moving a list selection,
    /// scrolling a page), and blocking them all would kill behavior that has been alive since M2 —
    /// the engine has already swallowed the key, so a skip is not a return to native behavior but
    /// **a complete no-op**.
    ///
    /// `.scroll` belongs here because, although it belongs to `CommandKeyMapper`, it is **the only**
    /// action of that mapper **that does not delegate to a native command** — in substance it is
    /// arrow repetition, so on the risk axis it sides with motions
    /// (`20260730_scroll-arrow-repetition.md`).
    ///
    /// Not putting an exhaustive switch on `VimAction` is the same contract as the mappers.
    private static func survivesNonTextGate(_ action: VimAction) -> Bool {
        switch action {
        case .move, .scroll:
            return true
        default:
            return false
        }
    }

    /// The characters of the ANSI character command keys this action synthesizes — the material
    /// for the non-QWERTY gate. Empty set = synthesizes no character command key (passes regardless
    /// of layout). `.edit` is the operator stroke (yank = `Cmd-C`, delete and change = `Cmd-X`),
    /// `.paste` is `Cmd-V`, and `.undo`/`.redo` is `Cmd-Z` (redo adds Shift to the same z). Not
    /// putting an exhaustive switch on `VimAction` is the same contract as the mappers.
    private static func requiredCommandCharacters(_ action: VimAction) -> Set<Character> {
        switch action {
        case .edit(let op, _):
            return op == .yank ? ["c"] : ["x"]
        case .paste:
            return ["v"]
        case .undo, .redo:
            return ["z"]
        default:
            return []
        }
    }

    /// The wise of what this edit leaves on the clipboard. `nil` = an unknown range, so nothing is
    /// recorded (heuristic fallback — the conservative direction). `.selection` never comes here —
    /// its content wise is decided by the session, not the range, so `recordSelectionEdit()`
    /// handles it separately.
    ///
    /// Only `change` being charwise for line ranges is the truth of the content — `cc` turns the
    /// last extension into line end and leaves no newline, so the content really is charwise and
    /// pasting it that way is right. Not putting an exhaustive switch on `TextRange` is the same
    /// contract as the mappers.
    private static func contentWise(
        _ op: VimAction.Operator, _ range: VimAction.TextRange
    ) -> PasteWise? {
        switch range {
        case .line, .linewiseMotion:
            return op == .change ? .charwise : .linewise
        case .motion, .textObject:
            return .charwise
        default:
            return nil
        }
    }

    /// Mapping to the `actions:` vocabulary — `VimAction` → `ConfigAction`. Actions with no
    /// counterpart (motions, edits, the Visual session) are not subject to `actions:` (per-motion
    /// disable exists separately). Not putting an exhaustive switch on `VimAction` is the same
    /// contract as the mappers.
    private static func configAction(for action: VimAction) -> ConfigAction? {
        switch action {
        case .openLine: return .openLine
        case .paste: return .paste
        case .undo: return .undo
        case .redo: return .redo
        case .scroll: return .scroll
        default: return nil
        }
    }
}
