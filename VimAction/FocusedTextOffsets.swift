//
//  FocusedTextOffsets.swift
//  VimAction
//

import Foundation
import VimEngine

/// **Offset computation for the AX write path** — a pure-function layer that computes a motion's target
/// absolute offset from the window around the caret (`FocusedText`).
///
/// Being a separate namespace rather than an extension of `FocusedTextAnalysis` is the contract: **the run
/// classes differ.** Analysis treats non-ASCII as `other`, so runs count long and refinement falls toward
/// **giving up** (its conservative direction), while here non-ASCII must be `keyword` for `w`, `b` and `e` to
/// work in CJK documents. Two `runClass`es coexisting in the same extension would let call sites silently
/// pick the wrong one (`20260810_ax-offset-semantics-caret-model-vim-exact.md`).
///
/// **The UTF-16 plumbing is shared** — absolute ↔ window-relative conversion and the
/// `window.utf16.count == windowRange.length` guard use `FocusedText.offsetInWindow` as is.
///
/// **Scanning is per `Character` (grapheme cluster).** This differs from Analysis, which is per UTF-16 unit,
/// and the reason is this layer's safety rule itself: results must always sit on grapheme boundaries (session
/// 1 measured that Notion accepts a write in the middle of a surrogate pair without correcting it — this
/// invariant is the only line of defense), and the line terminator `\r\n` is one `Character` in Swift, so
/// stray `\r`s are eliminated at the source. Analysis is "predicates within ±1 character of the caret", so it
/// had no reason to change units.
///
/// The invariant **reads are grounds for branching, not for stroke counts** does not apply here — it is for
/// the keyboard path only (the stale-read window); on AX, reads and writes are synchronous on the same queue,
/// so that window structurally does not exist, and the offset is the means of execution itself.
nonisolated enum FocusedTextOffsets {
    /// The result for one motion — three states, isomorphic to `EditKeyMapper.Refinement` and
    /// `VisualKeyMapper.Refinement`.
    ///
    /// Collapsed into two states, places where "no-op is the right answer" (`k` on the first line, `l` at the
    /// line end) would be delegated to keyboard and the caret would actually move — honest skip and delegation
    /// must stay separate.
    enum Target: Equatable, Sendable {
        /// Invalid in Vim itself — an honest skip of just that action (no post, no write).
        case invalid
        /// The proven target **absolute UTF-16 offset** — goes to an AX caret write.
        case caret(Int)
        /// The window could not answer — delegate to keyboard. It happens **before** any write attempt, so double
        /// execution is impossible in principle; a separate axis from the no-fallback rule for failures **after**
        /// a write attempt.
        case unproven
    }

    /// The result for one span — three states, isomorphic to `Target`.
    enum Span: Equatable, Sendable {
        /// Invalid in Vim itself — an honest skip of just that action.
        case invalid
        /// The proven **absolute UTF-16 range** — goes to an AX range write.
        case range(NSRange)
        /// The window could not answer — delegate to keyboard.
        case unproven
    }

    /// One Visual result — emits the range together with **material for re-establishing the state**.
    ///
    /// Not using `Span` is the contract: Visual is the only vocabulary in which every action updates session
    /// state, so the range alone cannot build the next state. A switch **moves the logical anchor itself** (the
    /// new anchor for `v`→`V` is the anchor line start, which in the backward form lies in the middle of the
    /// range), and charwise `j`/`k` inherit the **desired column**. `side` and `pinnedEnd` are derived from the
    /// range and anchor, so they are not carried here (`VisualAnchorState.moved(to:anchor:column:)`).
    enum Selection: Equatable, Sendable {
        /// Invalid in Vim itself (including an unchanged range) — an honest skip of just that action.
        case invalid
        /// The proven **absolute UTF-16 range** + the new logical anchor + the new desired column (`nil` = unknown).
        case range(NSRange, anchor: Int, column: Int?)
        /// The window could not answer. Unlike the Normal path, **in an AX Visual session this is a skip, not
        /// delegation** — a stateless sequence on top of a range AX wrote is a coin toss on the destructive direction.
        case unproven
    }

    /// **Stick to line end** for the desired column — the counterpart of Vim's curswant MAXCOL. Measured: `j`/`k`
    /// after `$` stick to the line end (the terminator) regardless of line length, and the arithmetic always
    /// takes `min` first, so there is no overflow.
    static let lineEndColumn = Int.max

    /// The result for one insertion position. **There is no `.invalid`** — `o`, `O`, `p` and `P` have no invalid
    /// position in Vim. That is also why it is a separate type from `Span`: `Target`/`Span` fold "target ==
    /// current caret" into `.invalid`, but `o` at the line end is valid with target == caret. With the same type,
    /// `o` would silently die the moment the folding helper is reused.
    enum Insertion: Equatable, Sendable {
        /// The proven insertion caret.
        case at(Int)
        /// **Linewise `p` on the last line (no trailing newline)** — writes the caret at the document end, and
        /// the post group must be `[Return, Cmd-V]`. A naive document-end caret + `Cmd-V` was measured to
        /// corrupt by merging onto the last line, and a caret write alone cannot create the separating newline
        /// (measurement in the `CommandKeyMapper.pasteDelegatedGroups` doc).
        case appendingLine(Int)
        case unproven
    }

    /// Run classes that separate words. **All non-ASCII is `keyword`** — the exact opposite of
    /// `FocusedText.RunClass`, which is why this type lives in a separate namespace (doc above). A newline is a
    /// terminator belonging to no run, so it is not represented by this type.
    enum RunClass: Equatable, Sendable {
        case blank
        case keyword
        case punctuation
    }

    /// The motion's target caret offset.
    ///
    /// `j`/`k` (`.lineUp`/`.lineDown`) **do not come here** — assigning an offset loses the desired column, so
    /// delegation is settled. It defensively returns `.unproven` (if a caller passes one by mistake, it falls
    /// back to the current behavior).
    static func caretTarget(for motion: Motion, in text: FocusedText) -> Target {
        // On a live selection "where is the caret" is ambiguous — not a premise of Normal motions, so nothing is
        // proven (the same rule as the refinement table handling only `selection.length == 0`).
        guard text.selection.length == 0 else { return .unproven }

        switch motion {
        case .lineUp, .lineDown:
            return .unproven
        case .documentStart:
            // A constant endpoint, so it is proven regardless of the window.
            return moved(from: text.selection.location, to: 0)
        case .documentEnd:
            return moved(from: text.selection.location, to: text.characterCount)
        default:
            break
        }

        guard let window = Window(text) else { return .unproven }
        switch motion {
        case .charLeft:
            return window.result(window.charLeft())
        case .charRight, .charRightForAppend:
            // In the caret model `l` and `a` have the same target — the "on vs. after the last character"
            // distinction exists only in the block cursor model, and outside the three line-end vocabulary items
            // this project uses the caret model.
            return window.result(window.charRight())
        case .wordForward:
            return window.result(window.wordForward())
        case .wordBackward:
            return window.result(window.wordBackward())
        case .wordEndForward:
            return window.result(window.wordEndForward())
        case .lineStart:
            return window.result(window.lineStart())
        case .lineFirstNonBlank:
            return window.result(window.lineFirstNonBlank())
        case .lineEnd, .lineEndForAppend:
            // `$` and `A` are the same position in the caret model too (same reason as `l`/`a` above).
            return window.result(window.lineEnd())
        case .lineUp, .lineDown, .documentStart, .documentEnd:
            return .unproven  // Handled above — unreachable.
        }
    }

    /// Folds an absolute offset target into the three states — **target == current caret is `.invalid`**.
    /// There is no reason to send a no-op on an AX round trip, and the on-screen result equals an honest skip.
    private static func moved(from caret: Int, to target: Int) -> Target {
        target == caret ? .invalid : .caret(target)
    }

    // MARK: - Edit ranges

    /// The range of `.edit(op, range)` — the absolute span the AX range write targets.
    ///
    /// The answers must match `EditKeyMapper`'s refinement table (only the means differ). The three places where
    /// the table is **silent** were left empty because keyboard cannot query the window, so they follow Vim
    /// semantics — `dw` on the line's last word excludes the newline, linewise counts clamp, and only a 0-line
    /// move is invalid (all confirmed by measurement, `20260810_ax-offset-semantics-caret-model-vim-exact.md`).
    /// The preceding newline of linewise on the last line is not absorbed (`spanOverLines` doc).
    ///
    /// On a live selection the starting point cannot be proven, so everything is `.unproven` — the same rule as
    /// the refinement table's common trigger condition, and when `.selection` (Visual edit) comes here, the
    /// delegated result is exactly one `Cmd-X`/`Cmd-C` press, so even the meaning matches.
    static func editSpan(
        for op: VimAction.Operator, range: VimAction.TextRange, in text: FocusedText
    ) -> Span {
        guard text.selection.length == 0, let window = Window(text) else { return .unproven }
        switch range {
        case .motion(let motion, let count):
            // The `cw` retarget must happen only once, in the same place as `EditKeyMapper.retargeted`, so the
            // check and the execution do not diverge. Count 2 or more repeats `e`, as in the table.
            if op == .change, motion == .wordForward {
                return count == 1 ? window.changeWordSpan() : window.motionSpan(.wordEndForward, count)
            }
            return window.motionSpan(motion, count)

        case .line(let count):
            // The motion component of `dd` is "count−1 lines down" — count 1 has no motion, so it is always valid.
            return window.linewiseSpan(above: 0, below: count - 1, op: op)

        case .linewiseMotion(.lineDown, let count):
            return window.linewiseSpan(above: 0, below: count, op: op)

        case .linewiseMotion(.lineUp, let count):
            return window.linewiseSpan(above: count, below: 0, op: op)

        case .linewiseMotion(.documentStart, _):
            return window.spanToDocumentStart(op: op)

        case .linewiseMotion(.documentEnd, _):
            return window.spanToDocumentEnd(op: op)

        case .textObject(.word(.inner)):
            return window.innerWordSpan()

        default:
            // `.selection`, `aw`, quotes, bracket pairs — delegation (= the current keyboard path as is).
            // Not switching exhaustively over `TextRange` is the contract that survives new engine cases.
            return .unproven
        }
    }

    // MARK: - Hybrid insertion positions

    /// The insertion caret for `o`/`O` — line end / line start. Posting `Return` (and `O`'s return) is the mapper's job.
    ///
    /// **Not using `Span` is the contract**: `o` is valid even with the caret already at the line end, so it must
    /// not go through the "target == caret ⟹ invalid" folding.
    static func openLineInsertion(above: Bool, in text: FocusedText) -> Insertion {
        guard text.selection.length == 0, let window = Window(text) else { return .unproven }
        return window.insertion(above ? window.lineStart() : window.lineEnd())
    }

    /// The insertion caret for `p`/`P`. The per-wise rules target the same position as the prefix of
    /// `CommandKeyMapper.prefix(before:wise:profile:text:)` — charwise `p` is one character to the right but
    /// **stays at the caret at the line end** (the Vim cursor is on the last character), and linewise `p` is the
    /// next line's start, but `.appendingLine` on the last line.
    static func pasteInsertion(before: Bool, wise: PasteWise, in text: FocusedText) -> Insertion {
        guard text.selection.length == 0, let window = Window(text) else { return .unproven }
        switch (wise, before) {
        case (.charwise, true):
            // In Vim the insertion point of `P` is the caret itself — the same reason there is no prefix.
            return .at(text.selection.location)
        case (.charwise, false):
            return window.charwisePasteAfter()
        case (.linewise, true):
            return window.insertion(window.lineStart())
        case (.linewise, false):
            return window.linewisePasteAfter()
        }
    }

    // MARK: - Visual ranges

    /// The selection range for `v`/`V` entry — for `v` the one character the caret is on (inclusive), for `V`
    /// the caret's whole logical line (including the terminator).
    ///
    /// **Entry has no Vim-invalid case** — a place with no character to take, such as an empty line, is demoted
    /// to `.unproven` (keyboard fallback), not `.invalid`. Skipping the entry would leave screen and mode out of
    /// step, since the engine has already switched to Visual.
    static func visualEntrySelection(linewise: Bool, in text: FocusedText) -> Selection {
        guard text.selection.length == 0, let window = Window(text) else { return .unproven }
        let selection = linewise ? window.linewiseEntry() : window.charwiseEntry()
        if case .invalid = selection { return .unproven }
        return selection
    }

    /// The new selection range for `extendSelection(motion)` — computed from the logical anchor A and the focus end.
    ///
    /// Deriving the focus end (`side`) is part of the range arithmetic, so it takes the whole state — if the
    /// adapter derived it, the rule would exist in two places. Verifying `pinnedEnd` and the pid is the caller's
    /// (`VisualAnchorTracker`) job.
    static func visualExtendSelection(
        for motion: Motion, anchor: VisualAnchorState, in text: FocusedText
    ) -> Selection {
        guard text.selection.length > 0, let window = Window(text) else { return .unproven }
        let selection: Selection
        switch anchor.wise {
        case .linewise:
            // In a `V` session the 8 charwise motions do not change the range in Vim — no-post is the exact
            // behavior (`20260805_keyboard-visual-anchor-reanchor-stateless-fallback.md`). The desired column also
            // stays, so the `V`→`v` restore column matches the real Vim cursor column.
            guard !isCharwiseMotion(motion) else { return .invalid }
            selection = window.linewiseExtension(motion, anchor: anchor, in: text)
        case .charwise:
            selection = window.charwiseExtension(motion, anchor: anchor, in: text)
        }
        // If the result equals the current selection, the range is unchanged in Vim too — no-post is the exact
        // behavior, and there is no reason to rewrite the same range through AX (`vl` at a line end and `Vj` at
        // the document end come here). That action's desired column update is dropped too — `v$` with the caret
        // already at the line end is that case, and leaving only state at a no-post would need one more case, so
        // it is accepted.
        if case .range(let range, _, _) = selection, range == text.selection { return .invalid }
        return selection
    }

    /// The new selection range for `switchSelectionWise(linewise:)` — both directions, `v`↔`V`.
    ///
    /// The reason the keyboard path supports `V`→`v` only conditionally (the focus column cannot be proven from
    /// the window) does not exist on AX: `V` entry reads the original caret P **exactly**, and the window also
    /// answers the focus line start, so the column is a subtraction, not an estimate. Only the remaining proof
    /// failures (P unknown — the session was not built by ⑥; the window does not reach the line
    /// boundary) are `.unproven`, which becomes an honest skip in an AX session.
    static func visualSwitchSelection(
        toLinewise: Bool, anchor: VisualAnchorState, in text: FocusedText
    ) -> Selection {
        guard text.selection.length > 0, let window = Window(text) else { return .unproven }
        return toLinewise
            ? window.roundedToLines(anchor: anchor, in: text)
            : window.restoredToCharacters(anchor: anchor, in: text)
    }

    /// Motions that cannot change the range in a `V` session.
    private static func isCharwiseMotion(_ motion: Motion) -> Bool {
        switch motion {
        case .charLeft, .charRight, .charRightForAppend, .wordForward, .wordBackward,
            .wordEndForward, .lineStart, .lineFirstNonBlank, .lineEnd, .lineEndForAppend:
            return true
        case .lineUp, .lineDown, .documentStart, .documentEnd:
            return false
        }
    }

    /// Coordinate system for scanning within the window — a mapping between `Character` indices and absolute
    /// UTF-16 offsets.
    ///
    /// An index is a **position between characters**, in `0...characters.count`, and `offsets[i]` is that
    /// position's absolute offset (the last element is the window end). Results coming only from elements of
    /// this array is how the "always on a grapheme boundary" invariant is implemented.
    private struct Window {
        /// Scan result — an index, the window could not answer, or Vim-invalid.
        enum Step {
            case index(Int)
            case invalid
            case unproven
        }

        let characters: [Character]
        let offsets: [Int]
        /// The caret's character index. If the caret is not on a grapheme boundary, no window is built (init below).
        let caret: Int
        /// Total document length — the **constant endpoint** for `G`, `dG` and the last-line check. It is always a
        /// valid boundary even outside the window, so thanks to it `dgg`/`dG` are proven regardless of document size.
        let characterCount: Int
        let reachesDocumentStart: Bool
        let reachesDocumentEnd: Bool

        init?(_ text: FocusedText) {
            // The window length match guard and range check are shared with Analysis — passing them is itself
            // the proof that "this window may be used as grounds", so the returned relative offset is not used here.
            guard text.offsetInWindow(text.selection.location) != nil else { return nil }

            var characters: [Character] = []
            var offsets: [Int] = []
            var cursor = 0
            characters.reserveCapacity(text.window.count)
            offsets.reserveCapacity(text.window.count + 1)
            for character in text.window {
                offsets.append(text.windowRange.location + cursor)
                characters.append(character)
                cursor += character.utf16.count
            }
            offsets.append(text.windowRange.location + cursor)

            // If the caret is not on a boundary (the middle of a surrogate pair, etc.), this window proves
            // nothing — correcting and carrying on would write "precisely the wrong place".
            guard let caret = offsets.firstIndex(of: text.selection.location) else { return nil }

            self.characters = characters
            self.offsets = offsets
            self.caret = caret
            self.characterCount = text.characterCount
            self.reachesDocumentStart = text.windowRange.location == 0
            self.reachesDocumentEnd = text.windowRange.upperBound == text.characterCount
        }

        var count: Int { characters.count }

        /// Absolute offset → character index. **`nil` if not on a boundary** — the only lookup point for the
        /// invariant that results pass only through elements of `offsets`.
        func index(of offset: Int) -> Int? { offsets.firstIndex(of: offset) }

        /// Two absolute offsets → `Span`. The caller guarantees both ends are elements of `offsets` or the document
        /// boundary constants (`0`, `characterCount`). **Empty is `.invalid`** — a zero-width edit is a silent
        /// misbehavior that sends only the operator, so it is folded here.
        static func span(from lower: Int, to upper: Int) -> Span {
            guard lower < upper else { return .invalid }
            return .range(NSRange(location: lower, length: upper - lower))
        }

        /// Index step to insertion position. Unlike `Span`, **it does not fold** (the `Insertion` doc above).
        func insertion(_ step: Step) -> Insertion {
            guard case .index(let index) = step else { return .unproven }
            return .at(offsets[index])
        }

        func result(_ step: Step) -> Target {
            switch step {
            case .invalid: return .invalid
            case .unproven: return .unproven
            case .index(let index):
                return index == caret ? .invalid : .caret(offsets[index])
            }
        }

        // MARK: Character predicates

        /// Line terminators — `\r\n` (one `Character` in Swift), `\n`, `\r`, U+2028, U+2029.
        /// Scanning for `\n` alone leaves stray `\r`s in `\r\n` documents.
        static func isLineTerminator(_ character: Character) -> Bool {
            switch character {
            case "\r\n", "\n", "\r", "\u{2028}", "\u{2029}": return true
            default: return false
            }
        }

        /// Whitespace within a line — terminators are not included.
        static func isBlank(_ character: Character) -> Bool { character == " " || character == "\t" }

        /// Run class. Terminators belong to no run, so they are `nil`.
        static func runClass(_ character: Character) -> RunClass? {
            if isLineTerminator(character) { return nil }
            if isBlank(character) { return .blank }
            guard let ascii = character.asciiValue else {
                // **All non-ASCII is keyword** — this is where `w` works in CJK documents.
                return .keyword
            }
            let isKeyword =
                (ascii >= 0x30 && ascii <= 0x39) || (ascii >= 0x41 && ascii <= 0x5A)
                || (ascii >= 0x61 && ascii <= 0x7A) || ascii == 0x5F
            return isKeyword ? .keyword : .punctuation
        }

        func isTerminator(at index: Int) -> Bool {
            index >= 0 && index < count && Self.isLineTerminator(characters[index])
        }

        // MARK: Motions

        // The argument-less forms are thin delegations starting at the caret — the Visual extension must apply
        // the same motion from the **focus end**, not the caret, so the `from:` form is the body.

        /// `h` — a no-op in Vim at the line start (including the document start).
        func charLeft() -> Step { charLeft(from: caret) }

        func charLeft(from index: Int) -> Step {
            if index == 0 { return reachesDocumentStart ? .invalid : .unproven }
            if isTerminator(at: index - 1) { return .invalid }
            return .index(index - 1)
        }

        /// `l`, `a` — a no-op in Vim at the line end (including the document end).
        func charRight() -> Step { charRight(from: caret) }

        func charRight(from index: Int) -> Step {
            if index == count { return reachesDocumentEnd ? .invalid : .unproven }
            if isTerminator(at: index) { return .invalid }
            return .index(index + 1)
        }

        /// `0` — the start of the current logical line.
        func lineStart() -> Step { lineStartIndex(from: caret) }

        /// `$`, `A` — the end of the current logical line (before the terminator; the document end on the last line).
        func lineEnd() -> Step { lineEndIndex(from: caret) }

        /// `^` — the first non-blank from the line start. If the line is all whitespace, the line end (as in Vim).
        func lineFirstNonBlank() -> Step { lineFirstNonBlank(from: caret) }

        func lineFirstNonBlank(from origin: Int) -> Step {
            let start = lineStartIndex(from: origin)
            guard case .index(let index0) = start else { return start }
            var index = index0
            while index < count, !Self.isLineTerminator(characters[index]),
                Self.isBlank(characters[index])
            {
                index += 1
            }
            // If it stopped at the window end, there is no knowing whether the line really ends there.
            if index == count, !reachesDocumentEnd { return .unproven }
            return .index(index)
        }

        /// `w` — past the current run, skipping whitespace and newlines, to the next word's start. An empty line is also a stop.
        func wordForward() -> Step { wordForward(from: caret) }

        func wordForward(from origin: Int) -> Step {
            if origin == count { return reachesDocumentEnd ? .invalid : .unproven }
            var index = origin
            // On a non-blank, first go to the end of that run.
            if let own = Self.runClass(characters[index]), own != .blank {
                while index < count, Self.runClass(characters[index]) == own { index += 1 }
                if index == count, !reachesDocumentEnd { return .unproven }
            }
            // Skip whitespace and newlines — if a newline comes right after a newline, that empty line is a stop.
            while index < count {
                let character = characters[index]
                if !Self.isLineTerminator(character), !Self.isBlank(character) { break }
                if Self.isLineTerminator(character), isTerminator(at: index + 1) {
                    return .index(index + 1)
                }
                index += 1
            }
            if index == count, !reachesDocumentEnd { return .unproven }
            return .index(index)
        }

        /// `b` — skip whitespace and newlines backward, then to the start of that run.
        func wordBackward() -> Step { wordBackward(from: caret) }

        func wordBackward(from origin: Int) -> Step {
            if origin == 0 { return reachesDocumentStart ? .invalid : .unproven }
            var index = origin - 1
            while index >= 0 {
                let character = characters[index]
                if !Self.isLineTerminator(character), !Self.isBlank(character) { break }
                // An empty line (a terminator right before a terminator) is a stop, symmetric with `w`.
                if Self.isLineTerminator(character), index > 0, isTerminator(at: index - 1),
                    index < origin
                {
                    return .index(index)
                }
                index -= 1
            }
            if index < 0 { return reachesDocumentStart ? .index(0) : .unproven }
            guard let own = Self.runClass(characters[index]) else { return .unproven }
            while index > 0, Self.runClass(characters[index - 1]) == own { index -= 1 }
            // If the run reached the window's left end, it may continue further left.
            if index == 0, !reachesDocumentStart { return .unproven }
            return .index(index)
        }

        /// `e` — **after** the word's last character (caret model = the `Opt-→` position). If the cursor is already
        /// there (= the caret is on the run's last character), it jumps to the next word's end, as in Vim.
        func wordEndForward() -> Step { wordEndForward(from: caret) }

        func wordEndForward(from origin: Int) -> Step {
            if origin == count { return reachesDocumentEnd ? .invalid : .unproven }
            var index = origin
            // Inside a run, the end of this run — but on its last character, move on to the next run.
            if let own = Self.runClass(characters[index]), own != .blank {
                var end = index
                while end < count, Self.runClass(characters[end]) == own { end += 1 }
                if end == count, !reachesDocumentEnd { return .unproven }
                if end > origin + 1 { return .index(end) }
                index = end
            }
            // Skip whitespace and newlines, then the end of the next run.
            while index < count,
                Self.isLineTerminator(characters[index]) || Self.isBlank(characters[index])
            {
                index += 1
            }
            if index == count { return reachesDocumentEnd ? .index(count) : .unproven }
            guard let next = Self.runClass(characters[index]) else { return .unproven }
            while index < count, Self.runClass(characters[index]) == next { index += 1 }
            if index == count, !reachesDocumentEnd { return .unproven }
            return .index(index)
        }

        /// One motion step from an arbitrary origin — the entry point for the Visual extension to use the same table from the focus end.
        private func step(_ motion: Motion, from origin: Int) -> Step {
            switch motion {
            case .charLeft: return charLeft(from: origin)
            case .charRight, .charRightForAppend: return charRight(from: origin)
            case .wordForward: return wordForward(from: origin)
            case .wordBackward: return wordBackward(from: origin)
            case .wordEndForward: return wordEndForward(from: origin)
            case .lineStart: return lineStartIndex(from: origin)
            case .lineFirstNonBlank: return lineFirstNonBlank(from: origin)
            case .lineEnd, .lineEndForAppend: return lineEndIndex(from: origin)
            case .documentStart: return reachesDocumentStart ? .index(0) : .unproven
            case .documentEnd: return reachesDocumentEnd ? .index(count) : .unproven
            case .lineUp, .lineDown: return .unproven
            }
        }

        // MARK: Edit ranges

        /// `.motion` range — between the caret and the target. Motions without a special case repeat the step + clamp.
        func motionSpan(_ motion: Motion, _ count: Int) -> Span {
            switch motion {
            case .charRight:
                return charRightSpan(count)
            case .charLeft:
                return charLeftSpan(count)
            case .wordForward:
                return wordForwardSpan(count)
            case .wordEndForward, .wordBackward:
                return repeatedSpan(count) { step(motion, from: $0) }
            case .lineStart, .lineEnd, .lineFirstNonBlank:
                // Idempotent, so the count is ignored — keyboard repeats the same stroke too, so the answer is the same.
                return repeatedSpan(1) { step(motion, from: $0) }
            case .documentStart:
                return Self.span(from: 0, to: offsets[caret])
            case .documentEnd:
                return Self.span(from: offsets[caret], to: characterCount)
            case .lineUp, .lineDown, .charRightForAppend, .lineEndForAppend:
                // Line motions come only as `.linewiseMotion`, and the two append motions never come as edit ranges.
                return .unproven
            }
        }

        /// Applies the step `count` times and returns the span from the caret.
        ///
        /// **Clamping is Vim's behavior** — when fewer remain than the count, it goes as far as there is (measured:
        /// `d5l` with 2 characters left takes 2, `5dk` with 1 line above takes 1 line + the current line). Only not
        /// moving even one step is invalid, and that check is done by `span(from:to:)`'s "empty is `.invalid`".
        private func repeatedSpan(_ count: Int, _ step: (Int) -> Step) -> Span {
            var index = caret
            for _ in 0..<max(count, 1) {
                switch step(index) {
                case .unproven: return .unproven
                case .invalid: return boundedSpan(index)
                case .index(let next):
                    if next == index { return boundedSpan(index) }
                    index = next
                }
            }
            return boundedSpan(index)
        }

        /// Between the caret and the reached index — direction-independent; equal is `.invalid` (Vim no-op).
        private func boundedSpan(_ index: Int) -> Span {
            Self.span(from: offsets[min(index, caret)], to: offsets[max(index, caret)])
        }

        /// `x`, `dl` — at the line end the block cursor model applies (edge 1: deletes the last character); elsewhere
        /// it clamps to the characters left on the line. An empty line has nothing to delete, so it is invalid.
        private func charRightSpan(_ count: Int) -> Span {
            var index = caret
            while index - caret < count, index < self.count, !isTerminator(at: index) { index += 1 }
            // If it stopped at the window end without filling the count, there is no knowing whether the line really ends there.
            if index == self.count, index - caret < count, !reachesDocumentEnd { return .unproven }
            if index > caret { return Self.span(from: offsets[caret], to: offsets[index]) }
            guard case .index(let start) = lineStartIndex(from: caret) else { return .unproven }
            return caret > start ? Self.span(from: offsets[caret - 1], to: offsets[caret]) : .invalid
        }

        /// `dh`, `X` — symmetric with edge 1, but **the direction is not flipped**. Vim's `h` does not cross to the
        /// previous line, so at the line start it is simply invalid (the document start is a special case of that).
        private func charLeftSpan(_ count: Int) -> Span {
            var index = caret
            while caret - index < count, index > 0, !isTerminator(at: index - 1) { index -= 1 }
            if index == 0, caret - index < count, !reachesDocumentStart { return .unproven }
            return Self.span(from: offsets[index], to: offsets[caret])
        }

        /// `dw` — if the last word passed ends the line, **it does not cross the newline**. Measured in Vim: `dw`
        /// on `bar` in `"foo bar\nbaz"` deletes only `bar`, and with trailing whitespace it deletes to the line end.
        /// With a count, this applies only to the last step (`d2w` crosses the line — measured).
        private func wordForwardSpan(_ count: Int) -> Span {
            var index = caret
            for _ in 0..<max(count, 1) {
                switch wordForward(from: index) {
                case .unproven: return .unproven
                case .invalid: return clampedForwardSpan(index)
                case .index(let next):
                    if next == index { return clampedForwardSpan(index) }
                    index = next
                }
            }
            return clampedForwardSpan(index)
        }

        /// If what precedes the target (skipping in-line whitespace) is a line terminator, pull back to before that terminator.
        private func clampedForwardSpan(_ target: Int) -> Span {
            var scan = target - 1
            while scan >= 0, Self.isBlank(characters[scan]) { scan -= 1 }
            let end = scan >= 0 && isTerminator(at: scan) ? scan : target
            return Self.span(from: offsets[caret], to: offsets[end])
        }

        /// `cw` — Vim changes **only to the end of the run under the cursor** (on whitespace, just that whitespace run).
        /// With the caret at the line end the cursor is on the last character, so it is that one character.
        /// The same answer as `EditKeyMapper.changeWordRefinement`; real `ce` and `de` do not come here.
        func changeWordSpan() -> Span {
            if caret < count, !isTerminator(at: caret) {
                guard let own = Self.runClass(characters[caret]) else { return .unproven }
                var end = caret
                while end < count, Self.runClass(characters[end]) == own { end += 1 }
                if end == count, !reachesDocumentEnd { return .unproven }
                return Self.span(from: offsets[caret], to: offsets[end])
            }
            if caret == count, !reachesDocumentEnd { return .unproven }
            // At the line end (including the document end) — the one preceding character. An empty line or document has nothing to change.
            guard caret > 0, !isTerminator(at: caret - 1) else { return .invalid }
            return Self.span(from: offsets[caret - 1], to: offsets[caret])
        }

        /// `iw` — the whole run under the caret. At the line end, the run of the preceding character (line-end cursor model).
        /// Whitespace and punctuation runs of 2 or more characters become exact too, closing the stateless sequence's last edge.
        func innerWordSpan() -> Span {
            var index = caret
            if index == count || isTerminator(at: index) {
                if index == count, !reachesDocumentEnd { return .unproven }
                guard index > 0, !isTerminator(at: index - 1) else { return .invalid }
                index -= 1
            }
            guard let own = Self.runClass(characters[index]) else { return .invalid }
            var lower = index
            while lower > 0, Self.runClass(characters[lower - 1]) == own { lower -= 1 }
            if lower == 0, !reachesDocumentStart { return .unproven }
            var upper = index + 1
            while upper < count, Self.runClass(characters[upper]) == own { upper += 1 }
            if upper == count, !reachesDocumentEnd { return .unproven }
            return Self.span(from: offsets[lower], to: offsets[upper])
        }

        /// Logical line range — `above` lines above + the current line + `below` lines below.
        ///
        /// **If the motion component cannot move even one line it is invalid**; otherwise it clamps (measured in Vim:
        /// `dj` and `2dd` on the last line do nothing, `5dk` and `9dd` with fewer lines left than the count take what there is).
        func linewiseSpan(above: Int, below: Int, op: VimAction.Operator) -> Span {
            guard case .index(var first) = lineStartIndex(from: caret) else { return .unproven }
            var moved = 0
            while moved < above, first > 0 {
                guard case .index(let previous) = lineStartIndex(from: first - 1) else {
                    return .unproven
                }
                first = previous
                moved += 1
            }
            if moved < above, first == 0, !reachesDocumentStart { return .unproven }
            if above > 0, moved == 0 { return .invalid }

            guard case .index(var last) = lineEndIndex(from: caret) else { return .unproven }
            moved = 0
            while moved < below, last < count {
                guard case .index(let next) = lineEndIndex(from: last + 1) else { return .unproven }
                last = next
                moved += 1
            }
            if below > 0, moved == 0 { return .invalid }
            return spanOverLines(from: first, lastLineEnd: last, op: op)
        }

        /// `dgg`/`ygg`/`cgg` — from the document start to the current line. The start is the constant 0, so it holds regardless of the window.
        func spanToDocumentStart(op: VimAction.Operator) -> Span {
            guard case .index(let end) = lineEndIndex(from: caret) else { return .unproven }
            guard op != .change else { return Self.span(from: 0, to: offsets[end]) }
            return Self.span(from: 0, to: end < count ? offsets[end + 1] : characterCount)
        }

        /// `dG`/`yG`/`cG` — from the current line to the document end. The end is a constant, so it holds regardless of the window.
        /// delete and change give the same answer because there is no terminator to round to at the document end.
        func spanToDocumentEnd(op: VimAction.Operator) -> Span {
            guard case .index(let start) = lineStartIndex(from: caret) else { return .unproven }
            return Self.span(from: offsets[start], to: characterCount)
        }

        /// Turns line start ~ last line end into a span with the operator's rounding.
        ///
        /// delete and yank include the last line's terminator; change leaves the line (`cc`).
        ///
        /// **When the document ends without a terminator, the preceding newline is not absorbed** — absorbing it
        /// would leave no empty line, matching Vim's buffer semantics, but our register is the OS clipboard's
        /// **raw text**, so the cut content would become `"\nlast line"` (the separator in front). Vim's register is
        /// a structure (linewise flag + line text), so it has no such problem, but we cannot express that shape, and
        /// that clipboard would be wrong for the following `p` (adds one empty line), pasting into other apps, and
        /// the wise heuristic (it looks only at the last character, so it misjudges charwise). The deviation of one
        /// leftover empty line is chosen instead (the same answer as keyboard,
        /// `20260810_ax-offset-semantics-caret-model-vim-exact.md`).
        private func spanOverLines(
            from first: Int, lastLineEnd last: Int, op: VimAction.Operator
        ) -> Span {
            guard op != .change else {
                return Self.span(from: offsets[first], to: offsets[last])
            }
            if last < count { return Self.span(from: offsets[first], to: offsets[last + 1]) }
            return Self.span(from: offsets[first], to: characterCount)
        }

        /// Whether the document ends without a line terminator — **`false` when it cannot be proven** (= no newline is
        /// synthesized = keyboard parity). It is unknowable unless the window reaches the document end.
        private var endsWithoutTerminator: Bool {
            reachesDocumentEnd && count > 0 && !isTerminator(at: count - 1)
        }

        // MARK: Hybrid insertion positions

        /// charwise `p` — one character to the right. **At the line end, the caret stays**: the Vim cursor is on the
        /// last character, so "after the cursor" is the current caret, and pushing one further would carry the paste
        /// to the next line.
        func charwisePasteAfter() -> Insertion {
            if caret == count { return reachesDocumentEnd ? .at(offsets[caret]) : .unproven }
            if isTerminator(at: caret) { return .at(offsets[caret]) }
            return .at(offsets[caret + 1])
        }

        /// linewise `p` — the next line's start. On the last line (no trailing newline) there is no separating newline,
        /// so it is `.appendingLine` (caret at the document end + posting `Return`).
        ///
        /// **Reaching the document end without finding a terminator lumps two shapes together** — if the document
        /// ends with a terminator, the caret is **after** the last terminator (an empty last line) and the separating
        /// newline already exists, so that spot is the insertion point. Synthesizing `Return` there would add one
        /// more empty line, worse than the keyboard path (`p` after `dd` on the last line of `"l1\nl2\n"` is
        /// exactly this spot).
        func linewisePasteAfter() -> Insertion {
            guard case .index(let end) = lineEndIndex(from: caret) else { return .unproven }
            if end < count { return .at(offsets[end + 1]) }
            return endsWithoutTerminator ? .appendingLine(characterCount) : .at(characterCount)
        }

        // MARK: Visual ranges

        /// `v` entry — the one character under the caret (inclusive). At the line end the Vim cursor is on the last
        /// character, so that character; an empty line has no character to take, so invalid (the caller demotes it
        /// to `.unproven`).
        func charwiseEntry() -> Selection {
            let focus: Int
            if caret < count, !isTerminator(at: caret) {
                focus = caret
            } else if caret == count, !reachesDocumentEnd {
                return .unproven
            } else {
                guard caret > 0, !isTerminator(at: caret - 1) else { return .invalid }
                focus = caret - 1
            }
            return selection(
                Self.span(from: offsets[focus], to: offsets[inclusiveEnd(focus)]),
                anchor: offsets[focus], column: focusColumn(at: focus))
        }

        /// `V` entry — the caret's whole logical line (including the terminator; to the document end on the last line).
        ///
        /// The column is counted with **the same function** as `charwiseEntry` — subtracting absolute offsets gives a
        /// UTF-16 delta, which inflates the column for a caret after an emoji (and that value becomes the focus of the
        /// `V`→`v` restore), and the grapheme boundary invariant lets it through as long as the result is an element
        /// of `offsets`, so it would not catch it. This value is the focus column for the `V`→`v` restore, and since
        /// ⑤ skips every column move in a `V` session, it really matches the Vim cursor column (measured `llVjv`).
        func linewiseEntry() -> Selection {
            guard case .range(let range) = lineSpan(from: caret, to: caret) else {
                return .unproven
            }
            return .range(range, anchor: range.location, column: focusColumn(at: caret))
        }

        /// Charwise extension — applies the motion on the focus **character** and joins it with the anchor.
        ///
        /// The point is that the focus is one character left of the selection end, not the end itself: the Vim
        /// cursor sits **on** the last selected character, and for `l` to widen the selection by one character it
        /// must start there.
        func charwiseExtension(
            _ motion: Motion, anchor: VisualAnchorState, in text: FocusedText
        ) -> Selection {
            guard let anchorIndex = index(of: anchor.anchor) else { return .unproven }
            // Absolute motions have constant endpoints, so they need neither the focus nor the window.
            switch motion {
            case .documentStart:
                return selection(
                    Self.span(from: 0, to: offsets[inclusiveEnd(anchorIndex)]),
                    anchor: anchor.anchor, column: 0)
            case .documentEnd:
                // It lands at the document end, so counting the column needs the last line's start, which the window
                // cannot reach — what is unknown stays unknown (a following `j`/`k` is honestly skipped).
                return selection(
                    Self.span(from: offsets[anchorIndex], to: characterCount),
                    anchor: anchor.anchor, column: nil)
            default:
                break
            }
            guard let focus = focusIndex(anchor: anchor, in: text) else { return .unproven }
            let moved: Step
            /// Only `j`/`k` have a value — the inherited desired column.
            let inherited: Int?
            switch motion {
            case .lineUp, .lineDown:
                // **`j`/`k` not being delegated is what sets the AX charwise session apart.** The state carries the
                // column, removing the reason for delegation (losing the desired column). If unknown, it does not
                // approximate but honestly skips.
                guard let desired = anchor.desiredColumn else { return .unproven }
                moved = movedFocus(from: focus, down: motion == .lineDown, column: desired)
                inherited = desired
            default:
                moved = step(motion, from: focus)
                inherited = nil
            }
            switch moved {
            case .unproven: return .unproven
            case .invalid: return .invalid
            case .index(let target):
                // **Normalizing to the cursor position comes first.** In the caret model `e`'s target is "**after**
                // the last character", so the cursor is one to the left of it, and unless the direction check and the
                // backward lower bound undo that, a backward `ve` drops the cursor character from the selection (only
                // the forward form happened to be right, thanks to the `end` correction).
                let focusTarget = Self.landsPastCharacter(motion) ? target - 1 : target
                let column: Int?
                if let inherited {
                    column = inherited
                } else if Self.sticksToLineEnd(motion) {
                    column = FocusedTextOffsets.lineEndColumn
                } else {
                    column = focusColumn(at: focusTarget)
                }
                return selection(
                    spanBetween(anchorIndex, focusTarget), anchor: anchor.anchor, column: column)
            }
        }

        /// Motions whose target in the caret model is **one past** the cursor position rather than the position
        /// itself — only `e`.
        ///
        /// `$` is absent here per Vim measurement: `v$` on a non-last line puts `"abcdef\n"` (newline included) in the
        /// register, so the cursor is **on** the terminator, and it goes through `inclusiveEnd` below.
        private static func landsPastCharacter(_ motion: Motion) -> Bool {
            motion == .wordEndForward
        }

        /// The inclusive range joining anchor and focus — **takes one more character at the larger end.**
        ///
        /// Extension and the `V`→`v` restore going through the same function is the contract: the direction check and
        /// the end correction are one piece, and split apart, only one side gets fixed (exactly what happened with
        /// backward `ve`).
        private func spanBetween(_ anchor: Int, _ focus: Int) -> Span {
            anchor <= focus
                ? Self.span(from: offsets[anchor], to: offsets[inclusiveEnd(focus)])
                : Self.span(from: offsets[focus], to: offsets[inclusiveEnd(anchor)])
        }

        /// Motions after which `j`/`k` stick to the line end regardless of line length — Vim's curswant MAXCOL
        /// (measured: `v$j` takes up to the next line's newline).
        private static func sticksToLineEnd(_ motion: Motion) -> Bool {
            motion == .lineEnd || motion == .lineEndForAppend
        }

        /// Linewise extension — moves the focus **line** and joins it with the anchor line. The desired column is passed
        /// along unchanged and remains the source for the `V`→`v` restore.
        ///
        /// `j`/`k` are not delegated here: the reason for delegation is losing the desired column, but a `V` session
        /// has no column, so the reason does not apply.
        func linewiseExtension(
            _ motion: Motion, anchor: VisualAnchorState, in text: FocusedText
        ) -> Selection {
            selection(
                linewiseExtendSpan(motion, anchor: anchor, in: text), anchor: anchor.anchor,
                column: anchor.desiredColumn)
        }

        /// ⑥ `v`→`V` — every logical line the selection spans. The new logical anchor is **the anchor line start**, not an
        /// endpoint of the range (in the backward form it lies in the middle of the range) — why `Selection` emits the anchor too.
        func roundedToLines(anchor: VisualAnchorState, in text: FocusedText) -> Selection {
            guard anchor.wise == .charwise, let anchorIndex = index(of: anchor.anchor),
                let focus = focusIndex(anchor: anchor, in: text),
                case .index(let anchorLine) = lineStartIndex(from: anchorIndex)
            else { return .unproven }
            return selection(
                lineSpan(from: anchorIndex, to: focus), anchor: offsets[anchorLine],
                column: anchor.desiredColumn)
        }

        /// ⑦ `V`→`v` — joins the original caret P with the desired column on the focus line. Vim preserves the cursor
        /// column in a `V` session too, so the column is the focus (measured `llVjv`, `llvjVv`), and keyboard ⑦'s column
        /// approximation, upper bound of 32 and pacing are all unnecessary (one range write).
        func restoredToCharacters(anchor: VisualAnchorState, in text: FocusedText) -> Selection {
            guard anchor.wise == .linewise, let caret = anchor.originalCaret,
                let column = anchor.desiredColumn, let caretIndex = index(of: caret),
                let focusLine = focusIndex(anchor: anchor, in: text),
                case .index(let lineStart) = lineStartIndex(from: focusLine),
                case .index(let focus) = focusOnLine(start: lineStart, column: column)
            else { return .unproven }
            return selection(spanBetween(caretIndex, focus), anchor: caret, column: column)
        }

        /// `Span` + state material → `Selection`. Non-range results are carried over as is.
        private func selection(_ span: Span, anchor: Int, column: Int?) -> Selection {
            switch span {
            case .invalid: return .invalid
            case .unproven: return .unproven
            case .range(let range): return .range(range, anchor: anchor, column: column)
            }
        }

        /// The focus's **column** (characters from the line start) — the source of the desired column. If the line start
        /// is outside the window it is `nil` (unknown), and a following `j`/`k` becomes an honest skip.
        private func focusColumn(at index: Int) -> Int? {
            guard case .index(let start) = lineStartIndex(from: index) else { return nil }
            return index - start
        }

        /// Charwise `j`/`k` — one line up/down, carrying the desired column. Vim restores the column after passing short
        /// lines (measured `4lvjj`), so this move does not change the column.
        private func movedFocus(from origin: Int, down: Bool, column: Int) -> Step {
            switch movedLine(from: origin, down: down) {
            case .invalid: return .invalid
            case .unproven: return .unproven
            case .index(let start): return focusOnLine(start: start, column: column)
            }
        }

        /// Line start + desired column. If the column exceeds the line, it stands **on the terminator** — measured in Vim:
        /// `vj` down to a short line takes up to that line's newline, so `d` merges the lines (`llvjd` → `abghi`).
        private func focusOnLine(start: Int, column: Int) -> Step {
            guard case .index(let end) = lineEndIndex(from: start) else { return .unproven }
            return .index(start + min(column, end - start))
        }

        private func linewiseExtendSpan(
            _ motion: Motion, anchor: VisualAnchorState, in text: FocusedText
        ) -> Span {
            guard let anchorIndex = index(of: anchor.anchor) else { return .unproven }
            switch motion {
            case .documentStart:
                guard case .index(let end) = lineEndIndex(from: anchorIndex) else {
                    return .unproven
                }
                return Self.span(from: 0, to: end < count ? offsets[end + 1] : characterCount)
            case .documentEnd:
                guard case .index(let start) = lineStartIndex(from: anchorIndex) else {
                    return .unproven
                }
                return Self.span(from: offsets[start], to: characterCount)
            case .lineDown, .lineUp:
                guard let focus = focusIndex(anchor: anchor, in: text) else { return .unproven }
                switch movedLine(from: focus, down: motion == .lineDown) {
                case .unproven: return .unproven
                case .invalid: return .invalid
                case .index(let line): return lineSpan(from: line, to: anchorIndex)
                }
            default:
                // The caller filters out charwise motions first.
                return .invalid
            }
        }

        /// The focus position the anchor state points to. In the forward form (`.left`) the selection end is **one past**
        /// the focus character (or the focus line's terminator), so it steps back one — shared by charwise and linewise.
        private func focusIndex(anchor: VisualAnchorState, in text: FocusedText) -> Int? {
            switch anchor.side {
            case .left:
                guard let end = index(of: text.selection.upperBound), end > 0 else { return nil }
                return end - 1
            case .right:
                return index(of: text.selection.location)
            }
        }

        /// **One past** the focus character — **a focus on a terminator takes it too.**
        ///
        /// Vim measurement is the basis: `v$` on a non-last line puts `"abcdef\n"` (len 7) in the register, and `vj` down
        /// to a line shorter than the column also takes that line's newline, so `d` merges the lines. It is where the
        /// cursor virtually stands at the line end (curswant ≥ line length); at the document end there is nothing to
        /// take, so it stays.
        private func inclusiveEnd(_ index: Int) -> Int { min(index + 1, count) }

        /// The line start one line up/down. `.invalid` (Vim no-op) if it cannot move, `.unproven` if outside the window.
        private func movedLine(from origin: Int, down: Bool) -> Step {
            if down {
                guard case .index(let end) = lineEndIndex(from: origin) else { return .unproven }
                guard end < count else { return .invalid }
                return lineStartIndex(from: end + 1)
            }
            guard case .index(let start) = lineStartIndex(from: origin) else { return .unproven }
            guard start > 0 else { return .invalid }
            return lineStartIndex(from: start - 1)
        }

        /// Every logical line the two positions span (including the last line's terminator).
        private func lineSpan(from a: Int, to b: Int) -> Span {
            guard case .index(let start) = lineStartIndex(from: min(a, b)),
                case .index(let end) = lineEndIndex(from: max(a, b))
            else { return .unproven }
            return Self.span(
                from: offsets[start], to: end < count ? offsets[end + 1] : characterCount)
        }

        // MARK: Line boundaries

        private func lineStartIndex(from index: Int) -> Step {
            var scan = index
            while scan > 0 {
                if isTerminator(at: scan - 1) { return .index(scan) }
                scan -= 1
            }
            return reachesDocumentStart ? .index(0) : .unproven
        }

        private func lineEndIndex(from index: Int) -> Step {
            var scan = index
            while scan < count {
                if isTerminator(at: scan) { return .index(scan) }
                scan += 1
            }
            return reachesDocumentEnd ? .index(count) : .unproven
        }
    }
}
