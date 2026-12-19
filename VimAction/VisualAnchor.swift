//
//  VisualAnchor.swift
//  VimAction
//

import Foundation

/// Anchor state of a Visual session — the first state the adapter holds (M5 PR-C1).
///
/// Solving keyboard synthesis's fundamental constraint ("Shift+motion cannot build a selection past the
/// anchor pinned in the app") with a re-anchor sequence requires knowing where the logical anchor is and
/// which end of it the app's pinned anchor is (`20260805_keyboard-visual-anchor-reanchor-stateless-fallback.md`).
nonisolated struct VisualAnchorState: Equatable, Sendable {
    /// Selection unit — `v` (charwise) / `V` (linewise). The stateless era's review candidate, the
    /// `linewise: Bool` box, was absorbed into this field (`20260805_keyboard-visual-anchor-reanchor-stateless-fallback.md`).
    enum Wise: Equatable, Sendable {
        case charwise
        case linewise
    }

    /// Which end of the logical anchor A the app's pinned anchor is.
    /// `.left` = forward `[A, F+1)` / `.right` = backward `[F, A+1)`. Updated on every re-anchor.
    enum Side: Equatable, Sendable {
        case left
        case right
    }

    /// Logical anchor A — absolute UTF-16 offset. For `v` the entry caret, for `V` the anchor line start.
    var anchor: Int
    var wise: Wise
    var side: Side
    /// Absolute offset of the app's pinned anchor — what self-verification compares against. It is held
    /// separately rather than derived from `anchor` because charwise derives as `.right ⟹ A+1`, but the app
    /// anchor of a linewise re-anchor (`←,↓`) is **just past the anchor line's end**, which A alone cannot
    /// give. The landing is always known at establish and re-anchor time, so recording it then is free.
    var pinnedEnd: Int
    /// Target app at establish time — an invalidation input (`20260805_keyboard-visual-anchor-reanchor-stateless-fallback.md`).
    var processID: pid_t
    /// The original caret just before the `V` entry sequence destroys it — the only source for the `V`→`v`
    /// restore, so it is kept for `V` only (`20260805_keyboard-visual-anchor-reanchor-stateless-fallback.md`).
    var originalCaret: Int?
    /// Signed distance from the anchor line to the focus line — tracked only through exact motions
    /// (`j`/`k` ±n), unknown (`nil`) after `gg`/`G`. The second input of the conditional `V`→`v` support.
    var focusLineDistance: Int?
    /// The focus's **desired column** (Vim curswant) — AX path only. Charwise `j`/`k` inherit it and restore
    /// the column after passing short lines (measured in Vim); in a `V` session it is the focus column for
    /// the `V`→`v` restore. `FocusedTextOffsets.lineEndColumn` is the "stick to line end" after `$`.
    ///
    /// **The `nil` default is the contract** — keyboard sessions do not track the column (the app owns the
    /// desired column), and `nil` is the exact value for that path, so the re-anchor machinery's state
    /// constructors stay unaware of this field.
    var desiredColumn: Int?

    /// Builds the next state from the computed result — the only place the `side` and `pinnedEnd`
    /// derivation rules live.
    ///
    /// The range always joins anchor and focus → **one end is always the anchor side**. If the start is
    /// the anchor it is forward (the app anchor is that start too); otherwise it is backward and the app
    /// anchor is the range end. Charwise backward `[F, A+1)` and linewise backward `[focus line start, just
    /// past the anchor line end)` both fall under this rule.
    /// The focus line distance is **narrowed to unknown** — AX does not track it (the exact focus offset is
    /// its counterpart). Keeping the old value would make `V`→`v` in a session whose strategy moved to
    /// keyboard reselect wrongly with a stale distance.
    func moved(to range: NSRange, anchor: Int, column: Int?) -> VisualAnchorState {
        var next = self
        next.anchor = anchor
        next.side = range.location == anchor ? .left : .right
        next.pinnedEnd = range.location == anchor ? anchor : range.upperBound
        next.desiredColumn = column
        next.focusLineDistance = nil
        return next
    }

    /// Whether the read selection matches this state — the body of self-verification. **It looks only at
    /// the anchor-side end**: the app computes the motion landing on the focus side, so it cannot be
    /// predicted, and verifying only the predictable side keeps false failures to a minimum
    /// (`20260805_keyboard-visual-anchor-reanchor-stateless-fallback.md`).
    ///
    /// Discarding on `length == 0` is one condition more than the decision's wording (anchor-side end +
    /// pid) — while a Visual session is alive the selection cannot be empty (entry already takes one
    /// character), so an empty selection is evidence the session died on screen. When wrong, it errs
    /// toward discarding (= the current demotion), which is safe.
    func agrees(with text: FocusedText, processID: pid_t?) -> Bool {
        guard processID == self.processID, text.selection.length > 0 else { return false }
        switch side {
        case .left:
            return text.selection.location == pinnedEnd
        case .right:
            return text.selection.upperBound == pinnedEnd
        }
    }
}

