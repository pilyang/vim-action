//
//  FocusedTextAnalysis.swift
//  VimAction
//

import Foundation

/// Pure derived queries that extract from the read around the caret (`FocusedText`) only **the
/// facts needed to refine the stateless sequences**. They are kept apart from the read itself
/// (`FocusedTextReader`) because this is the side where consumers grow — boundary saturation and
/// word-boundary refinement all stand on these queries.
///
/// The shared contract is **everything is `false` (or `nil`) unless proven**. For all five
/// queries `false` leads to "no refinement = the current stateless sequence", so the conservative
/// direction is uniform, and there is no reason to carry "unknown" as a separate value. Thanks to
/// the `windowRadius` clamp, the one character on each side of the caret is always inside the
/// window once the read succeeds, so the only thing that actually falls into this fallback is an
/// app that reports values inconsistent with its own range.
///
/// **Offsets are in UTF-16 units** — `selection` and `windowRange` are the `NSRange`s AX gave,
/// and `window` is a Swift `String`. Indexing with `String.Index` or `Array(window)` (= per
/// `Character`) drifts in a window with emoji or combining characters and misdetects newlines,
/// and the direction of that error is "wrong refinement", which is not safe.
/// `nonisolated` is there because every consumer is on the post serial queue — they are called
/// from the mappers (`nonisolated enum`), so without it each derived query would raise an
/// isolation warning.
nonisolated extension FocusedText {
    /// The run classes by which Vim splits words. A stretch of the same class is one run; `iw`
    /// targets that run, and `cw` targets up to the end of that run.
    ///
    /// **A newline belongs to no run** (`runClass` is `nil`) — it is a run terminator. Putting the
    /// newline into a run would make `iw` at the end of a line delete the newline and join lines.
    ///
    /// Keeping non-ASCII as a separate `other` rather than putting it in `keyword` is the point:
    /// putting it there would make the refinement **fire** on CJK or emoji and be wrong, while
    /// keeping it separate makes it the same class as its neighbors, so the run length counts as 2
    /// or more and it **gives up** — the same side as this extension's conservative direction.
    enum RunClass: Sendable {
        case blank
        case keyword
        case punctuation
        case other
    }
}

