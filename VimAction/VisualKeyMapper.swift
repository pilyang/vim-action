//
//  VisualKeyMapper.swift
//  VimAction
//

import Carbon.HIToolbox
import CoreGraphics
import VimEngine

/// Return value of the Visual refinement entry point — emits **the state change too**, along with
/// the sequence. A re-anchor flipping the side is one decision with choosing the sequence, so
/// splitting them would let the two places silently drift apart.
/// The adapter applies it after `.groups` is settled (the `recordEdit` precedent).
nonisolated struct VisualStrokes: Equatable, Sendable {
    var strokes: [KeyStroke]
    var anchor: VisualAnchorUpdate
    /// Whether pacing between strokes (5ms) applies — true **only for multi-stroke refinement
    /// sequences**. In Notion measurements a zero-gap burst could not digest the re-anchor's Shift
    /// extension (confirmed to be a gap problem), and the pacing scope must be limited to
    /// refinement groups so that scrolling, count bursts and the fallback path stay exactly as
    /// they are, timing included.
    var paced: Bool = false
}

/// A Visual selection **session** (entry, extension, wise switch, exit) → a synthetic keystroke
/// sequence. A pure function like `MotionKeyMapper` and `EditKeyMapper`.
///
/// It handles only session behavior; `.edit(op, .selection)`, which applies an operator to the
/// selection, belongs to `EditKeyMapper` — that side already holds the `Cmd-X`/`Cmd-C` constants
/// and the "ends with an operator key" invariant.
///
/// **When the anchor state backs it up, the sequence branches** (M5 PR-C1): the adapter passes the
/// state it read and verified on each session action as `VisualAnchorContext`, backward moves and
/// direction changes are reassembled into re-anchor sequences, and wise switches into
/// re-establishment and reselection sequences
/// (`20260805_keyboard-visual-anchor-reanchor-stateless-fallback.md`). A missing state, a read
/// failure and a verification failure are all `.none`, and then the sequence is the earlier
/// stateless mapping as is — accepted deviations such as line rounding not applied in a linewise
/// session are handled solely by the fallback path (same decision document).
///
/// A `nil` return is **unsupported** (skip + log) or **no-post proven by refinement** — the
/// adapter's 3-probe (`classifyVisual`) asks again without state to tell them apart. This mapper
/// never returns an empty array — "supported ⟹ not an empty sequence" is an invariant shared by the
/// three mappers, so even when there is nothing to post, it is either `nil` (an honest skip) or
/// real strokes.
nonisolated enum VisualKeyMapper {
    /// The refinement entry point — the only function the adapter's Visual branch calls.
    ///
    /// `anchor` having no default value is the contract: with a default, a call site silently
    /// dropping the state would still compile (same reason `classifyEdit` closed the place that
    /// takes `text` down to one). With `.none` the sequence is **byte-identical** to the stateless
    /// mapping below — the structure guarantees it: strokes are always delegated to the stateless
    /// function, and only the refinement branch stands ahead of it.
    static func keyStrokes(
        for action: VimAction, family: ElementFamily, profile: ResolvedProfile,
        anchor: VisualAnchorContext
    ) -> VisualStrokes? {
        if case .session(let state, let text) = anchor {
            switch refined(for: action, state: state, text: text, profile: profile) {
            case .invalid:
                // Refinement proved no-post — a spot where an unchanged range is the right answer
                // in Vim. The adapter's state probe tells it apart from unsupported.
                return nil
            case .refined(let strokes):
                return strokes
            case .unproven:
                break
            }
        }
        guard let strokes = keyStrokes(for: action, family: family, profile: profile) else {
            return nil
        }
        return VisualStrokes(strokes: strokes, anchor: update(for: action, from: anchor))
    }

    /// What the verified state proved about the stateless sequence — same shape as
    /// `EditKeyMapper.Refinement`.
    ///
    /// **`unproven` being the default is the contract** — even as motions or cases grow, it stays
    /// the current stateless sequence until a proof is explicitly established, and no silent
    /// suppression or silent reassembly appears.
    private enum Refinement {
        /// Refinement proved no-post — a combination whose exact Vim behavior is "the range does
        /// not change". Through the mapper's `nil`, the adapter classifies it as `.skipped`.
        case invalid
        /// A reassembled sequence + state change.
        case refined(VisualStrokes)
        /// Not proven — go with the current stateless sequence.
        case unproven
    }

    /// The reassembly the verified session state proves (M5 PR-C1 ④–⑦) — backward moves and
    /// direction changes re-anchor, charwise motions in a `V` session are no-post, and wise
    /// switches re-establish and reselect.
    private static func refined(
        for action: VimAction, state: VisualAnchorState, text: FocusedText,
        profile: ResolvedProfile
    ) -> Refinement {
        switch action {
        case .extendSelection(let motion):
            switch state.wise {
            case .charwise:
                return charwiseExtendRefinement(motion, state, text, profile)
            case .linewise:
                return linewiseExtendRefinement(motion, state, text, profile)
            }

        case .switchSelectionWise(let linewise):
            return linewise
                ? roundToLinewiseRefinement(state, text, profile)
                : restoreToCharwiseRefinement(state, text, profile)

        default:
            // Entry and exit are not refinement targets — establishment is handled by
            // `establishment`, and discarding by `update`, on the stateless path.
            return .unproven
        }
    }

    // MARK: - charwise extension (④ backward + forward mirror)

    private static func charwiseExtendRefinement(
        _ motion: Motion, _ state: VisualAnchorState, _ text: FocusedText,
        _ profile: ResolvedProfile
    ) -> Refinement {
        switch motion {
        case .charLeft:
            return charLeftRefinement(state, text, profile)
        case .charRight:
            return charRightRefinement(state, text, profile)
        case .wordBackward:
            return wordBackwardRefinement(state, text, profile)
        default:
            // For the forward vocabulary the current extension is already right, and for motions
            // that cross the anchor in one go, such as a word forward on the backward form, only
            // the app knows the landing, so no check is possible before posting (crossing — an
            // accepted edge).
            return .unproven
        }
    }

    /// `vh` — only the entry form re-anchors; on the backward form a single uncorrected stroke is
    /// already exact.
    private static func charLeftRefinement(
        _ state: VisualAnchorState, _ text: FocusedText, _ profile: ResolvedProfile
    ) -> Refinement {
        guard let backward = MotionKeyMapper.selectionStrokes(for: .charLeft, profile: profile)
        else { return .unproven }
        switch state.side {
        case .right:
            // The app focus of the backward form `[F, A+1)` is exactly F — the +1 origin shift of
            // the entry `Shift-→` is an error only the forward form has, so consecutive backward
            // moves are exact without correction
            // (`20260805_keyboard-visual-anchor-reanchor-stateless-fallback.md`).
            return refinement(backward, .unchanged)
        case .left:
            // A re-anchor is needed only on the entry form `[A, A+1)` — Vim's `h` tries to grab
            // left of the anchor, but the app anchor is pinned at the left end, so `Shift-←` only
            // collapses the selection. `h` on a selection already extended forward (length ≥ 2) is
            // a shrink, so the current `Shift-←` is right as is.
            // (Left end == A is already guaranteed by self-verification — only the length is
            // left.)
            //
            // **No re-anchor when the anchor is at a line start (column 0)** — Vim's `h` does not
            // cross to the previous line (same rule as `EditKeyMapper`'s `charLeftRefinement`),
            // so re-anchoring here would select the newline, and the following `d` would join
            // lines, a **destructive regression**. A failed proof (`unproven`) is on the same
            // side — no proof, no refinement. The fallback `Shift-←` only collapses the selection
            // (harmless), and the next read's empty-selection verification cleans up the state.
            guard text.selection.length == 1,
                let toLineStart = text.charactersToLineStart, toLineStart > 0
            else { return .unproven }
            // A single `→` collapses the selection to its right end (= A+1) — on the entry form,
            // where a selection exists, it is equivalent to the 2 strokes `←,→`, so the shorter one
            // is used (the prefix-shortening decision). The following `Shift-← ×2` makes
            // `[A−1, A+1)` — the app anchor is now the right end (side flipped). The prefix is a
            // **session mechanism** like collapse and entry, so it is a literal; only the
            // re-extension goes through the motion mapping (keeping override propagation and the
            // honest skip on disable).
            var reanchored = state
            reanchored.side = .right
            reanchored.pinnedEnd = state.anchor + 1
            return refinement([stepRight] + backward + backward, .set(reanchored))
        }
    }

    /// `vl` forward mirror — after the backward form has exactly reached the anchor (the second
    /// `l` of `vhll`), a forward move without a re-anchor makes `Shift-→` only collapse the
    /// selection. The mirror image of the `h` re-anchor.
    private static func charRightRefinement(
        _ state: VisualAnchorState, _ text: FocusedText, _ profile: ResolvedProfile
    ) -> Refinement {
        // `l` on the forward form is right with the current extension as is, and `l` on a backward
        // form of length ≥ 2 is a shrink, so also right.
        guard state.side == .right, text.selection.length == 1,
            let forward = MotionKeyMapper.selectionStrokes(for: .charRight, profile: profile)
        else { return .unproven }
        // **No re-anchor when the anchor is at a line end** — the mirror of `h`'s column 0 block:
        // Vim's `l` does not cross lines, but a re-anchor would select the newline.
        // `charactersToLineEnd` is measured from the selection end (A+1), so 0 means A is the
        // line's last letter (document-end fallback included).
        guard let remaining = text.charactersToLineEnd, remaining > 0 else { return .unproven }
        // `←` collapses the selection to its left end (= A), and `Shift-→ ×2` makes `[A, A+2)`.
        var reanchored = state
        reanchored.side = .left
        reanchored.pinnedEnd = state.anchor
        return refinement([collapseLeft] + forward + forward, .set(reanchored))
    }

    /// `vb` — backward word extension on the entry form. The same re-anchor as `h`, with only the
    /// re-extension being `Shift-Opt-←`.
    private static func wordBackwardRefinement(
        _ state: VisualAnchorState, _ text: FocusedText, _ profile: ResolvedProfile
    ) -> Refinement {
        // `b` on the backward form is already exact with a single uncorrected stroke,
        // byte-identical to the fallback (same reason as `h`), and `b` on a forward form of
        // length ≥ 2 is a shrink or an anchor crossing (an accepted edge).
        guard state.side == .left, text.selection.length == 1,
            let backWord = MotionKeyMapper.selectionStrokes(for: .wordBackward, profile: profile)
        else { return .unproven }
        // If the caret character is a word start, a single `Shift-Opt-←` comes back to A and the
        // selection does not grow — Vim's `b` then jumps to the **previous** word start, so ×2
        // (decision table, reusing PR-B's word predicate).
        // Without a proof ×1 — it errs on the side of moving back less (a visible deviation).
        let reach = text.caretIsAtWordStart ? backWord + backWord : backWord
        var reanchored = state
        reanchored.side = .right
        reanchored.pinnedEnd = state.anchor + 1
        return refinement([stepRight] + reach, .set(reanchored))
    }

    // MARK: - linewise extension (④ `Vk`, `Vj`, `Vgg`, ⑤ charwise motion skip)

    private static func linewiseExtendRefinement(
        _ motion: Motion, _ state: VisualAnchorState, _ text: FocusedText,
        _ profile: ResolvedProfile
    ) -> Refinement {
        switch motion {
        case .lineUp:
            return lineUpRefinement(state, text, profile)
        case .lineDown:
            return lineDownRefinement(state, text, profile)
        case .documentStart:
            return documentStartRefinement(state, text, profile)
        case .charLeft, .charRight, .wordForward, .wordBackward, .wordEndForward,
            .lineStart, .lineFirstNonBlank, .lineEnd:
            // ⑤ — in Vim, a charwise motion in a `V` session moves only the cursor column and
            // **does not change the range**. No-post is the exact behavior, and the desync failure
            // mode is a harmless no-op
            // (`20260805_keyboard-visual-anchor-reanchor-stateless-fallback.md`). Not moving the
            // column is an accepted deviation — thanks to it, the column of the `V`→`v` restore
            // actually matches the original caret column.
            return .invalid
        default:
            // A forward `documentEnd` (`VG`) is right with the current extension, and on the
            // backward form it is a crossing.
            return .unproven
        }
    }

    /// `Vk` — a shrink only keeps the distance at ±1, and only a direction change (d = 0)
    /// re-anchors.
    private static func lineUpRefinement(
        _ state: VisualAnchorState, _ text: FocusedText, _ profile: ResolvedProfile
    ) -> Refinement {
        guard let upward = MotionKeyMapper.selectionStrokes(for: .lineUp, profile: profile),
            let distance = state.focusLineDistance
        else { return .unproven }
        switch state.side {
        case .left:
            if distance > 0 {
                // Shrink — the strokes are the same as the fallback; only the exact path keeps the
                // distance (the fallback narrows it to unknown). There are lines above the
                // selection (d > 0), so `Shift-↑` does not saturate.
                var narrowed = state
                narrowed.focusLineDistance = distance - 1
                return refinement(upward, .set(narrowed))
            }
            guard distance == 0 else { return .unproven }
            // If the anchor line is the first line, Vim's `k` is a no-op — the proof is absolute
            // (offset 0 = document start), so no-post is the exact behavior.
            guard text.selection.location > 0 else { return .invalid }
            // Direction change — `→` collapses the selection to its right end (= right after the
            // anchor line's end). Equivalent to the decision table's `←,↓` but one stroke. That
            // equivalence holds **only when the right end is at a line start (column 0)** —
            // otherwise `Shift-↑` drags the column up and selects a partial line.
            guard text.selectionEndIsAtLineStart else {
                // A last line without a newline — the right end is the document end (column ≠ 0),
                // so the prefix above does not hold. Instead, `Shift-Cmd-←` sets the focus at the
                // anchor line start (column 0) and then extends upward: the app anchor stays at the
                // document end, and later `Shift-↑`s land only on line starts.
                // (Proven in dogfooding — without this branch the fallback `Shift-↑` becomes a
                // crossing that passes the anchor and selects only the line above. Most visible
                // with a blank line above.)
                guard text.isAtDocumentEnd,
                    let toLineStart = MotionKeyMapper.selectionStrokes(
                        for: .lineStart, profile: profile)
                else { return .unproven }
                var reanchored = state
                reanchored.side = .right
                reanchored.pinnedEnd = text.selection.upperBound
                reanchored.focusLineDistance = -1
                return refinement([stepRight] + toLineStart + upward, .set(reanchored))
            }
            var reanchored = state
            reanchored.side = .right
            reanchored.pinnedEnd = text.selection.upperBound
            reanchored.focusLineDistance = -1
            return refinement([stepRight] + upward + upward, .set(reanchored))
        case .right:
            guard distance <= 0 else { return .unproven }
            // If the focus is at the document start there is no line to go up to — a Vim no-op
            // (no-post, as in ⑤).
            guard text.selection.location > 0 else { return .invalid }
            // Only if the focus is proven to be at a line start (column 0) does `Shift-↑` land on
            // a line start, so that distance tracking matches the real line movement. Column 0 &&
            // offset > 0 ⟹ a line above exists.
            guard text.isAtLineStart else { return .unproven }
            var widened = state
            widened.focusLineDistance = distance - 1
            return refinement(upward, .set(widened))
        }
    }

    /// `Vj` forward mirror — the mirror image of `Vk`. Only `j` after the backward form has come
    /// back to the anchor line (d = 0) re-anchors.
    private static func lineDownRefinement(
        _ state: VisualAnchorState, _ text: FocusedText, _ profile: ResolvedProfile
    ) -> Refinement {
        guard let downward = MotionKeyMapper.selectionStrokes(for: .lineDown, profile: profile),
            let distance = state.focusLineDistance
        else { return .unproven }
        switch state.side {
        case .left:
            // Extension — a character must exist after the selection end for `Shift-↓` to really
            // consume a line. At the document end (last line) it saturates and the screen does not
            // move, so if only the distance grew, `V`→`v` would drift by the stale distance.
            // Without a proof the fallback narrows the distance to unknown (the safe direction).
            guard text.provesCharacterAfterSelectionEnd else { return .unproven }
            var widened = state
            widened.focusLineDistance = distance + 1
            return refinement(downward, .set(widened))
        case .right:
            if distance < 0 {
                // Shrink — the anchor line is below (d < 0), so `Shift-↓` does not saturate.
                var narrowed = state
                narrowed.focusLineDistance = distance + 1
                return refinement(downward, .set(narrowed))
            }
            guard distance == 0 else { return .unproven }
            // Direction change — `←` collapses the selection to its left end (= the anchor line
            // start), and `Shift-↓ ×2` makes the anchor line + the line below. Both that the left
            // end is a line start and that a line really exists below the anchor line must be
            // proven (the mirror of the two proofs of the `Vk` re-anchor).
            guard text.isAtLineStart, text.provesCharacterAfterSelectionEnd else {
                return .unproven
            }
            var reanchored = state
            reanchored.side = .left
            reanchored.pinnedEnd = text.selection.location
            reanchored.focusLineDistance = 1
            return refinement([collapseLeft] + downward + downward, .set(reanchored))
        }
    }

    /// `Vgg` — backward to the document start. It finishes with a single `Shift-Cmd-↑` (constant)
    /// after the re-anchor, and the number of lines landed is unknown, so the distance is narrowed
    /// to unknown.
    private static func documentStartRefinement(
        _ state: VisualAnchorState, _ text: FocusedText, _ profile: ResolvedProfile
    ) -> Refinement {
        guard
            let toDocumentStart = MotionKeyMapper.selectionStrokes(
                for: .documentStart, profile: profile)
        else { return .unproven }
        switch state.side {
        case .right:
            // The app anchor is already right after the anchor line's end, so it is one stroke
            // without a re-anchor — byte-identical to the fallback, but the state update that
            // narrows the distance to unknown differs.
            var unknowed = state
            unknowed.focusLineDistance = nil
            return refinement(toDocumentStart, .set(unknowed))
        case .left:
            // After `←` (collapse to the left end = the anchor line start), `↓` lands right after
            // the anchor line's end (the next line's start) — this holds regardless of the
            // distance, so refinement works even with d unknown (after going through `gg`/`G`).
            // The landing offset (= the new pinnedEnd) can be computed only by proving the anchor
            // line's newline in the window.
            guard let toNewline = text.newlineDistanceAfterSelectionStart else {
                // A last line without a newline — there is no `↓` landing. With the same prefix as
                // `Vk`'s last-line re-anchor, leave the anchor at the right end (= the document
                // end) and extend all the way to the document start.
                guard text.isAtDocumentEnd,
                    let toLineStart = MotionKeyMapper.selectionStrokes(
                        for: .lineStart, profile: profile)
                else { return .unproven }
                var reanchored = state
                reanchored.side = .right
                reanchored.pinnedEnd = text.selection.upperBound
                reanchored.focusLineDistance = nil
                return refinement(
                    [stepRight] + toLineStart + toDocumentStart, .set(reanchored))
            }
            var reanchored = state
            reanchored.side = .right
            reanchored.pinnedEnd = text.selection.location + toNewline + 1
            reanchored.focusLineDistance = nil
            return refinement(
                [collapseLeft, stepDown] + toDocumentStart, .set(reanchored))
        }
    }

    // MARK: - wise switch (⑥ `v`→`V`, ⑦ `V`→`v`)

    /// ⑥ `v`→`V` — line rounding on the anchor side too: re-anchoring re-establishes the anchor at
    /// the line start (forward form) or right after the line end (backward form) and re-extends to
    /// the focus line. Unlike the fallback (`.discard`), the state is fully established after the
    /// switch and the session continues.
    ///
    /// `originalCaret` is **not kept** — ⑦'s column approximation ("Vim cursor column = the
    /// original caret's column") holds only in a session entered with `V` (because ⑤ skips every
    /// column move). In a session that went through charwise, the Vim cursor is at the focus F,
    /// and F's column has nothing to do with the anchor column, so putting the anchor in would make
    /// ⑦ produce "the wrong range, exactly". What is unknown is left unknown so ⑦ skips honestly.
    private static func roundToLinewiseRefinement(
        _ state: VisualAnchorState, _ text: FocusedText, _ profile: ResolvedProfile
    ) -> Refinement {
        // The line distance k (the number of newlines inside the selection) is proven only when
        // the selection fits entirely in the window.
        guard state.wise == .charwise, let lineSpan = text.newlinesInsideSelection else {
            return .unproven
        }
        switch state.side {
        case .left:
            // `←` (collapse to A), `Cmd-←` (anchor line start), then `Shift-↓ ×(k+1)` — starting
            // from column 0, it lands only on line starts, and on the last line it saturates to
            // the document end (harmless, the same result as Vim's V on the last line).
            guard let toLineStart = text.charactersToLineStart,
                let extend = MotionKeyMapper.selectionStrokes(for: .lineDown, profile: profile)
            else { return .unproven }
            let lineStart = state.anchor - toLineStart
            return refinement(
                [collapseLeft, stepLineStart] + repeated(extend, lineSpan + 1),
                .set(
                    VisualAnchorState(
                        anchor: lineStart, wise: .linewise, side: .left, pinnedEnd: lineStart,
                        processID: state.processID, originalCaret: nil,
                        focusLineDistance: lineSpan)))
        case .right:
            // `→` (collapse to A+1), `↓, Cmd-←` (right after the anchor line's end), then
            // `Shift-↑ ×(k+1)`. The anchor line's newline (= the guarantee of the `↓` landing and
            // the material for pinnedEnd) and the anchor line start (material for the logical
            // anchor) must be proven in the window. A line-start distance ≥ 1 also proves that A
            // itself is not a newline (with 0, the notion of an anchor line does not hold).
            guard let toNewline = text.newlineDistanceAfterSelectionEnd,
                let toLineStart = text.selectionEndCharactersToLineStart, toLineStart > 0,
                let extend = MotionKeyMapper.selectionStrokes(for: .lineUp, profile: profile)
            else { return .unproven }
            return refinement(
                [stepRight, stepDown, stepLineStart] + repeated(extend, lineSpan + 1),
                .set(
                    VisualAnchorState(
                        anchor: text.selection.upperBound - toLineStart, wise: .linewise,
                        side: .right,
                        pinnedEnd: text.selection.upperBound + toNewline + 1,
                        processID: state.processID, originalCaret: nil,
                        focusLineDistance: -lineSpan)))
        }
    }

    /// ⑦ `V`→`v` — reselects **only when both** the original caret P and the focus line distance d
    /// are known. If either is unknown (through `gg`/`G`, a verification or read failure, a
    /// session made by ⑥), it is the current `nil` (an honest skip) — an approximate reselection
    /// makes "the wrong range, exactly", and since a destructive operator follows here, that is
    /// worse than a skip (`20260805_keyboard-visual-anchor-reanchor-stateless-fallback.md`).
    ///
    /// The focus column of the reselection is approximated by P's column — ⑤ skips every column
    /// move in a `V` session, so Vim's cursor column is indeed still P's column. But **the window
    /// must prove a character at that column really exists on the focus line**: when the line is
    /// shorter than the column, the Vim cursor clamps *onto* the last letter while the macOS caret
    /// clamps to *after* the last letter (the newline offset), so the final inclusive stroke picks
    /// up the newline — a superset where the following `d` joins lines.
    private static func restoreToCharwiseRefinement(
        _ state: VisualAnchorState, _ text: FocusedText, _ profile: ResolvedProfile
    ) -> Refinement {
        guard state.wise == .linewise, let caret = state.originalCaret,
            let distance = state.focusLineDistance
        else { return .unproven }
        // Cap on column and line distance — the position prefix is proportional to the column and
        // the re-extension to the line distance, multiplied by the pacing (5ms/stroke), and a
        // paced group is atomic (no abort inside), so beyond the cap it retreats to an honest
        // skip. A value tuned by dogfooding measurements (`20260805_keyboard-visual-anchor-reanchor-stateless-fallback.md`).
        let column = caret - state.anchor
        guard column >= 0, column <= Self.reselectSpanClamp,
            abs(distance) <= Self.reselectSpanClamp
        else { return .unproven }
        if distance >= 0 {
            guard state.side == .left,
                // A character at the target column must really exist on the focus line (the last
                // line inside the selection) — the superset block above. Without a proof (short
                // window, empty line, column beyond the line) it skips.
                let focusLineLength = text.selectionLastLineLength, column < focusLineLength,
                let down = MotionKeyMapper.selectionStrokes(for: .lineDown, profile: profile),
                let inclusive = MotionKeyMapper.selectionStrokes(
                    for: .charRight, profile: profile)
            else { return .unproven }
            // `←` (collapse to the anchor line start), `→ ×column` (to P), `Shift-↓ ×d` (column
            // preserved), `Shift-→` (inclusive +1) → `[P, focus line's column position +1)`.
            return refinement(
                [collapseLeft] + repeated([stepRight], column) + repeated(down, distance)
                    + inclusive,
                .set(
                    VisualAnchorState(
                        anchor: caret, wise: .charwise, side: .left, pinnedEnd: caret,
                        processID: state.processID, originalCaret: nil,
                        focusLineDistance: nil)))
        }
        guard state.side == .right,
            // The backward form's focus line is the selection's first line — the left end must be
            // proven to be a line start to measure that line's length, and the existence of a
            // character at the target column is the same superset block as above.
            text.isAtLineStart,
            let focusLineLength = text.newlineDistanceAfterSelectionStart,
            column < focusLineLength,
            // If `→ ×(column+1)` leaves the anchor line (the entry caret was at the line end), it
            // crosses the newline and the column collapses to 0 — the anchor line's length is
            // derived from `pinnedEnd` (right after the anchor line's end).
            column < state.pinnedEnd - 1 - state.anchor,
            let up = MotionKeyMapper.selectionStrokes(for: .lineUp, profile: profile),
            let adjust = MotionKeyMapper.selectionStrokes(for: .charLeft, profile: profile)
        else { return .unproven }
        // `→` (collapse to right after the anchor line's end), `↑` (column 0 preserved — the anchor
        // line start), `→ ×(column+1)` (to P+1), `Shift-↑ ×|d|` (column preserved), `Shift-←`
        // (inclusive correction)
        // → `[focus line's column position, P+1)`.
        return refinement(
            [stepRight, stepUp] + repeated([stepRight], column + 1)
                + repeated(up, -distance) + adjust,
            .set(
                VisualAnchorState(
                    anchor: caret, wise: .charwise, side: .right, pinnedEnd: caret + 1,
                    processID: state.processID, originalCaret: nil, focusLineDistance: nil)))
    }

    /// Builds `.refined` — whether a refinement sequence is paced is decided in this one place:
    /// multi-stroke (2 or more) means it gets gaps between strokes. A single stroke has no gap at
    /// all, so the value is meaningless.
    private static func refinement(
        _ strokes: [KeyStroke], _ anchor: VisualAnchorUpdate
    ) -> Refinement {
        .refined(VisualStrokes(strokes: strokes, anchor: anchor, paced: strokes.count >= 2))
    }

    /// The state change when a stateless sequence goes out — the refinement path presupposes that
    /// the fallback path never leaves the state stale.
    private static func update(
        for action: VimAction, from context: VisualAnchorContext
    ) -> VisualAnchorUpdate {
        switch action {
        case .beginSelection(let linewise):
            return establishment(linewise: linewise, from: context)

        case .extendSelection:
            // The charwise fallback is `.unchanged` — even if a backward fallback passes the app
            // anchor, the next action's self-verification catches and discards it (demotion =
            // safe). A linewise session **narrows the focus line distance to unknown**: only the
            // app knows the landing after a fallback extension, so keeping the known value would
            // make `V`→`v` reselect wrongly with a stale distance.
            guard case .session(var state, _) = context, state.wise == .linewise else {
                return .unchanged
            }
            state.focusLineDistance = nil
            return .set(state)

        case .switchSelectionWise:
            // The only switch that gets posted is `v`→`V` (`V`→`v` was filtered to `nil` by the
            // delegation above). The fallback rounds only the focus side, so the wise and the
            // logical anchor disagree with the state while the app anchor stays the same, and it
            // **falsely passes** self-verification — for a switch refinement (⑥) could not prove,
            // discarding is the only honest option.
            return .discard

        case .clearSelection:
            return .discard

        default:
            // Unreachable — the delegation above already filtered anything outside the Visual
            // vocabulary to `nil`.
            return .unchanged
        }
    }

    /// Entry establishment — the only place where an anchor state is born.
    ///
    /// Every failure is `.discard`: a new entry never leaves the old session behind. An entry not
    /// proven to be a caret (`v` on a live selection) or a `V` whose line start is not proven (the
    /// window does not reach the line start) would, if established by approximation, make "the
    /// wrong anchor, exactly", so not establishing is the conservative direction — the entry
    /// sequence itself still goes out (stateless fallback).
    private static func establishment(
        linewise: Bool, from context: VisualAnchorContext
    ) -> VisualAnchorUpdate {
        guard case .establishing(let text, let processID) = context,
            text.selection.length == 0
        else {
            return .discard
        }
        let caret = text.selection.location
        guard linewise else {
            // `v` — the entry `Shift-→` makes `[P, P+1)`, so the app anchor is the left end P.
            return .set(
                VisualAnchorState(
                    anchor: caret, wise: .charwise, side: .left, pinnedEnd: caret,
                    processID: processID, originalCaret: nil, focusLineDistance: nil))
        }
        // `V` — the entry `Cmd-←, Shift-↓` pins the anchor at the line start. This sequence
        // destroys the original caret, so now is the only chance to keep it (the source of the
        // `V`→`v` restore).
        guard let toLineStart = text.charactersToLineStart else { return .discard }
        let lineStart = caret - toLineStart
        return .set(
            VisualAnchorState(
                anchor: lineStart, wise: .linewise, side: .left, pinnedEnd: lineStart,
                processID: processID, originalCaret: caret, focusLineDistance: 0))
    }

    /// `family` is unused. It stays so even now that the resolver is attached because **it was
    /// decided not to make per-family Visual sequences** — the TextArea sequence converges
    /// naturally in a TextField too, and non-text filtering is handled entirely by the adapter
    /// gate. It is kept in the signature to leave room for families to actually diverge in M5 AX.
    /// The profile affects only `extendSelection` (the motion vocabulary) — entry, wise switch and
    /// collapse are not motions but **session mechanisms**, so they keep literal sequences. If
    /// this boundary turns out wrong in real use (e.g. the entry sequence also breaks in an app
    /// with overrides), it is revisited in dogfooding.
    static func keyStrokes(
        for action: VimAction, family: ElementFamily, profile: ResolvedProfile = .empty
    ) -> [KeyStroke]? {
        switch action {
        case .beginSelection(let linewise):
            return linewise ? enterLinewise : enterCharwise

        case .extendSelection(let motion):
            // Overrides propagate automatically, disable is `nil` (an honest skip) — passes on the
            // result of the single `MotionKeyMapper` lookup point as is.
            return MotionKeyMapper.selectionStrokes(for: motion, profile: profile)

        case .switchSelectionWise(let linewise):
            // `V`→`v` is unsupported statelessly — line rounding destroys the original endpoint,
            // so there is no inverse operation to undo it (⑦ refinement solves it only by keeping
            // it before posting). Posting nothing is the same as no-post, but only `nil` gets
            // caught in the skip log and shows up in step 4's "no swallowing without a log" check.
            return linewise ? roundFocusToLine : nil

        case .clearSelection:
            return [collapseLeft]

        default:
            // Not putting an exhaustive switch on `VimAction` is the contract.
            return nil
        }
    }

    /// `v` — Vim's charwise Visual is inclusive, so the cursor character is already taken at
    /// entry. Left as no-post, `vd` and `vy` would fire the operator at an empty selection and do
    /// nothing, and on exit `clearSelection`'s `←` would find no selection to collapse and drift
    /// the caret left. On an empty selection, `Cmd-X` in the VS Code and JetBrains family can even
    /// cut a whole line.
    /// The price is that backward moves in the stateless fallback get worse — the focus starts
    /// from P+1, so `vb` and `vh` become an empty selection. Still, an empty selection is visible
    /// and the price of no-post is destructive, so the entry is kept.
    /// Rejected: reading whether a selection exists in `clearSelection` and posting `←`
    /// conditionally (needs a screen read), and a `Shift-→` correction on the operator side (eats
    /// one more character when a selection already exists, as in `vld`).
    /// Accepted edges: at the document end `Shift-→` saturates and the drift comes back, and at a
    /// line end it grabs the newline so `vd` joins lines.
    private static let enterCharwise = [KeyStroke(kVK_RightArrow, [.maskShift])]

    /// `V` — the whole current line including its newline. The same sequence as `dd`'s selection
    /// prefix (consistent with `EditKeyMapper`'s delete/yank linewise rounding).
    private static let enterLinewise = [
        KeyStroke(kVK_LeftArrow, [.maskCommand]),
        KeyStroke(kVK_DownArrow, [.maskShift]),
    ]

    /// `v`→`V` fallback — pushes the focus to the next line's start so that **only the focus
    /// line** includes its newline. The anchor is pinned in the app and cannot be touched
    /// statelessly (⑥ refinement solves it with a re-anchor). Not `Shift-↓` alone because the
    /// focus is at an arbitrary column — `↓` preserves the column and drops into the middle of the
    /// next line.
    private static let roundFocusToLine = [
        KeyStroke(kVK_DownArrow, [.maskShift]),
        KeyStroke(kVK_LeftArrow, [.maskShift, .maskCommand]),
    ]

    /// Collapses the selection to its left end (= the range start) — a single rule shared with the
    /// yank collapse of Normal edits, and in re-anchors the prefix that re-establishes the left
    /// end. A session mechanism like entry, so it is a literal that does not go through the
    /// motion mapping.
    private static let collapseLeft = KeyStroke(kVK_LeftArrow)

    /// On a selection it collapses to the right end (the re-anchor prefix — a one-stroke shortcut
    /// equivalent to the 2 strokes `←,→`), and on a caret it moves one cell forward (the position
    /// prefix of `V`→`v`). A literal like `collapseLeft`.
    private static let stepRight = KeyStroke(kVK_RightArrow)

    /// Vertical moves for the re-anchor and reselection prefixes — land on the next/previous line
    /// with the column preserved. Literals.
    private static let stepDown = KeyStroke(kVK_DownArrow)
    private static let stepUp = KeyStroke(kVK_UpArrow)

    /// The line-start prefix (`Cmd-←`) — used when the `v`→`V` re-establishment moves the anchor to
    /// the line start. A literal.
    private static let stepLineStart = KeyStroke(kVK_LeftArrow, [.maskCommand])

    /// Shared cap on the column and line distance of the `V`→`v` reselection — the position prefix
    /// is proportional to the column and the re-extension to the line distance, and a paced group
    /// is atomic with no abort inside, so runaways are cut here.
    /// A value tuned by dogfooding measurements (`20260805_keyboard-visual-anchor-reanchor-stateless-fallback.md`).
    private static let reselectSpanClamp = 32

    /// Repetition proportional to a count or distance — same shape as `EditKeyMapper.repeated`.
    private static func repeated(_ strokes: [KeyStroke], _ count: Int) -> [KeyStroke] {
        count > 0 ? Array(repeating: strokes, count: count).flatMap { $0 } : []
    }
}