/// State change the mapper returns along with the sequence — so that only actions whose post is
/// confirmed leave state (the `recordEdit` precedent), the adapter applies it after `.groups` is confirmed.
nonisolated enum VisualAnchorUpdate: Equatable, Sendable {
    case unchanged
    case set(VisualAnchorState)
    case discard
}

/// Refinement input the mapper receives. **With `.none` it must be byte-identical to the stateless
/// fallback path** — no state, read failure and verification failure all gather in this case (the
/// always-on path for Slack and VS Code).
nonisolated enum VisualAnchorContext: Equatable, Sendable {
    case none
    /// Entry (`beginSelection`) — material for establishing. Once the entry sequence is posted the
    /// original caret is destroyed, so this read is the only moment to get the caret (`20260805_keyboard-visual-anchor-reanchor-stateless-fallback.md`).
    case establishing(FocusedText, pid_t)
    /// An action mid-session — the state that passed self-verification + this action's read.
    case session(VisualAnchorState, FocusedText)

    /// Whether there is refinement input — the adapter's state probe uses it to tell whether "the mapper's
    /// `nil` is a result of refinement" (the same place as `classifyEdit`'s text probe).
    var isRefining: Bool {
        if case .none = self { return false }
        return true
    }
}

/// Holder of the Visual anchor state — same shape as `PasteWiseResolver`: a stateful reference type
/// injected into the adapter that is called only on the post serial queue, and since **the post serial
/// queue owns it exclusively**, access is serialized. `@unchecked Sendable` expresses that fact, which the
/// compiler cannot see (`20260805_keyboard-visual-anchor-reanchor-stateless-fallback.md`).
nonisolated final class VisualAnchorTracker: @unchecked Sendable {
    /// Execution path of this Visual session — set at entry and unchanged for the whole session
    /// (`20260810_ax-visual-session-path-pinned-no-stateless-fallback.md`).
    enum Path: Equatable, Sendable {
        case keyboard
        case accessibility
    }

    private var state: VisualAnchorState?

    /// **Written only in `beginSelection`, and not cleared by discarding the state.**
    ///
    /// Its lifetime differing from the state's is the point: one cause of self-verification failure is
    /// "the app normalizes or clamps the range we wrote" (measured on TextEdit), and the selection then left
    /// on screen is **the range AX wrote**, so a stateless `Shift-→` is a coin toss on the destructive
    /// direction. Forgetting the path along with the discard would send a stateless sequence exactly there,
    /// so an AX session that lost its state honestly skips the remaining extensions and switches.
    ///
    /// That it is written at **two** places in entry is also a contract: reset to `.keyboard` at the start
    /// of entry (forgetting), raised to `.accessibility` once AX entry is confirmed. With only the latter, a
    /// session that chose the AX branch but failed before confirmation (element or read failure, write
    /// failure) would inherit the old pin **without ever having become AX**.
    private(set) var sessionPath: Path = .keyboard

    /// Injecting the initial state is a test seam — goldens can build a mid-session state without establishing.
    init(state: VisualAnchorState? = nil, sessionPath: Path = .keyboard) {
        self.state = state
        self.sessionPath = sessionPath
    }

    /// Pins the session path — called only at two places: the forgetting at the start of entry
    /// (`.keyboard`) and the promotion after entry is confirmed (for AX, after the write's `.success`).
    func pin(_ path: Path) {
        sessionPath = path
    }

    /// Whether there is state — a cheap check before reading. Without state there is nothing to verify, so
    /// a mid-session action skips the AX round trip entirely (the lazy rule as is: not asked, zero round trips).
    var hasState: Bool { state != nil }

    /// Observation only — used by tests that verify establishing and discarding the state.
    var current: VisualAnchorState? { state }

    /// Returns only a state that passed self-verification, and **discards it immediately** otherwise.
    /// Discarding is outside the "after the post is confirmed" rule — it deletes a fact proven false, not a
    /// memory of a post. A `nil` return = fall back to the current stateless sequence from this action on.
    func validated(against text: FocusedText, processID: pid_t?) -> VisualAnchorState? {
        guard let state, state.agrees(with: text, processID: processID) else {
            self.state = nil
            return nil
        }
        return state
    }

    func apply(_ update: VisualAnchorUpdate) {
        switch update {
        case .unchanged:
            break
        case .set(let new):
            state = new
        case .discard:
            state = nil
        }
    }

    /// Narrows only the focus line distance to unknown — **stateless extensions are posted even while reads
    /// fail**, so keeping the old distance without knowing the landing would make `V`→`v` reselect wrongly
    /// with a stale distance. Narrowing is always safe: the conditional support just falls to an honest skip.
    func unknowFocusLineDistance() {
        state?.focusLineDistance = nil
    }
}