nonisolated extension FocusedText {
    /// The caret's (selection start's) **offset relative to the window**. This conversion is the
    /// very reason `windowRange` is in the return type.
    var caretOffsetInWindow: Int? { offsetInWindow(selection.location) }

    /// Whether the caret is at the document start — where backward motions saturate.
    var isAtDocumentStart: Bool { selection.location == 0 }

    /// Whether the caret is at the document end — where forward motions saturate.
    ///
    /// It is `==`, not `>=`, and it also requires evidence that the window reached the document
    /// end. In apps that report `AXNumberOfCharacters` inconsistently with the selection range
    /// (the Chromium and Electron family), `>=` would become "always at the document end" and
    /// swallow that app's edit keys forever.
    var isAtDocumentEnd: Bool {
        selection.upperBound == characterCount && windowRange.upperBound == characterCount
    }

    /// Whether the caret is at a line start (right before the caret is a newline).
    var isAtLineStart: Bool {
        if isAtDocumentStart { return true }
        guard let offset = offsetInWindow(selection.location), offset > 0 else { return false }
        return utf16Unit(at: offset - 1) == Self.newline
    }

    /// Whether the caret (selection end) is at a line end (that position is a newline).
    ///
    /// **By logical line.** In a soft-wrapped paragraph the end of a visual line is `false` here,
    /// and `Cmd-→`, to which `$` maps, goes to the end of the visual line — so saturation in the
    /// middle of a wrapped paragraph is not detected. It errs in the missing direction (giving up
    /// refinement = current behavior), and the root is the same as
    /// `20260803_keyboard-linewise-visual-lines-soft-wrap-accepted.md`.
    var isAtLineEnd: Bool {
        if isAtDocumentEnd { return true }
        guard let offset = offsetInWindow(selection.upperBound) else { return false }
        return utf16Unit(at: offset) == Self.newline
    }

    /// Number of characters left from the caret (selection end) to the end of this **logical
    /// line** (the newline itself not counted).
    ///
    /// The basis of the line-end clamp — issuing more `Shift-→` than this picks up the newline and
    /// joins lines. `nil` if there is no newline in the window and the window does not reach the
    /// document end either: this window cannot prove where the line ends, and clamping without
    /// knowing deletes **not less but some wrong amount**.
    var charactersToLineEnd: Int? {
        guard let offset = offsetInWindow(selection.upperBound) else { return nil }
        let units = windowUnits
        for index in offset..<units.count where units[index] == Self.newline {
            return index - offset
        }
        guard windowRange.upperBound == characterCount else { return nil }
        return units.count - offset
    }

    /// Number of characters left before the caret (selection start) back to the start of this
    /// **logical line**. Symmetric to the above, and the basis of the `Shift-←` clamp (Vim's `h`
    /// does not cross to the previous line).
    var charactersToLineStart: Int? {
        offsetInWindow(selection.location).flatMap(lineStartDistance(from:))
    }

    /// **Number of lines above** the line the caret is on. The basis for telling whether `dk` is
    /// invalid as in Vim (no line to go up to). If the window does not reach the document start it
    /// cannot be counted, so `nil` — counting only the newlines in the window always comes out
    /// lower than the truth and would swallow a perfectly good `dk`.
    var linesAboveCaret: Int? {
        guard windowRange.location == 0, let offset = offsetInWindow(selection.location) else {
            return nil
        }
        return windowUnits[..<offset].filter { $0 == Self.newline }.count
    }

    /// Whether the caret is on the document's **last line** — no newline between the caret and
    /// the document end. Where the leading `↓` of `dgg` saturates to the line end and leaves the
    /// last line out of the range.
    var isOnLastLine: Bool {
        guard let remaining = charactersToLineEnd else { return false }
        return selection.upperBound + remaining == characterCount
    }

    /// Whether it proved there is **no next word start** after the caret up to the document end.
    ///
    /// The condition under which the 3 strokes of `w` (`Opt-→ ×2, Opt-←`) invert the selection —
    /// when both forward strokes saturate at the document end, the last backward stroke passes the
    /// anchor and grabs the caret's **left**.
    ///
    /// A word start is taken only as "a non-blank after whitespace (space, tab, newline)". Being
    /// **narrower** than the word notion of macOS `Opt-→` (which treats punctuation as a boundary)
    /// is intentional: the narrow view does not risk seeing no word where there is one but errs
    /// the other way — it sees one and gives up refinement. The name is not `hasWordStartAhead`
    /// for the same reason: **`false` must always be "no refinement"** for this extension's
    /// conservative direction to stay uniform.
    var provesNoWordStartAhead: Bool {
        guard windowRange.upperBound == characterCount,
            let offset = offsetInWindow(selection.upperBound)
        else { return false }
        let units = windowUnits
        // Starting from `offset + 1` is the point — a word start right at the caret is the
        // **current** word, which `w` already passes (`w` goes to the next word).
        for index in stride(from: offset + 1, to: units.count, by: 1)
        where !Self.isWhitespace(units[index]) && Self.isWhitespace(units[index - 1]) {
            return false
        }
        return true
    }

    /// Whether the caret is right before this line's **first non-blank character** — the only
    /// spot where `^` stays in place.
    ///
    /// `false` on an all-blank line (there is no first non-blank). On such a line `^` is not a
    /// no-op but a **separate malfunction** that crosses over to the next line's word, so returning
    /// true here would swallow a real edit.
    var isAtLineFirstNonBlank: Bool {
        guard let before = charactersToLineStart, let offset = offsetInWindow(selection.location),
            let unit = utf16Unit(at: offset), !Self.isWhitespace(unit)
        else { return false }
        return windowUnits[(offset - before)..<offset].allSatisfy { Self.isBlank($0) }
    }

    /// Whether it proved the run of the character at the caret is **exactly 1 character** — the
    /// condition for `iw` to finish with a single `Shift-→`.
    ///
    /// One space, one-character punctuation (`.`, `,`, `(`) and one-letter words all land here.
    /// A run length of 2 or more would need that many strokes, which is proportional to the offset
    /// and not adopted (`20260803_keyboard-refinement-stale-read-direction.md`) — it goes with the
    /// current 3 strokes.
    var caretRunIsSingleCharacter: Bool {
        guard let offset = offsetInWindow(selection.location), let own = runClass(at: offset)
        else { return false }
        return runEnds(leftOf: offset, own) && runEnds(rightOf: offset, own)
    }

    /// Whether it proved the character at the caret is the **last letter** of its run — the
    /// condition for `cw` (= `ce`) to finish with that one letter. True is also right on a blank
    /// run: `cw` on whitespace changes up to the next word start, so on the run's last blank that
    /// is exactly that one cell.
    var caretIsAtRunEnd: Bool {
        guard let offset = offsetInWindow(selection.location), let own = runClass(at: offset)
        else { return false }
        return runEnds(rightOf: offset, own)
    }

    /// Whether it proved the character at the caret (selection start) is a **word start** — the
    /// condition under which the `vb` re-anchor raises `Shift-Opt-←` to ×2. Vim's `b` jumps to the
    /// **previous** word start when the cursor is at a word start, but a single macOS stroke only
    /// returns to that spot, so the selection does not grow.
    ///
    /// The word-start definition is the same narrow one as `provesNoWordStartAhead` ("a non-blank
    /// after whitespace") — macOS `Opt-←` reliably stops at whitespace boundaries too, so the ×2
    /// equivalence holds only under this narrow definition. Punctuation boundaries vary by app and
    /// cannot be proven, and `false` falls to ×1 (moving back less — a visible deviation), keeping
    /// the conservative direction.
    var caretIsAtWordStart: Bool {
        guard let offset = offsetInWindow(selection.location),
            let unit = utf16Unit(at: offset), !Self.isWhitespace(unit)
        else { return false }
        guard offset > 0 else { return windowRange.location == 0 }
        return utf16Unit(at: offset - 1).map(Self.isWhitespace) ?? false
    }

    /// Whether it proved a character exists at the selection end position (newline included) — the
    /// basis before `Vj` widens the focus line distance by +1. At the document end `Shift-↓`
    /// saturates and the screen does not move, so if only the distance grew, `V`→`v` would drift
    /// by the stale distance. If the window does not reach that position, the proof fails (= give
    /// up refinement).
    var provesCharacterAfterSelectionEnd: Bool {
        guard let offset = offsetInWindow(selection.upperBound) else { return false }
        return utf16Unit(at: offset) != nil
    }

    /// Whether it proved the selection end is at a **line start** (right before it is a newline) —
    /// the basis for requiring the `→` collapse of the `Vk` re-anchor to land on column 0. False on
    /// a last line without a newline, which keeps the re-anchor's `Shift-↑` from dragging the
    /// column up and selecting a partial line.
    var selectionEndIsAtLineStart: Bool {
        guard let offset = offsetInWindow(selection.upperBound), offset > 0 else {
            return false
        }
        return utf16Unit(at: offset - 1) == Self.newline
    }

    /// Number of newlines **inside** the selection — proven only when the selection fits entirely
    /// in the window. This is the line distance over which the `v`→`V` rounding re-extends from the
    /// anchor line to the focus line.
    var newlinesInsideSelection: Int? {
        guard let lower = offsetInWindow(selection.location),
            let upper = offsetInWindow(selection.upperBound)
        else { return nil }
        return windowUnits[lower..<upper].filter { $0 == Self.newline }.count
    }

    /// Distance from the selection start to a **proven newline** (the newline itself not counted).
    /// Unlike `charactersToLineEnd` there is no document-end fallback — it is for consumers that
    /// need the newline itself to exist (the `Vgg` re-anchor computing what follows the anchor
    /// line's end), so with no newline in the window, whether last line or short window, it is
    /// `nil`.
    var newlineDistanceAfterSelectionStart: Int? {
        guard let offset = offsetInWindow(selection.location) else { return nil }
        return provenNewlineDistance(from: offset)
    }

    /// Same as above but from the selection **end** — the basis on which the backward `v`→`V` form
    /// proves the anchor line's end.
    var newlineDistanceAfterSelectionEnd: Int? {
        guard let offset = offsetInWindow(selection.upperBound) else { return nil }
        return provenNewlineDistance(from: offset)
    }

    /// Number of characters from the selection **end** back to the start of its line — the
    /// end-side counterpart of `charactersToLineStart` (from the selection start). The basis on
    /// which the backward `v`→`V` form computes the anchor line start (the logical anchor).
    var selectionEndCharactersToLineStart: Int? {
        offsetInWindow(selection.upperBound).flatMap(lineStartDistance(from:))
    }

    /// Length of the **last line** inside the selection — the basis on which the forward `V`→`v`
    /// reselection asks "does a character at the target column actually exist on the focus line".
    /// If the selection end is at a line start (V form — newline included), it is the line
    /// **before** it; if the selection end is at the document end (saturated onto a last line
    /// without a newline), it is the line the end belongs to. If neither is proven, `nil` — the
    /// window cannot tell where that line starts.
    var selectionLastLineLength: Int? {
        guard let offset = offsetInWindow(selection.upperBound) else { return nil }
        if offset > 0, utf16Unit(at: offset - 1) == Self.newline {
            return lineStartDistance(from: offset - 1)
        }
        guard isAtDocumentEnd else { return nil }
        return lineStartDistance(from: offset)
    }

    /// Distance from a window-relative offset to the next newline — has a value **only when a
    /// newline is found** (no document-end fallback).
    private func provenNewlineDistance(from offset: Int) -> Int? {
        let units = windowUnits
        for index in offset..<units.count where units[index] == Self.newline {
            return index - offset
        }
        return nil
    }

    /// Distance from a window-relative offset back to the start of its line — the backward
    /// counterpart of the above, but with a fallback that counts the window start as a line start
    /// only when it reaches the document start (the original form of `charactersToLineStart`).
    private func lineStartDistance(from offset: Int) -> Int? {
        let units = windowUnits
        for index in stride(from: offset, to: 0, by: -1) where units[index - 1] == Self.newline {
            return offset - index
        }
        guard windowRange.location == 0 else { return nil }
        return offset
    }

    /// When the caret is at a logical line end (document end included), the run class of the
    /// **character right before it**. `nil` if not at a line end, if the previous character is a
    /// newline, or if it cannot be proven.
    ///
    /// When the caret is at a line end, the Vim cursor is **on the last letter**, so the target of
    /// `iw` and `cw` is that letter's run (this one spot widens the line-end model of
    /// `20260803_keyboard-refinement-stale-read-direction.md` to the word vocabulary). Otherwise
    /// `diw` after `$` **destroys the first word of the next line**.
    var runClassBeforeLineEnd: RunClass? {
        guard isAtLineEnd, let offset = offsetInWindow(selection.upperBound), offset > 0
        else { return nil }
        return runClass(at: offset - 1)
    }

    /// Run class of the character at a window-relative offset. `nil` if there is no character or
    /// it is a newline.
    private func runClass(at offset: Int) -> RunClass? {
        utf16Unit(at: offset).flatMap(Self.runClass)
    }

    /// Whether it proved the run `own` ends to the left of the offset. At the window edge it
    /// counts as a boundary **only when the document boundary is reached** — otherwise the rest of
    /// a cut-off run may lie outside the window.
    private func runEnds(leftOf offset: Int, _ own: RunClass) -> Bool {
        guard offset > 0 else { return windowRange.location == 0 }
        return runClass(at: offset - 1) != own
    }

    /// The mirror of the above.
    private func runEnds(rightOf offset: Int, _ own: RunClass) -> Bool {
        guard offset + 1 < window.utf16.count else {
            return windowRange.upperBound == characterCount
        }
        return runClass(at: offset + 1) != own
    }

    /// Absolute offset → window-relative offset. If the length of the window text disagrees with
    /// `windowRange`, that window cannot be used as evidence, so `nil` — indexing despite the
    /// mismatch shifts every newline position.
    ///
    /// It is `internal` because it is **shared with the AX offset layer (`FocusedTextOffsets`)** —
    /// the length-match guard above in particular must be the same in both layers. Only the run
    /// class is not shared (see that doc — the handling of non-ASCII is the exact opposite).
    func offsetInWindow(_ location: Int) -> Int? {
        guard window.utf16.count == windowRange.length else { return nil }
        let offset = location - windowRange.location
        // The upper bound is `length` because an offset is not a character but a **position
        // between characters**.
        guard (0...windowRange.length).contains(offset) else { return nil }
        return offset
    }

    /// The UTF-16 unit at a window-relative offset. `nil` at the window end (= a position with no
    /// character).
    private func utf16Unit(at offset: Int) -> UInt16? {
        let units = window.utf16
        guard offset >= 0, offset < units.count else { return nil }
        return units[units.index(units.startIndex, offsetBy: offset)]
    }

    /// The window text's UTF-16 units as an array. `String.UTF16View` moves indices linearly, so
    /// scanning it directly is O(n²) — the window is at most ~512 units because of the radius
    /// clamp, so expanding it once is cheaper.
    private var windowUnits: [UInt16] { Array(window.utf16) }

    /// Indentation characters within a line — the newline is a line boundary and is not included.
    private static func isBlank(_ unit: UInt16) -> Bool { unit == space || unit == tab }

    /// Whitespace treated as a word boundary — `w` crosses lines, so the newline is included.
    private static func isWhitespace(_ unit: UInt16) -> Bool { isBlank(unit) || unit == newline }

    /// UTF-16 unit → run class. The newline is a run terminator, so `nil`.
    private static func runClass(_ unit: UInt16) -> RunClass? {
        if unit == newline { return nil }
        if isBlank(unit) { return .blank }
        guard unit < 0x80 else { return .other }
        return isKeyword(unit) ? .keyword : .punctuation
    }

    /// ASCII alphanumerics and `_`, matching Vim's default `iskeyword`. Non-ASCII never reaches
    /// here — a surrogate pair cannot be judged from one unit, so it falls to `other`, and that
    /// side gives up (= the current sequence).
    private static func isKeyword(_ unit: UInt16) -> Bool {
        switch unit {
        case 0x30...0x39, 0x41...0x5A, 0x61...0x7A: return true
        default: return unit == underscore
        }
    }

    private static let newline = UInt16(UnicodeScalar("\n").value)
    private static let space = UInt16(UnicodeScalar(" ").value)
    private static let tab = UInt16(UnicodeScalar("\t").value)
    private static let underscore = UInt16(UnicodeScalar("_").value)
}
