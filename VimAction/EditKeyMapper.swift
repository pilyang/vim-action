//
//  EditKeyMapper.swift
//  VimAction
//

import Carbon.HIToolbox
import CoreGraphics
import Foundation
import VimEngine

/// `.edit(Operator, TextRange)` → a synthetic keystroke sequence. A pure function like
/// `MotionKeyMapper`; the CGEvent conversion happens outside the mapper, on the post serial queue.
///
/// Almost every edit has one shape: **select the range with Shift+motion, then 1 operator
/// stroke**. The selection strokes all come from reusing the motion mapping (`select(_:)`), so even
/// the 3-stroke combinations of `w` and `^` work as selection extensions with no extra rules.
///
/// The one exception is Visual's `.selection` — a selection already exists on screen, so there is
/// no selection sequence, and yank's collapse is handled entirely by the `clearSelection` the
/// engine emits right after.
///
/// A `nil` return has two meanings: **unsupported in this family**, or **invalid as proven by the
/// read** (a combination that is a no-op in Vim). The adapter asks again with `text: nil` to tell
/// them apart (`classifyEdit`), and either way it is a skip + log, not a failure. It must be
/// distinct from "an empty array" so that no swallowing without a log happens.
///
/// `text` (the read around the caret) is **only an input to refinement, not a condition for
/// execution** — if it is `nil` or the window cannot provide evidence, the stateless sequence
/// below goes out as is. Refinement branches only on the read's **success** path, and every such
/// branch goes through `Refinement`.
///
/// The profile's motion overrides and disables propagate as is through the `MotionKeyMapper`
/// lookups (`move`/`select`) — if a disabled motion appears in any piece of the sequence, the
/// `guard let` lifts the nil and **the whole edit** becomes an honest skip (a partial sequence is a
/// destructive execution and is forbidden).
nonisolated enum EditKeyMapper {
    static func keyStrokes(
        for op: VimAction.Operator,
        range: VimAction.TextRange,
        family: ElementFamily,
        profile: ResolvedProfile = .empty,
        text: FocusedText? = nil
    ) -> [KeyStroke]? {
        // The family check comes **first of all** — it must precede the `.selection` early return.
        // Placed after it, `Cmd-X` would go out to a live selection even in non-text, and in
        // Finder that is a file move.
        switch family {
        case .textArea, .textField:
            // **An intended convergence** — no TextField-specific sequence is made. In a
            // single-line field the TextArea sequence converges to the same result on its own
            // (`Shift-↓` in an address bar selects to the end), and a dedicated branch would, when
            // the role is misreported, worsen a one-line `dd` in a multi-line search field into
            // deleting everything.
            break

        case .nonText, .unresolved:
            // The adapter gate filters these first, so they are not actually reached. Keeping the
            // block is a safeguard against a future change that moves the gate into the mapper.
            // `.unresolved` is on the same side for the same reason as the gate — edits are held
            // back while unknown (`20260801_element-family-resolution.md`).
            return nil
        }
        // `.selection` is **outside** the family branch: `Cmd-X`/`Cmd-C` on an existing selection
        // is the same in a TextField too, and above all it must avoid the `←` that
        // `operatorStrokes(for:profile:)` unconditionally appends to yank.
        if case .selection = range {
            return op == .yank ? [copy] : [cut]
        }
        guard let selection = textAreaSelection(op, range, profile, text),
            let operatorKeys = operatorStrokes(for: op, profile: profile)
        else { return nil }
        return selection + operatorKeys
    }

    /// Whether this range asks for the read around the caret — **if it does not ask, there is no
    /// AX round trip either** (the read is lazy).
    ///
    /// The adapter decides whether to read by this value, so the range table is not copied into
    /// the adapter. It pairs with the refinement below, and tests pin that the two do not diverge
    /// (= for a range that does not ask, `text` cannot change the sequence) — if they diverged, the
    /// refinement would stay in the code and be dead forever.
    ///
    /// **Widening it is not free**: every range that enters here costs one AX round trip per action
    /// (measured on Notion: ~7ms). That is why `.line` (`dd`) and `.linewiseMotion(.lineDown)`
    /// (`dj`) are left out — soft-wrapped logical lines are not resolved by this read, so there is
    /// no reason to ask.
    static func consultsFocusedText(_ range: VimAction.TextRange) -> Bool {
        switch range {
        case .motion:
            return true
        case .linewiseMotion(.lineUp, _):  // edge 2 — `dk` on the first line
            return true
        case .linewiseMotion(.documentStart, _):  // edge 4 — `dgg` on the last line
            return true
        case .textObject(.word(.inner)):  // the word run the caret is on
            return true
        default:
            return false
        }
    }

    /// What the read proved about the stateless sequence.
    ///
    /// **`unproven` being the default is the contract** — even as motions or cases grow, behavior
    /// stays current until a proof is explicitly established, and no silent suppression or silent
    /// reassembly appears.
    private enum Refinement {
        /// A combination invalid in Vim — the whole edit becomes an honest skip (the selection
        /// strokes do not go out either).
        case invalid
        /// A more exact selection sequence. The caller appends the operator suffix as is.
        case selection([KeyStroke])
        /// Not proven — go with the current stateless sequence.
        case unproven
    }

    /// Refinement of `.motion` ranges — accepted edges 1, 3 and 5 and `^` branch here.
    ///
    /// With a live selection (`length > 0`) everything is `unproven`: it cannot be proven where the
    /// selection we would make starts, and that selection is itself the result of synthetic events
    /// we delivered asynchronously, so it is the spot where the read is most likely stale.
    private static func motionRefinement(
        _ motion: Motion, _ isChangeWord: Bool, _ count: Int, _ profile: ResolvedProfile,
        _ text: FocusedText
    ) -> Refinement {
        guard text.selection.length == 0 else { return .unproven }
        switch motion {
        case .charRight:
            return charRightRefinement(count, profile, text)

        case .charLeft:
            return charLeftRefinement(count, profile, text)

        case .wordForward:
            // Edge 3 — with no next word start, the last backward stroke of the 3 strokes
            // (`Opt-→ ×2, Opt-←`) passes the anchor and grabs the **caret's left**. Only the
            // current word remains, so Vim's `w` also stops at that word's end, which is exactly
            // the 1 stroke of `e` — regardless of the count (no words remain).
            //
            // Not using the alternative of issuing `Shift-→` as many times as the offset is
            // intentional: **the read is the basis for the branch, not for the stroke count.** A
            // position-relative single stroke does not invert even when the read is stale.
            // `Shift-Cmd-→` (to the line end) also matches Vim up to trailing blanks, but `Cmd-→`
            // works by visual line and stops in the wrong place in a wrapped paragraph — rejected.
            guard text.provesNoWordStartAhead, let strokes = select(.wordEndForward, profile) else {
                return .unproven
            }
            return .selection(strokes)

        case .wordEndForward:
            if isChangeWord, count == 1 {
                return changeWordRefinement(profile, text)
            }
            // At the document end `Opt-→` does not move — zero width, so only the operator goes
            // out.
            return text.isAtDocumentEnd ? .invalid : .unproven

        case .wordBackward:
            return text.isAtDocumentStart ? .invalid : .unproven

        case .lineEnd:
            return text.isAtLineEnd ? .invalid : .unproven

        case .lineStart:
            return text.isAtLineStart ? .invalid : .unproven

        case .lineFirstNonBlank:
            // `false` on an all-blank line — `^` on such a line is not a no-op but a separate
            // malfunction that crosses over to the next line, so suppressing it here would swallow
            // a real edit.
            return text.isAtLineFirstNonBlank ? .invalid : .unproven

        default:
            return .unproven
        }
    }

    /// Line boundary of forward charwise (`x`, `dl`) — accepted edge 1.
    ///
    /// At a line end `Shift-→` is not zero width but **picks up the newline** and joins lines.
    /// Vim's cursor sits on a character, so that spot is "on the last letter", and `x` deletes that
    /// letter — so the selection direction is flipped in this one spot only. **This model is not
    /// extended to other motions** (`dh` below stays on the caret model). If the line is empty
    /// there is no letter to delete, so it is invalid.
    ///
    /// Away from the line end it only clamps by the number of letters left — `min` is capped by the
    /// count, so the worst case with a stale read does not exceed the current behavior (picking up
    /// the newline).
    private static func charRightRefinement(
        _ count: Int, _ profile: ResolvedProfile, _ text: FocusedText
    ) -> Refinement {
        guard let remaining = text.charactersToLineEnd else { return .unproven }
        guard remaining == 0 else {
            guard remaining < count, let stroke = select(.charRight, profile) else {
                return .unproven
            }
            return .selection(repeated(stroke, remaining))
        }
        guard let before = text.charactersToLineStart else { return .unproven }
        guard before > 0 else { return .invalid }
        guard let stroke = select(.charLeft, profile) else { return .unproven }
        return .selection(stroke)
    }

    /// Line boundary of backward charwise (`dh`, `X`) — the mirror of edge 1, but **the direction
    /// is not flipped**. Vim's `h` does not cross to the previous line, so at a line start it is
    /// simply invalid (the document start is a special case of that).
    private static func charLeftRefinement(
        _ count: Int, _ profile: ResolvedProfile, _ text: FocusedText
    ) -> Refinement {
        guard let remaining = text.charactersToLineStart else { return .unproven }
        guard remaining > 0 else { return .invalid }
        guard remaining < count, let stroke = select(.charLeft, profile) else { return .unproven }
        return .selection(repeated(stroke, remaining))
    }

    /// Refinement of the `cw` special case — Vim's `cw` changes **only up to the end of the run the
    /// cursor is on**.
    ///
    /// A single `Shift-Opt-→` is right only when the cursor is in the middle of a run. When the
    /// cursor is on the run's **last letter**, macOS skips to the end of the next word while Vim
    /// changes only that one letter, and on whitespace Vim changes up to the next word start (=
    /// only the remaining blanks) — in both cases a single `Shift-→` from the run's last letter is
    /// exact.
    ///
    /// When the caret is at a line end, the Vim cursor is on that line's last letter, so the
    /// direction flips to `Shift-←`. If that spot is the document end, this overrides session 1's
    /// zero-width suppression — the same logic as edge 1 turning a document-end `x` from
    /// suppression into reassembly, and the only invalid case left is **an empty document**.
    ///
    /// **A real `ce` or `de` never comes here**: Vim's `e` jumps from a word end to the next word
    /// end, so the current `Shift-Opt-→` is right there. That is why whether it was retargeted is
    /// carried into the check.
    private static func changeWordRefinement(
        _ profile: ResolvedProfile, _ text: FocusedText
    ) -> Refinement {
        if text.caretIsAtRunEnd, let stroke = select(.charRight, profile) {
            return .selection(stroke)
        }
        if text.runClassBeforeLineEnd != nil, let stroke = select(.charLeft, profile) {
            return .selection(stroke)
        }
        return text.isAtDocumentEnd ? .invalid : .unproven
    }

    /// Refinement of `iw` — **never returns invalid** (there is no spot where `iw` is invalid in
    /// Vim).
    ///
    /// If the run is 1 character, that character is the range (one space, one-character
    /// punctuation, a one-letter word). When the caret is at a line end, the Vim cursor is on the
    /// last letter, and only when that letter is a keyword does `Shift-Opt-←` go back exactly to
    /// that word's start — on a punctuation run macOS crosses into the previous word and the proof
    /// does not hold.
    private static func innerWordRefinement(
        _ profile: ResolvedProfile, _ text: FocusedText
    ) -> Refinement {
        guard text.selection.length == 0 else { return .unproven }
        if text.caretRunIsSingleCharacter, let stroke = select(.charRight, profile) {
            return .selection(stroke)
        }
        if text.runClassBeforeLineEnd == .keyword, let stroke = select(.wordBackward, profile) {
            return .selection(stroke)
        }
        return .unproven
    }

    /// Refinement of `.linewiseMotion` ranges — accepted edges 2 and 4.
    private static func linewiseRefinement(
        _ motion: Motion, _ count: Int, _ op: VimAction.Operator, _ profile: ResolvedProfile,
        _ text: FocusedText
    ) -> Refinement {
        guard text.selection.length == 0 else { return .unproven }
        switch motion {
        case .lineUp:
            // Edge 2 — if there are fewer lines above than the count, Vim treats the whole command
            // as invalid. The current sequence saturates `↑` at the document start, extends
            // downward, and **deletes the lines below**.
            guard let above = text.linesAboveCaret else { return .unproven }
            return above < count ? .invalid : .unproven

        case .documentStart where op != .change:
            // Edge 4 — on the last line, the leading `↓` saturates to the line end and `Cmd-←`
            // comes back to the same line, so the last line drops out of the range. "Up from the
            // line end", which `cgg` already uses, is the right answer there — a reuse of an
            // existing combination, not a new stroke combination. Correcting with `Shift-↓` after
            // `Shift-Cmd-↑` was rejected: it moves the selection end, leaves part of the last line,
            // and keeps the Notion block-move problem.
            guard text.isOnLastLine, let lineEnd = move(.lineEnd, profile),
                let selection = select(.documentStart, profile)
            else { return .unproven }
            return .selection(lineEnd + selection)

        default:
            return .unproven
        }
    }

    /// The `cw` special case — Vim's cw changes only up to the word **end**, like ce (the adapter's
    /// share deferred by the engine). **The selection sequence and the saturation check going
    /// through the same function is the point**: retargeting only one side would make `cw`'s check
    /// look at a different motion from the sequence that actually goes out.
    ///
    /// Whether it was retargeted is returned too because `cw` and a real `ce` **diverge at a run
    /// end** — they receive the same `wordEndForward` yet need different refinements, so
    /// recomputing that fact anywhere other than here would split the two places.
    private static func retargeted(
        _ motion: Motion, for op: VimAction.Operator
    ) -> (motion: Motion, isChangeWord: Bool) {
        guard op == .change, motion == .wordForward else { return (motion, false) }
        return (.wordEndForward, true)
    }

    /// Range → selection strokes (TextArea family).
    ///
    /// Refinement adds **only one branch per range**: if the read proves it, that sequence;
    /// otherwise the stateless sequence below as is. A range for which `consultsFocusedText` is
    /// false must have no place that looks at `text` at all — the adapter does not even read for
    /// such ranges.
    private static func textAreaSelection(
        _ op: VimAction.Operator, _ range: VimAction.TextRange, _ profile: ResolvedProfile,
        _ text: FocusedText?
    ) -> [KeyStroke]? {
        switch range {
        case .motion(let motion, let count):
            let target = retargeted(motion, for: op)
            if let text {
                switch motionRefinement(
                    target.motion, target.isChangeWord, count, profile, text)
                {
                case .invalid: return nil
                case .selection(let strokes): return strokes
                case .unproven: break
                }
            }
            guard let selection = select(target.motion, profile) else { return nil }
            return repeated(selection, count)

        case .line(let count):
            guard let lineStart = move(.lineStart, profile),
                let lines = extendLines(count, op, profile)
            else { return nil }
            return lineStart + lines

        case .linewiseMotion(let motion, let count):
            if let text {
                switch linewiseRefinement(motion, count, op, profile, text) {
                case .invalid: return nil
                case .selection(let strokes): return strokes
                case .unproven: break
                }
            }
            return linewiseMotionSelection(motion, count, op, profile)

        case .textObject(.word(.inner)):
            if let text {
                switch innerWordRefinement(profile, text) {
                case .invalid: return nil
                case .selection(let strokes): return strokes
                case .unproven: break
                }
            }
            // Approximation — overshoot the word end, return to the start to set the anchor, and
            // select to the end (same pattern as `^`). Only stepping back would grab the previous
            // word when the caret is at a word start.
            // Remaining accepted edge: when the caret is on a blank or punctuation run of **2 or
            // more characters**, it grabs the next word (Vim grabs that run). One-character runs
            // and line ends are resolved by the refinement above.
            guard let overshoot = move(.wordEndForward, profile),
                let back = move(.wordBackward, profile),
                let selection = select(.wordEndForward, profile)
            else { return nil }
            return overshoot + back + selection

        default:
            // aw, quote and bracket-pair objects (M5 AX) — unsupported. (The caller handles
            // `.selection` first.) Not putting an exhaustive switch on `TextRange` is the contract
            // that withstands new engine cases.
            return nil
        }
    }

    /// Linewise motion ranges. Absolute motions are asymmetric at document boundaries: `gg` grabs
    /// upward from the next line's start and takes exactly up to the current line's newline, but
    /// `G` has no newline below the last line, so one empty line remains — the Keyboard strategy
    /// cannot read document state and cannot detect this, so it is accepted.
    /// `dd` on the last line also leaves the same empty line. An unconditional Backspace
    /// correction was rejected because it destroys the previous line when not on the last line —
    /// no correction that is only conditionally right is applied to a destructive edit.
    /// Only `dgg` is exact because in that direction there really is a newline to take.
    private static func linewiseMotionSelection(
        _ motion: Motion, _ count: Int, _ op: VimAction.Operator, _ profile: ResolvedProfile
    ) -> [KeyStroke]? {
        switch motion {
        case .lineDown:
            // `dj` is the current line + count lines below.
            guard let lineStart = move(.lineStart, profile),
                let lines = extendLines(count + 1, op, profile)
            else { return nil }
            return lineStart + lines

        case .lineUp:
            // `dk` is count lines above + the current line — go up to the top line to set the
            // starting point, then extend downward.
            guard let lineStart = move(.lineStart, profile),
                let lineUp = move(.lineUp, profile),
                let lines = extendLines(count + 1, op, profile)
            else { return nil }
            return lineStart + repeated(lineUp, count) + lineStart + lines

        case .documentEnd:
            // delete and change share the sequence — the empty line left behind is exactly right
            // for change.
            guard let lineStart = move(.lineStart, profile),
                let selection = select(.documentEnd, profile)
            else { return nil }
            return lineStart + selection

        case .documentStart:
            if op == .change {
                guard let lineEnd = move(.lineEnd, profile),
                    let selection = select(.documentStart, profile)
                else { return nil }
                return lineEnd + selection
            }
            guard let lineStart = move(.lineStart, profile),
                let lineDown = move(.lineDown, profile),
                let selection = select(.documentStart, profile)
            else { return nil }
            return lineStart + lineDown + lineStart + selection

        default:
            return nil
        }
    }

    /// Line extension for linewise ranges. delete and yank take whole lines including the newline,
    /// and change turns only the last extension into a line-end extension so the line itself stays
    /// (Vim's `cc`).
    private static func extendLines(
        _ lines: Int, _ op: VimAction.Operator, _ profile: ResolvedProfile
    ) -> [KeyStroke]? {
        guard let lineDown = select(.lineDown, profile) else { return nil }
        guard op == .change else { return repeated(lineDown, lines) }
        guard let lineEnd = select(.lineEnd, profile) else { return nil }
        return repeated(lineDown, lines - 1) + lineEnd
    }

    /// The 1 operator stroke after the selection. `change` is a cut too — the engine has already
    /// transitioned to Insert, so there is no key to append, and landing on the clipboard also
    /// matches v1's "system clipboard = unnamed register" design (consistency with `p`). Only yank
    /// does not consume the selection, so a collapse follows.
    ///
    /// `.selection` does not take this path — `clearSelection` handles the collapse entirely, so
    /// appending another `←` here would push the caret one more cell.
    ///
    /// **It is internal because the AX edit hybrid is a second caller** — that side makes the
    /// selection with an AX range write and posts only this operator group. Sharing the function
    /// keeps the profile override and disable propagation of the yank collapse `←` from diverging
    /// between the two paths.
    static func operatorStrokes(
        for op: VimAction.Operator, profile: ResolvedProfile
    ) -> [KeyStroke]? {
        switch op {
        case .delete, .change:
            return [cut]
        case .yank:
            // Attaching to the left end = Vim's "move to the range start". Common to forward,
            // backward and linewise. The `char_left` override and disable reaching here too is
            // intentional — the collapse is the same motion, "one cell left in this app".
            guard let collapse = move(.charLeft, profile) else { return nil }
            return [copy] + collapse
        }
    }

    /// The motion strokes as is — used for the prefix that sets the selection's **starting point**.
    private static func move(_ motion: Motion, _ profile: ResolvedProfile) -> [KeyStroke]? {
        MotionKeyMapper.keyStrokes(for: motion, profile: profile)
    }

    /// Turns a motion into a selection extension — shares the same conversion as Visual's
    /// selection extension.
    private static func select(_ motion: Motion, _ profile: ResolvedProfile) -> [KeyStroke]? {
        MotionKeyMapper.selectionStrokes(for: motion, profile: profile)
    }

    /// The engine folds the two counts into their product before passing it — this only repeats.
    private static func repeated(_ strokes: [KeyStroke], _ count: Int) -> [KeyStroke] {
        count > 0 ? Array(repeating: strokes, count: count).flatMap { $0 } : []
    }

    /// Only the operator keys are ANSI key codes — unlike the arrows they are layout-dependent, so
    /// they go out as **logical key codes**. On non-QWERTY layouts the adapter substitutes the real
    /// key code right before posting (`20260806_non-qwerty-command-key-handling.md`).
    private static let cut = KeyStroke(kVK_ANSI_X, [.maskCommand])
    private static let copy = KeyStroke(kVK_ANSI_C, [.maskCommand])
}
