//
//  FocusedTextOffsetsTests.swift
//  VimActionTests
//

import Foundation
import Testing
import VimEngine

@testable import VimAction

/// The contract of one AX caret motion. The table is the vocabulary definition, so an exhaustive
/// sweep sits below it to keep a new motion from quietly slipping in unimplemented (precedent:
/// `LogicalCommandKeyCodeExclusivityTests`).
struct OffsetFixture: Sendable, CustomTestStringConvertible {
    let name: String
    let text: FocusedText
    let motion: Motion
    let target: FocusedTextOffsets.Target

    var testDescription: String { name }
}

private func fixture(
    _ name: String, _ text: FocusedText, _ motion: Motion, _ target: FocusedTextOffsets.Target
) -> OffsetFixture {
    OffsetFixture(name: name, text: text, motion: motion, target: target)
}

/// A read whose window is **part** of the document — for window-truncation (bounds not proven) cases.
private func windowed(
    _ window: String, at location: Int, characterCount: Int, caret: Int
) -> FocusedText {
    FocusedText(
        selection: NSRange(location: caret, length: 0), characterCount: characterCount,
        window: window, windowRange: NSRange(location: location, length: window.utf16.count))
}

/// `"foo.bar  baz"` — offsets: f0 o1 o2 .3 b4 a5 r6 ␣7 ␣8 b9 a10 z11, document end 12.
/// A punctuation run and a 2-space whitespace run on one line, so every split of `w`/`b`/`e` happens here.
private let words = "foo.bar  baz"

/// `"ab\ncd"` — offsets: a0 b1 \n2 c3 d4, document end 5.
private let twoLines = "ab\ncd"

/// `"  ab"` — an indented line. The minimal shape where `^` and `0` differ.
private let indented = "  ab"

let offsetFixtures: [OffsetFixture] = [
    // MARK: h / l — never cross lines (where this differs from the current keyboard path)
    fixture("h — middle of the line", focusedText(words, caret: 4), .charLeft, .caret(3)),
    fixture("h — line start is a Vim no-op", focusedText(twoLines, caret: 3), .charLeft, .invalid),
    fixture("h — document start", focusedText(words, caret: 0), .charLeft, .invalid),
    fixture("l — middle of the line", focusedText(words, caret: 4), .charRight, .caret(5)),
    fixture("l — line end is a Vim no-op", focusedText(twoLines, caret: 2), .charRight, .invalid),
    fixture("l — document end", focusedText(twoLines, caret: 5), .charRight, .invalid),
    // In the caret model `a` targets the same spot as `l` — "on vs after the last character" is a
    // block-cursor distinction.
    fixture("a — same spot as l", focusedText(words, caret: 4), .charRightForAppend, .caret(5)),

    // MARK: w — Vim's word definition (punctuation is its own run), so it differs from the current 3-stroke approximation
    fixture("w — before the punctuation at the end of a keyword run", focusedText(words, caret: 0), .wordForward, .caret(3)),
    fixture("w — past the punctuation run to the next word", focusedText(words, caret: 3), .wordForward, .caret(4)),
    fixture("w — skips a whitespace run", focusedText(words, caret: 5), .wordForward, .caret(9)),
    fixture("w — on whitespace, the next word start", focusedText(words, caret: 7), .wordForward, .caret(9)),
    fixture("w — crosses lines", focusedText(twoLines, caret: 1), .wordForward, .caret(3)),
    fixture("w — on the last word, document end", focusedText(words, caret: 9), .wordForward, .caret(12)),
    fixture("w — document end is invalid", focusedText(words, caret: 12), .wordForward, .invalid),
    // In Vim an empty line is a word by itself.
    fixture("w — an empty line is a stop", focusedText("a\n\nb", caret: 0), .wordForward, .caret(2)),

    // MARK: b
    fixture("b — to the run start", focusedText(words, caret: 6), .wordBackward, .caret(4)),
    fixture("b — already at a run start, to the previous run", focusedText(words, caret: 4), .wordBackward, .caret(3)),
    fixture("b — skips a whitespace run", focusedText(words, caret: 9), .wordBackward, .caret(4)),
    fixture("b — crosses lines", focusedText(twoLines, caret: 3), .wordBackward, .caret(0)),
    fixture("b — document start is invalid", focusedText(words, caret: 0), .wordBackward, .invalid),
    fixture("b — an empty line is a stop", focusedText("a\n\nb", caret: 3), .wordBackward, .caret(2)),

    // MARK: e — the caret model makes it "after the last character" (= the Opt-→ spot)
    fixture("e — after the run end", focusedText(words, caret: 0), .wordEndForward, .caret(3)),
    // When the caret is on the last character of a run, it jumps to the end of the next run like
    // Vim. caret 2 = on `o`, the last character of `foo`. The next run is the punctuation `.`, so
    // its end (after it) is 4.
    fixture("e — on the run's last character, the next run's end", focusedText(words, caret: 2), .wordEndForward, .caret(4)),
    fixture("e — on whitespace, the next run's end", focusedText(words, caret: 7), .wordEndForward, .caret(12)),
    fixture("e — document end is invalid", focusedText(words, caret: 12), .wordEndForward, .invalid),

    // MARK: 0 / ^ / $ — by logical line
    fixture("0 — to the line start", focusedText(twoLines, caret: 4), .lineStart, .caret(3)),
    fixture("0 — already at the line start", focusedText(twoLines, caret: 3), .lineStart, .invalid),
    fixture("^ — to the first non-blank", focusedText(indented, caret: 0), .lineFirstNonBlank, .caret(2)),
    fixture("^ — already at the first non-blank", focusedText(indented, caret: 2), .lineFirstNonBlank, .invalid),
    // On an all-blank line it is the line end, like Vim.
    fixture("^ — an all-blank line goes to the line end", focusedText("  \nx", caret: 0), .lineFirstNonBlank, .caret(2)),
    fixture("$ — before the newline", focusedText(twoLines, caret: 0), .lineEnd, .caret(2)),
    fixture("$ — the last line goes to the document end", focusedText(twoLines, caret: 3), .lineEnd, .caret(5)),
    fixture("$ — already at the line end", focusedText(twoLines, caret: 2), .lineEnd, .invalid),
    fixture("A — same spot as $", focusedText(twoLines, caret: 0), .lineEndForAppend, .caret(2)),

    // MARK: gg / G — constant endpoints, proven regardless of the window
    fixture("gg — document start", focusedText(words, caret: 5), .documentStart, .caret(0)),
    fixture("gg — already at the document start", focusedText(words, caret: 0), .documentStart, .invalid),
    fixture("G — document end", focusedText(words, caret: 5), .documentEnd, .caret(12)),
    fixture("G — already at the document end", focusedText(words, caret: 12), .documentEnd, .invalid),
    // Even when the window is part of the document, the two endpoints are constants and the answer
    // holds — why no parameterized attribute is needed.
    fixture(
        "G — proven even when the window is part of the document",
        windowed("cdef", at: 100, characterCount: 999, caret: 102), .documentEnd, .caret(999)),

    // MARK: j / k — always delegated (the desired column is lost)
    fixture("j never reaches the offset layer", focusedText(twoLines, caret: 0), .lineDown, .unproven),
    fixture("k never reaches the offset layer", focusedText(twoLines, caret: 3), .lineUp, .unproven),

    // MARK: Window truncation — if the answer is outside the window, the proof fails (delegated)
    fixture(
        "0 — line start outside the window", windowed("cdef", at: 100, characterCount: 999, caret: 102),
        .lineStart, .unproven),
    fixture(
        "$ — line end outside the window", windowed("cdef", at: 100, characterCount: 999, caret: 102),
        .lineEnd, .unproven),
    fixture(
        "w — next word outside the window", windowed("cdef", at: 100, characterCount: 999, caret: 101),
        .wordForward, .unproven),
    fixture(
        "b — the run touches the window's left edge", windowed("cdef", at: 100, characterCount: 999, caret: 102),
        .wordBackward, .unproven),
    // Inside the window, the answer holds even in a truncated window.
    fixture(
        "h — inside the window, truncation does not matter", windowed("cd\nef", at: 100, characterCount: 999, caret: 104),
        .charLeft, .caret(103)),

    // MARK: Live selection — where the caret is is ambiguous, so nothing is proven
    fixture(
        "a live selection is not proven", focusedText(words, caret: 0, length: 3), .charRight,
        .unproven),
]

/// `0`, `$`, `h` and `l` give the same answer for all 4 line terminator forms — a `\n`-only scan
/// leaves a stray `\r` in `\r\n` documents. `\r\n` being a single Swift `Character` is how this
/// contract is implemented.
let lineTerminators = ["\n", "\r\n", "\r", "\u{2028}", "\u{2029}"]

// MARK: - Range fixtures

/// The contract of one AX edit range. Answers must match the `EditKeyMapper` refinement table, and where
/// the table is silent (line-end `dw`, linewise clamping) they follow Vim measurements.
struct SpanFixture: Sendable, CustomTestStringConvertible {
    let name: String
    let text: FocusedText
    let op: VimAction.Operator
    let range: VimAction.TextRange
    let span: FocusedTextOffsets.Span

    var testDescription: String { name }
}

private func span(
    _ name: String, _ text: FocusedText, _ op: VimAction.Operator, _ range: VimAction.TextRange,
    _ span: FocusedTextOffsets.Span
) -> SpanFixture {
    SpanFixture(name: name, text: text, op: op, range: range, span: span)
}

/// Shortens `NSRange` literals — so the table reads as offset arithmetic.
private func range(_ location: Int, _ length: Int) -> FocusedTextOffsets.Span {
    .range(NSRange(location: location, length: length))
}

/// `"l1\nl2\nl3"` — **no trailing newline**. l0 1(1) \n2 l3 2(4) \n5 l6 3(7), document end 8.
/// Every last-line rounding and clamping split happens here.
private let threeLines = "l1\nl2\nl3"

/// `"l1\nl2\n"` — trailing newline. Offset 6 is the empty last line.
private let trailingNewline = "l1\nl2\n"

/// `"a\n\nb"` — the minimal shape with an empty line. a0 \n1 \n2 b3, document end 4. Offset 2 is
/// the empty line.
private let blankLine = "a\n\nb"

/// `"abcdef\nxy\nghijkl"` — line lengths 6/2/6. The short middle line is the test bed for the
/// desired column (curswant): from column 2, `j` lands on the terminator of `xy`, and one more `j`
/// **restores** column 2. Offsets: a0…f5 ⏎6 x7 y8 ⏎9 g10…l15, document end 16.
private let ragged = "abcdef\nxy\nghijkl"

let spanFixtures: [SpanFixture] = [
    // MARK: .motion — charRight (`x`·`dl`)
    span("x — middle of the line", focusedText(words, caret: 4), .delete, .motion(.charRight, count: 1), range(4, 1)),
    // Edge 1 — at the line end the Vim cursor is on the last character, so that character is
    // deleted (direction reversed).
    span("x — at the line end, the previous character", focusedText(twoLines, caret: 2), .delete, .motion(.charRight, count: 1), range(1, 1)),
    span("x — document end is the same", focusedText(twoLines, caret: 5), .delete, .motion(.charRight, count: 1), range(4, 1)),
    span("x — an empty line has no character to delete", focusedText(blankLine, caret: 2), .delete, .motion(.charRight, count: 1), .invalid),
    span("d5l — clamped to the remaining characters", focusedText(words, caret: 10), .delete, .motion(.charRight, count: 5), range(10, 2)),

    // MARK: .motion — charLeft (`dh`, `X`) — the direction is not reversed
    span("dh — middle of the line", focusedText(words, caret: 4), .delete, .motion(.charLeft, count: 1), range(3, 1)),
    span("dh — line start is invalid", focusedText(twoLines, caret: 3), .delete, .motion(.charLeft, count: 1), .invalid),
    span("d5h — clamped to the preceding characters", focusedText(words, caret: 2), .delete, .motion(.charLeft, count: 5), range(0, 2)),

    // MARK: .motion — wordForward (`dw`) — never crosses lines (Vim measurement)
    span("dw — next word on the same line", focusedText(words, caret: 0), .delete, .motion(.wordForward, count: 1), range(0, 3)),
    span("dw — through the trailing whitespace (same line)", focusedText(words, caret: 4), .delete, .motion(.wordForward, count: 1), range(4, 5)),
    span("dw — the word at the line end excludes the newline", focusedText(twoLines, caret: 0), .delete, .motion(.wordForward, count: 1), range(0, 2)),
    span("dw — the last word goes to the document end", focusedText(words, caret: 9), .delete, .motion(.wordForward, count: 1), range(9, 3)),
    span("dw — document end is invalid", focusedText(words, caret: 12), .delete, .motion(.wordForward, count: 1), .invalid),
    // The count applies only to the last step — `d2w` crosses lines (measured).
    span("d2w — crosses lines", focusedText(twoLines, caret: 0), .delete, .motion(.wordForward, count: 2), range(0, 5)),

    // MARK: .motion — the rest
    span("de — to the run end", focusedText(words, caret: 0), .delete, .motion(.wordEndForward, count: 1), range(0, 3)),
    span("de — document end is invalid", focusedText(words, caret: 12), .delete, .motion(.wordEndForward, count: 1), .invalid),
    span("db — to the run start", focusedText(words, caret: 6), .delete, .motion(.wordBackward, count: 1), range(4, 2)),
    span("db — document start is invalid", focusedText(words, caret: 0), .delete, .motion(.wordBackward, count: 1), .invalid),
    span("d$ — to the line end", focusedText(twoLines, caret: 0), .delete, .motion(.lineEnd, count: 1), range(0, 2)),
    span("d$ — already at the line end is invalid", focusedText(twoLines, caret: 2), .delete, .motion(.lineEnd, count: 1), .invalid),
    span("d0 — to the line start", focusedText(twoLines, caret: 4), .delete, .motion(.lineStart, count: 1), range(3, 1)),
    span("d0 — already at the line start is invalid", focusedText(twoLines, caret: 3), .delete, .motion(.lineStart, count: 1), .invalid),
    span("d^ — to the first non-blank", focusedText(indented, caret: 0), .delete, .motion(.lineFirstNonBlank, count: 1), range(0, 2)),
    span("d^ — already at the first non-blank is invalid", focusedText(indented, caret: 2), .delete, .motion(.lineFirstNonBlank, count: 1), .invalid),
    span("dgg (motion form) — to the document start", focusedText(words, caret: 4), .delete, .motion(.documentStart, count: 1), range(0, 4)),
    span("dG (motion form) — to the document end", focusedText(words, caret: 4), .delete, .motion(.documentEnd, count: 1), range(4, 8)),
    // Line motions arrive only as `.linewiseMotion`, and the two append motions never reach edit ranges.
    span("dj (motion form) never arrives", focusedText(twoLines, caret: 0), .delete, .motion(.lineDown, count: 1), .unproven),
    span("dk (motion form) never arrives", focusedText(twoLines, caret: 3), .delete, .motion(.lineUp, count: 1), .unproven),
    span("the a motion is not an edit range", focusedText(words, caret: 4), .delete, .motion(.charRightForAppend, count: 1), .unproven),
    span("the A motion is not an edit range", focusedText(words, caret: 4), .delete, .motion(.lineEndForAppend, count: 1), .unproven),

    // MARK: cw retarget — to the end of the caret's run
    span("cw — middle of a run", focusedText(words, caret: 0), .change, .motion(.wordForward, count: 1), range(0, 3)),
    span("cw — last character of a run", focusedText(words, caret: 2), .change, .motion(.wordForward, count: 1), range(2, 1)),
    span("cw — whitespace run", focusedText(words, caret: 7), .change, .motion(.wordForward, count: 1), range(7, 2)),
    span("cw — at the line end, the previous character", focusedText(twoLines, caret: 2), .change, .motion(.wordForward, count: 1), range(1, 1)),
    span("cw — an empty line is invalid", focusedText(blankLine, caret: 2), .change, .motion(.wordForward, count: 1), .invalid),
    // Counts of 2 or more are plain `e` repetition per the table (the retarget special case is count 1 only).
    span("c2w — e repeated", focusedText(words, caret: 0), .change, .motion(.wordForward, count: 2), range(0, 7)),

    // MARK: .line (`dd`) — the last line goes to the document end (the preceding newline is not absorbed)
    span("dd — inner line", focusedText(threeLines, caret: 0), .delete, .line(count: 1), range(0, 3)),
    span("dd — the last line goes to the document end", focusedText(threeLines, caret: 6), .delete, .line(count: 1), range(6, 2)),
    span("dd — with a trailing newline, through the terminator", focusedText(trailingNewline, caret: 3), .delete, .line(count: 1), range(3, 3)),
    span("yy — same rounding as delete", focusedText(threeLines, caret: 0), .yank, .line(count: 1), range(0, 3)),
    span("cc — keeps the line", focusedText(threeLines, caret: 0), .change, .line(count: 1), range(0, 2)),
    span("2dd — two lines", focusedText(threeLines, caret: 0), .delete, .line(count: 2), range(0, 6)),
    span("2cc — to the end of the last line", focusedText(threeLines, caret: 0), .change, .line(count: 2), range(0, 5)),
    // Clamping — with fewer remaining lines than the count, as many as there are (measured). With
    // none below at all, invalid.
    span("3dd — clamped to the remaining lines", focusedText(threeLines, caret: 3), .delete, .line(count: 3), range(3, 5)),
    span("2dd — the last line is invalid", focusedText(threeLines, caret: 6), .delete, .line(count: 2), .invalid),

    // MARK: .linewiseMotion
    span("dj — current + next line", focusedText(threeLines, caret: 0), .delete, .linewiseMotion(.lineDown, count: 1), range(0, 6)),
    span("dj — the last line is invalid", focusedText(threeLines, caret: 6), .delete, .linewiseMotion(.lineDown, count: 1), .invalid),
    span("dk — previous + current line", focusedText(threeLines, caret: 3), .delete, .linewiseMotion(.lineUp, count: 1), range(0, 6)),
    span("dk — the first line is invalid (edge 2)", focusedText(threeLines, caret: 0), .delete, .linewiseMotion(.lineUp, count: 1), .invalid),
    span("2dk — clamped when too few lines above", focusedText(threeLines, caret: 3), .delete, .linewiseMotion(.lineUp, count: 2), range(0, 6)),
    span("dgg — from the document start through the current line", focusedText(threeLines, caret: 3), .delete, .linewiseMotion(.documentStart, count: 1), range(0, 6)),
    span("cgg — keeps the line", focusedText(threeLines, caret: 3), .change, .linewiseMotion(.documentStart, count: 1), range(0, 5)),
    span("dgg — on the last line, the whole document", focusedText(threeLines, caret: 6), .delete, .linewiseMotion(.documentStart, count: 1), range(0, 8)),
    span("dG — from the current line start to the document end", focusedText(threeLines, caret: 3), .delete, .linewiseMotion(.documentEnd, count: 1), range(3, 5)),
    span("dG — same with a trailing newline", focusedText(trailingNewline, caret: 3), .delete, .linewiseMotion(.documentEnd, count: 1), range(3, 3)),
    span("cG — same as delete (no terminator to round to)", focusedText(threeLines, caret: 3), .change, .linewiseMotion(.documentEnd, count: 1), range(3, 5)),

    // MARK: iw — the whole caret run (exact for runs of 2+ characters)
    span("diw — keyword run", focusedText(words, caret: 1), .delete, .textObject(.word(.inner)), range(0, 3)),
    span("diw — 1-character punctuation run", focusedText(words, caret: 3), .delete, .textObject(.word(.inner)), range(3, 1)),
    span("diw — 2-character whitespace run", focusedText(words, caret: 7), .delete, .textObject(.word(.inner)), range(7, 2)),
    span("diw — at the line end, the previous character's run", focusedText(twoLines, caret: 2), .delete, .textObject(.word(.inner)), range(0, 2)),
    span("diw — an empty line is invalid", focusedText(blankLine, caret: 2), .delete, .textObject(.word(.inner)), .invalid),

    // MARK: Unsupported ranges — delegated (= the current keyboard path as is)
    span("selection is delegated", focusedText(words, caret: 4), .delete, .selection, .unproven),
    span("aw is delegated", focusedText(words, caret: 4), .delete, .textObject(.word(.around)), .unproven),
    span("quote objects are delegated", focusedText(words, caret: 4), .delete, .textObject(.quote(.double, .inner)), .unproven),
    span("bracket-pair objects are delegated", focusedText(words, caret: 4), .delete, .textObject(.pair(.paren, .inner)), .unproven),

    // MARK: Live selection — the starting point cannot be proven
    span("a live selection is delegated", focusedText(words, caret: 0, length: 3), .delete, .motion(.charRight, count: 1), .unproven),

    // MARK: Window truncation — if the answer is outside the window, delegated
    span("dd — line start outside the window", windowed("cdef", at: 100, characterCount: 999, caret: 102), .delete, .line(count: 1), .unproven),
    span("dw — next word outside the window", windowed("cdef", at: 100, characterCount: 999, caret: 101), .delete, .motion(.wordForward, count: 1), .unproven),
    span("diw — the run touches the window edge", windowed("cdef", at: 100, characterCount: 999, caret: 102), .delete, .textObject(.word(.inner)), .unproven),
    span("d$ — line end outside the window", windowed("cdef", at: 100, characterCount: 999, caret: 102), .delete, .motion(.lineEnd, count: 1), .unproven),
    // `dG`, with its constant endpoint, holds even with a truncated window — why no parameterized
    // attribute is needed.
    span("dG — proven even with a truncated window", windowed("cd\nef", at: 100, characterCount: 999, caret: 104), .delete, .linewiseMotion(.documentEnd, count: 1), range(103, 896)),
]

// MARK: - Insertion point fixtures

struct InsertionFixture: Sendable, CustomTestStringConvertible {
    let name: String
    let text: FocusedText
    /// `nil` means openLine; a value means paste (`(before, wise)`).
    let paste: (before: Bool, wise: PasteWise)?
    let above: Bool
    let insertion: FocusedTextOffsets.Insertion

    var testDescription: String { name }
}

private func openLine(
    _ name: String, _ text: FocusedText, above: Bool, _ insertion: FocusedTextOffsets.Insertion
) -> InsertionFixture {
    InsertionFixture(name: name, text: text, paste: nil, above: above, insertion: insertion)
}

private func paste(
    _ name: String, _ text: FocusedText, before: Bool, wise: PasteWise,
    _ insertion: FocusedTextOffsets.Insertion
) -> InsertionFixture {
    InsertionFixture(
        name: name, text: text, paste: (before, wise), above: false, insertion: insertion)
}

let insertionFixtures: [InsertionFixture] = [
    // MARK: openLine — **no folding** is the contract (`o` already at the line end is valid too)
    openLine("o — to the line end", focusedText(twoLines, caret: 0), above: false, .at(2)),
    openLine("o — valid even when already at the line end", focusedText(twoLines, caret: 2), above: false, .at(2)),
    openLine("O — to the line start", focusedText(twoLines, caret: 4), above: true, .at(3)),
    openLine("O — valid even when already at the line start", focusedText(twoLines, caret: 3), above: true, .at(3)),
    openLine("o — delegated when the window is truncated", windowed("cdef", at: 100, characterCount: 999, caret: 102), above: false, .unproven),

    // MARK: charwise paste
    paste("P — right at the caret", focusedText(words, caret: 4), before: true, wise: .charwise, .at(4)),
    paste("p — one character to the right", focusedText(words, caret: 4), before: false, wise: .charwise, .at(5)),
    paste("p — at the line end, the caret stays", focusedText(twoLines, caret: 2), before: false, wise: .charwise, .at(2)),
    paste("p — document end is the same", focusedText(twoLines, caret: 5), before: false, wise: .charwise, .at(5)),

    // MARK: linewise paste — only the last line is `.appendingLine`
    paste("P — line start", focusedText(threeLines, caret: 4), before: true, wise: .linewise, .at(3)),
    paste("p — next line start", focusedText(threeLines, caret: 0), before: false, wise: .linewise, .at(3)),
    paste("p — the last line synthesizes Return", focusedText(threeLines, caret: 6), before: false, wise: .linewise, .appendingLine(8)),
    paste("p — with a trailing newline, to the empty last line", focusedText(trailingNewline, caret: 3), before: false, wise: .linewise, .at(6)),
    // When the caret is **after the trailing newline** (the empty last line), the separating
    // newline already exists — synthesizing `Return` here would add one more empty line, worse than
    // the keyboard path (`p` after `dd` on the last line of `"l1\nl2\n"`).
    paste("p — no synthesis on the empty line after a trailing newline", focusedText(trailingNewline, caret: 6), before: false, wise: .linewise, .at(6)),
    paste("p — delegated when the window is truncated", windowed("cdef", at: 100, characterCount: 999, caret: 102), before: false, wise: .linewise, .unproven),

    // MARK: Live selection
    paste("a live selection is delegated", focusedText(words, caret: 0, length: 3), before: false, wise: .charwise, .unproven),
    openLine("openLine over a selection is delegated too", focusedText(words, caret: 0, length: 3), above: false, .unproven),
]

// MARK: - Visual range fixtures

struct VisualSpanFixture: Sendable, CustomTestStringConvertible {
    let name: String
    let text: FocusedText
    /// `nil` means entry (uses `linewise`); a value means extension.
    let anchor: VisualAnchorState?
    let linewise: Bool
    let motion: Motion
    let span: FocusedTextOffsets.Span

    var testDescription: String { name }
}

private func entry(
    _ name: String, _ text: FocusedText, linewise: Bool, _ span: FocusedTextOffsets.Span
) -> VisualSpanFixture {
    VisualSpanFixture(
        name: name, text: text, anchor: nil, linewise: linewise, motion: .charRight, span: span)
}

private func extend(
    _ name: String, _ document: String, selection: NSRange, anchor: Int,
    _ wise: VisualAnchorState.Wise, _ side: VisualAnchorState.Side, _ motion: Motion,
    _ span: FocusedTextOffsets.Span, column: Int? = nil, originalCaret: Int? = nil
) -> VisualSpanFixture {
    VisualSpanFixture(
        name: name, text: liveText(document, selection: selection),
        anchor: sessionState(
            anchor: anchor, wise: wise, side: side, selection: selection, column: column,
            originalCaret: originalCaret),
        linewise: false, motion: motion, span: span)
}

/// A read over a live selection — the shared input of extension and switching.
private func liveText(_ document: String, selection: NSRange) -> FocusedText {
    let count = document.utf16.count
    return FocusedText(
        selection: selection, characterCount: count, window: document,
        windowRange: NSRange(location: 0, length: count))
}

/// Mid-session state — `pinnedEnd` is derived from side (the same rule the adapter uses to set it via
/// `moved(to:...)`, so the fixtures do not write that rule a second time).
private func sessionState(
    anchor: Int, wise: VisualAnchorState.Wise, side: VisualAnchorState.Side, selection: NSRange,
    column: Int? = nil, originalCaret: Int? = nil
) -> VisualAnchorState {
    VisualAnchorState(
        anchor: anchor, wise: wise, side: side,
        pinnedEnd: side == .left ? selection.location : selection.upperBound, processID: 0,
        originalCaret: originalCaret, focusLineDistance: nil, desiredColumn: column)
}

let visualSpanFixtures: [VisualSpanFixture] = [
    // MARK: Entry — `v` is the one character the caret sits on
    entry("v — middle of the line", focusedText(words, caret: 4), linewise: false, range(4, 1)),
    entry("v — at the line end, the previous character", focusedText(twoLines, caret: 2), linewise: false, range(1, 1)),
    entry("v — document end is the same", focusedText(twoLines, caret: 5), linewise: false, range(4, 1)),
    // Entry has no Vim invalid case — with no character to take, it is demoted to delegation.
    entry("v — an empty line is delegated", focusedText(blankLine, caret: 2), linewise: false, .unproven),
    entry("v — delegated when the window is truncated", windowed("cdef", at: 100, characterCount: 999, caret: 104), linewise: false, .unproven),

    // MARK: Entry — `V` is the whole logical line + terminator
    entry("V — inner line", focusedText(threeLines, caret: 0), linewise: true, range(0, 3)),
    entry("V — the last line goes to the document end", focusedText(threeLines, caret: 6), linewise: true, range(6, 2)),
    entry("V — an empty last line is delegated", focusedText(trailingNewline, caret: 6), linewise: true, .unproven),
    entry("V — delegated when the window is truncated", windowed("cdef", at: 100, characterCount: 999, caret: 102), linewise: true, .unproven),

    // MARK: charwise extension — anchor 4 (`b` of bar), entry selection [4,5)
    extend("vl — widens by one character", words, selection: NSRange(location: 4, length: 1), anchor: 4, .charwise, .left, .charRight, range(4, 2)),
    extend("vh — left of the anchor (exact without re-anchoring)", words, selection: NSRange(location: 4, length: 1), anchor: 4, .charwise, .left, .charLeft, range(3, 2)),
    extend("ve — to the word end (trailing whitespace excluded)", words, selection: NSRange(location: 4, length: 1), anchor: 4, .charwise, .left, .wordEndForward, range(4, 3)),
    extend("vw — through the next word's character", words, selection: NSRange(location: 4, length: 1), anchor: 4, .charwise, .left, .wordForward, range(4, 6)),
    extend("vb — to the previous run's start", words, selection: NSRange(location: 4, length: 1), anchor: 4, .charwise, .left, .wordBackward, range(3, 2)),
    extend("v$ — to the line end", words, selection: NSRange(location: 4, length: 1), anchor: 4, .charwise, .left, .lineEnd, range(4, 8)),
    extend("v0 — to the line start", words, selection: NSRange(location: 4, length: 1), anchor: 4, .charwise, .left, .lineStart, range(0, 5)),
    extend("vgg — to the document start", words, selection: NSRange(location: 4, length: 1), anchor: 4, .charwise, .left, .documentStart, range(0, 5)),
    extend("vG — to the document end", words, selection: NSRange(location: 4, length: 1), anchor: 4, .charwise, .left, .documentEnd, range(4, 8)),
    // Backward form — the anchor is the right end, and so is the app anchor.
    extend("vhh — repeated backward", words, selection: NSRange(location: 3, length: 2), anchor: 4, .charwise, .right, .charLeft, range(2, 3)),
    // In a backward selection `l` brings the cursor back to the anchor character — the selection
    // shrinks to 1 character, not invalid.
    extend("vhl — back to the anchor character", words, selection: NSRange(location: 3, length: 2), anchor: 4, .charwise, .right, .charRight, range(4, 1)),
    // **`e` in the backward form** — the target is **after** the cursor, so unless the direction
    // check and backward floor are pulled back to the cursor spot, the cursor character drops out
    // of the selection (Vim measurement `9lvbe` = `"r  b"`).
    extend("ve — the backward form also takes the cursor character", words, selection: NSRange(location: 4, length: 6), anchor: 9, .charwise, .right, .wordEndForward, range(6, 4)),
    // The boundary where the target meets the anchor — without pulling back it becomes zero-width
    // and is misclassified as invalid (measured `"r "`).
    extend("ve — not invalid even when the target meets the anchor", words, selection: NSRange(location: 4, length: 4), anchor: 7, .charwise, .right, .wordEndForward, range(6, 2)),
    // `l` on the last character of a line **takes the newline** — Vim measurement (`lvl` leaves
    // `"b\n"` in the register). This is where it differs from Normal `l`, which does not cross
    // lines (it does not move to the next line); it stops here only when the focus is already on
    // the terminator (below).
    extend("vl — on the line's last character, through the newline", twoLines, selection: NSRange(location: 1, length: 1), anchor: 1, .charwise, .left, .charRight, range(1, 2)),
    extend("vll — no change on the terminator", twoLines, selection: NSRange(location: 1, length: 2), anchor: 1, .charwise, .left, .charRight, .invalid),
    // `j`/`k` in a charwise session hold **only when the desired column is known** — otherwise skip
    // rather than approximate.
    extend("vj — delegated when the desired column is unknown", words, selection: NSRange(location: 4, length: 1), anchor: 4, .charwise, .left, .lineDown, .unproven),
    // `v$` takes the newline — Vim measurement (the register on a non-last line is `"ab\n"`); this
    // fixture pins it against the opposite wording from session 1 (generalized from a measurement
    // on the last line only).
    extend("v$ — takes the newline", twoLines, selection: NSRange(location: 0, length: 1), anchor: 0, .charwise, .left, .lineEnd, range(0, 3)),

    // MARK: charwise `j`/`k` — desired column (curswant) tracking. `ragged` has line lengths 6/2/6.
    // Moving down from column 2 lands **on the terminator** of the short line `xy` and takes that
    // newline (Vim measurement `llvjd` → `abghi`, lines joined).
    extend("vj — a short line goes through the terminator", ragged, selection: NSRange(location: 2, length: 1), anchor: 2, .charwise, .left, .lineDown, range(2, 8), column: 2),
    // Moving down again **restores** the column — a short line not shaving the column is what
    // curswant is (measured `4lvjj`).
    extend("vjj — the column is restored past a short line", ragged, selection: NSRange(location: 2, length: 8), anchor: 2, .charwise, .left, .lineDown, range(2, 11), column: 2),
    extend("vk — backward keeps the same column", ragged, selection: NSRange(location: 12, length: 1), anchor: 12, .charwise, .left, .lineUp, range(9, 4), column: 2),
    // At the document end/start there is no line to go to — a Vim no-op, so no-post.
    extend("vj — the last line is invalid", ragged, selection: NSRange(location: 12, length: 1), anchor: 12, .charwise, .left, .lineDown, .invalid, column: 2),
    extend("vk — the first line is invalid", ragged, selection: NSRange(location: 2, length: 1), anchor: 2, .charwise, .left, .lineUp, .invalid, column: 2),
    // The column after `$` is **pinned to the line end**, so it sticks to the terminator whatever
    // the next line's length (measured `v$j`).
    extend("v$j — pinned to the line end", ragged, selection: NSRange(location: 0, length: 7), anchor: 0, .charwise, .left, .lineDown, range(0, 10), column: FocusedTextOffsets.lineEndColumn),
    // Landing on an empty line takes that line's newline (measured `vjd` → `def`).
    extend("vj — an empty line goes through its newline", blankLine, selection: NSRange(location: 0, length: 1), anchor: 0, .charwise, .left, .lineDown, range(0, 3), column: 0),

    // MARK: linewise extension — the anchor line is the first line, entry selection [0,3)
    extend("Vj — through the next line", threeLines, selection: NSRange(location: 0, length: 3), anchor: 0, .linewise, .left, .lineDown, range(0, 6)),
    extend("Vk — no change on the first line", threeLines, selection: NSRange(location: 0, length: 3), anchor: 0, .linewise, .left, .lineUp, .invalid),
    extend("VG — to the document end", threeLines, selection: NSRange(location: 0, length: 3), anchor: 0, .linewise, .left, .documentEnd, range(0, 8)),
    extend("Vgg — to the document start", threeLines, selection: NSRange(location: 3, length: 3), anchor: 3, .linewise, .left, .documentStart, range(0, 6)),
    extend("Vj — no change on the last line", threeLines, selection: NSRange(location: 6, length: 2), anchor: 6, .linewise, .left, .lineDown, .invalid),
    // Backward linewise — the app anchor is right after the end of the anchor line.
    extend("Vk — backward", threeLines, selection: NSRange(location: 3, length: 3), anchor: 3, .linewise, .right, .lineUp, range(0, 6)),
    // The 8 charwise motions in a `V` session leave the range unchanged, so no-post.
    extend("l in a V session is no-post", threeLines, selection: NSRange(location: 0, length: 3), anchor: 0, .linewise, .left, .charRight, .invalid),
    extend("w in a V session is no-post", threeLines, selection: NSRange(location: 0, length: 3), anchor: 0, .linewise, .left, .wordForward, .invalid),
    extend("$ in a V session is no-post", threeLines, selection: NSRange(location: 0, length: 3), anchor: 0, .linewise, .left, .lineEnd, .invalid),
]

// MARK: - wise switch fixtures

/// The contract of one switch. Unlike extension it asserts **the anchor too** — a switch is the only place
/// the logical anchor itself moves, so with the range right but the anchor off, the next action quietly dies.
struct VisualSwitchFixture: Sendable, CustomTestStringConvertible {
    let name: String
    let text: FocusedText
    let state: VisualAnchorState
    let toLinewise: Bool
    let selection: FocusedTextOffsets.Selection

    var testDescription: String { name }
}

private func switchFixture(
    _ name: String, _ document: String, selection: NSRange, anchor: Int,
    _ wise: VisualAnchorState.Wise, _ side: VisualAnchorState.Side, toLinewise: Bool,
    column: Int? = nil, originalCaret: Int? = nil, _ expected: FocusedTextOffsets.Selection
) -> VisualSwitchFixture {
    VisualSwitchFixture(
        name: name, text: liveText(document, selection: selection),
        state: sessionState(
            anchor: anchor, wise: wise, side: side, selection: selection, column: column,
            originalCaret: originalCaret),
        toLinewise: toLinewise, selection: expected)
}

let visualSwitchFixtures: [VisualSwitchFixture] = [
    // MARK: ⑥ `v`→`V` — every logical line the selection spans, the new anchor is **the anchor line's start**
    switchFixture(
        "v→V forward — the anchor moves to the line start too", ragged, selection: NSRange(location: 2, length: 8),
        anchor: 2, .charwise, .left, toLinewise: true, column: 2,
        .range(NSRange(location: 0, length: 10), anchor: 0, column: 2)),
    // The backward form's new anchor is **not** an endpoint of the range (it is mid-range) — a
    // value `Span` cannot carry.
    switchFixture(
        "v→V backward — the new anchor is mid-range", ragged, selection: NSRange(location: 9, length: 4),
        anchor: 12, .charwise, .right, toLinewise: true, column: 2,
        .range(NSRange(location: 7, length: 9), anchor: 10, column: 2)),
    switchFixture(
        "v→V — not proven when already linewise", ragged, selection: NSRange(location: 0, length: 7),
        anchor: 0, .linewise, .left, toLinewise: true, column: 0, .unproven),

    // MARK: ⑦ `V`→`v` — the original caret P and the focus line's desired column
    switchFixture(
        "V→v — joins P and the focus line's column", threeLines, selection: NSRange(location: 0, length: 6),
        anchor: 0, .linewise, .left, toLinewise: false, column: 1, originalCaret: 1,
        .range(NSRange(location: 1, length: 4), anchor: 1, column: 1)),
    // A focus line shorter than the column means **on the terminator** — where keyboard ⑦ skipped
    // under the superset block, AX clamps exactly like Vim (a single range write, so no excess
    // strokes).
    switchFixture(
        "V→v — a short focus line goes through the terminator", ragged, selection: NSRange(location: 0, length: 10),
        anchor: 0, .linewise, .left, toLinewise: false, column: 4, originalCaret: 4,
        .range(NSRange(location: 4, length: 6), anchor: 4, column: 4)),
    // A session created by ⑥ does not know P — skip honestly rather than approximate.
    switchFixture(
        "V→v — skipped when the original caret is unknown", threeLines, selection: NSRange(location: 0, length: 6),
        anchor: 0, .linewise, .left, toLinewise: false, column: 1, .unproven),
    switchFixture(
        "V→v — skipped when the desired column is unknown", threeLines, selection: NSRange(location: 0, length: 6),
        anchor: 0, .linewise, .left, toLinewise: false, originalCaret: 1, .unproven),
    switchFixture(
        "V→v — not proven when already charwise", threeLines, selection: NSRange(location: 0, length: 2),
        anchor: 0, .charwise, .left, toLinewise: false, column: 0, originalCaret: 0, .unproven),
]

// MARK: - Sweep helpers

/// `"e\u{0301} x"` — the combining character `é` (1 grapheme, 2 UTF-16 units) ␣ x. Offset
/// boundaries are 0, 2, 3, 4. Unlike emoji, both scalars are in the BMP, so code that counts in
/// UTF-16 produces plausible values even when it splits one, and passes quietly — of the 5 UTF-16
/// pitfalls, this was the only one uncovered.
private let combining = "e\u{0301} x"

extension FocusedTextOffsets.Span {
    var isRange: Bool { if case .range = self { true } else { false } }
}

/// Every grapheme boundary offset this window proves + the two document-bound constants.
/// Output outside this set means some convenience arithmetic happened somewhere.
func graphemeBoundaries(of text: FocusedText) -> Set<Int> {
    var result: Set<Int> = [0, text.characterCount, text.windowRange.location]
    var cursor = text.windowRange.location
    for character in text.window {
        cursor += character.utf16.count
        result.insert(cursor)
    }
    return result
}

func expectBoundedSpan(
    _ span: FocusedTextOffsets.Span, in text: FocusedText,
    sourceLocation: SourceLocation = #_sourceLocation
) {
    guard case .range(let range) = span else { return }
    let boundaries = graphemeBoundaries(of: text)
    #expect(range.location >= 0, sourceLocation: sourceLocation)
    #expect(range.upperBound <= text.characterCount, sourceLocation: sourceLocation)
    #expect(boundaries.contains(range.location), sourceLocation: sourceLocation)
    #expect(boundaries.contains(range.upperBound), sourceLocation: sourceLocation)
    // An empty range is expressed as `.invalid` — a zero-width edit is a silent malfunction where
    // only the operator goes out.
    #expect(range.length > 0, sourceLocation: sourceLocation)
}

/// Looks **only at the range** of Visual output — anchor and desired column are pinned by the
/// dedicated tables below.
func span(of selection: FocusedTextOffsets.Selection) -> FocusedTextOffsets.Span {
    switch selection {
    case .invalid: return .invalid
    case .unproven: return .unproven
    case .range(let range, _, _): return .range(range)
    }
}

func expectBoundedSelection(
    _ selection: FocusedTextOffsets.Selection, in text: FocusedText,
    sourceLocation: SourceLocation = #_sourceLocation
) {
    expectBoundedSpan(span(of: selection), in: text, sourceLocation: sourceLocation)
    // The new anchor is output too — an out-of-bounds anchor quietly turns the next action's
    // `index(of:)` into `.unproven` and kills the session.
    guard case .range(_, let anchor, let column) = selection else { return }
    #expect(anchor >= 0, sourceLocation: sourceLocation)
    #expect(anchor <= text.characterCount, sourceLocation: sourceLocation)
    #expect(graphemeBoundaries(of: text).contains(anchor), sourceLocation: sourceLocation)
    // A column cannot be negative — only the line-end pin sentinel is exceptionally large.
    if let column { #expect(column >= 0, sourceLocation: sourceLocation) }
}

func expectBoundedInsertion(
    _ insertion: FocusedTextOffsets.Insertion, in text: FocusedText,
    sourceLocation: SourceLocation = #_sourceLocation
) {
    switch insertion {
    case .at(let offset), .appendingLine(let offset):
        #expect(offset >= 0, sourceLocation: sourceLocation)
        #expect(offset <= text.characterCount, sourceLocation: sourceLocation)
        #expect(graphemeBoundaries(of: text).contains(offset), sourceLocation: sourceLocation)
    case .unproven:
        break
    }
}

/// The session AX entry sets up — builds the same ingredients as the adapter's `beginSelection` branch.
func beginSession(
    _ document: String, caret: Int, linewise: Bool
) -> (text: FocusedText, state: VisualAnchorState) {
    let text = focusedText(document, caret: caret)
    guard case .range(let range, let anchor, let column) =
        FocusedTextOffsets.visualEntrySelection(linewise: linewise, in: text)
    else { fatalError("a fixture whose entry is not proven") }
    var live = text
    live.selection = range
    return (
        live,
        VisualAnchorState(
            anchor: anchor, wise: linewise ? .linewise : .charwise, side: .left, pinnedEnd: anchor,
            processID: 0, originalCaret: linewise ? caret : nil, focusLineDistance: nil,
            desiredColumn: column)
    )
}

/// Chains output → state → next output — exactly the way the adapter runs.
@discardableResult
func advance(
    _ session: inout (text: FocusedText, state: VisualAnchorState), _ motion: Motion
) -> FocusedTextOffsets.Selection {
    let selection = FocusedTextOffsets.visualExtendSelection(
        for: motion, anchor: session.state, in: session.text)
    if case .range(let range, let anchor, let column) = selection {
        session.state = session.state.moved(to: range, anchor: anchor, column: column)
        session.text.selection = range
    }
    return selection
}

/// Builds a live selection from the entry range to get the extension sweep's input. If the entry is
/// not proven, the caret stays as is, and then the extension is `.unproven`.
func sweepSession(_ text: FocusedText, linewise: Bool) -> (FocusedText, VisualAnchorState)? {
    guard case .range(let selection, let anchor, let column) =
        FocusedTextOffsets.visualEntrySelection(linewise: linewise, in: text)
    else { return nil }
    var live = text
    live.selection = selection
    // `originalCaret` and `desiredColumn` are filled by AX entry, so the sweep runs with them
    // filled too — left empty, `j`/`k` and `V`→`v` would all fall to `.unproven` and the sweep
    // would never walk those paths.
    let state = VisualAnchorState(
        anchor: anchor, wise: linewise ? .linewise : .charwise, side: .left,
        pinnedEnd: anchor, processID: 0, originalCaret: text.selection.location,
        focusLineDistance: nil, desiredColumn: column)
    return (live, state)
}

struct FocusedTextOffsetsTests {
    @Test("Caret motion offset table", arguments: offsetFixtures)
    func caretTargets(_ fixture: OffsetFixture) {
        #expect(FocusedTextOffsets.caretTarget(for: fixture.motion, in: fixture.text) == fixture.target)
    }

    /// Does the table cover the whole vocabulary — a new motion gets caught here. `j`/`k` must be
    /// in the table too as delegation cases ("gives no answer" is an explicit contract).
    @Test("The table covers every Motion case")
    func tableCoversEveryMotion() {
        let covered = Set(offsetFixtures.map(\.motion))
        for motion in Motion.allCases {
            #expect(covered.contains(motion), "motion missing from the table: \(motion)")
        }
    }

    /// Bounds invariant — output always lies inside the document. If this broke, `provenWriteRange`
    /// would filter it, but being filtered means that vocabulary quietly dies, so it is caught here
    /// first.
    @Test("Output is always within 0...characterCount", arguments: offsetFixtures)
    func targetsStayInsideDocument(_ fixture: OffsetFixture) {
        guard case .caret(let offset) = fixture.target else { return }
        #expect(offset >= 0)
        #expect(offset <= fixture.text.characterCount)
    }

    @Test("All 5 line terminator forms give the same answer", arguments: lineTerminators)
    func lineTerminatorsAgree(_ terminator: String) {
        let document = "ab\(terminator)cd"
        let secondLine = ("ab" + terminator).utf16.count

        // At the end of the first line (before the terminator): `$` is invalid, and so is `l` (it
        // does not cross lines).
        #expect(FocusedTextOffsets.caretTarget(for: .lineEnd, in: focusedText(document, caret: 2)) == .invalid)
        #expect(
            FocusedTextOffsets.caretTarget(for: .charRight, in: focusedText(document, caret: 2))
                == .invalid)
        // At the start of the second line: `0` is invalid, and so is `h`.
        #expect(
            FocusedTextOffsets.caretTarget(
                for: .lineStart, in: focusedText(document, caret: secondLine)) == .invalid)
        #expect(
            FocusedTextOffsets.caretTarget(
                for: .charLeft, in: focusedText(document, caret: secondLine)) == .invalid)
        // From the start of the first line, `$` is before the terminator.
        #expect(
            FocusedTextOffsets.caretTarget(for: .lineEnd, in: focusedText(document, caret: 0))
                == .caret(2))
    }

    /// **Output always lies on a grapheme cluster boundary.** Notion was measured to accept an offset in
    /// the middle of a surrogate pair without correction (session 1), and read-back verification does not
    /// catch it either, so this invariant is the only line of defense.
    @Test("Output lands only on boundaries, even over emoji and combining characters")
    func targetsLandOnGraphemeBoundaries() {
        // "a👨‍👩‍👧x" — the ZWJ family emoji is one cluster of several UTF-16 units.
        let document = "a👨‍👩‍👧x"
        let afterEmoji = document.utf16.count - 1

        // `l` skips the whole emoji (not 1 UTF-16 unit).
        #expect(
            FocusedTextOffsets.caretTarget(for: .charRight, in: focusedText(document, caret: 1))
                == .caret(afterEmoji))
        // `h` coming back uses the same boundary.
        #expect(
            FocusedTextOffsets.caretTarget(
                for: .charLeft, in: focusedText(document, caret: afterEmoji)) == .caret(1))
    }

    /// If the caret itself is not on a boundary (mid-surrogate), nothing is proven — correcting it and
    /// going on would write "exactly the wrong spot".
    @Test("A caret in the middle of a cluster is not proven")
    func midClusterCaretIsUnproven() {
        let document = "a👍b"  // 👍 is 2 UTF-16 units — offset 2 is mid-pair.
        #expect(
            FocusedTextOffsets.caretTarget(for: .charRight, in: focusedText(document, caret: 2))
                == .unproven)
    }

    /// An app whose window length disagrees with `windowRange` cannot use the window as grounds — a guard
    /// shared with Analysis (`offsetInWindow`).
    @Test("A mismatched window length is not proven")
    func inconsistentWindowIsUnproven() {
        let text = FocusedText(
            selection: NSRange(location: 1, length: 0), characterCount: 12,
            window: "ab", windowRange: NSRange(location: 0, length: 5))
        #expect(FocusedTextOffsets.caretTarget(for: .charRight, in: text) == .unproven)
    }

    // MARK: Range tables

    @Test("Edit range table", arguments: spanFixtures)
    func editSpans(_ fixture: SpanFixture) {
        #expect(
            FocusedTextOffsets.editSpan(for: fixture.op, range: fixture.range, in: fixture.text)
                == fixture.span)
    }

    @Test("Insertion point table", arguments: insertionFixtures)
    func insertions(_ fixture: InsertionFixture) {
        let actual =
            if let paste = fixture.paste {
                FocusedTextOffsets.pasteInsertion(
                    before: paste.before, wise: paste.wise, in: fixture.text)
            } else {
                FocusedTextOffsets.openLineInsertion(above: fixture.above, in: fixture.text)
            }
        #expect(actual == fixture.insertion)
    }

    @Test("Visual range table", arguments: visualSpanFixtures)
    func visualSpans(_ fixture: VisualSpanFixture) {
        let actual =
            if let anchor = fixture.anchor {
                FocusedTextOffsets.visualExtendSelection(
                    for: fixture.motion, anchor: anchor, in: fixture.text)
            } else {
                FocusedTextOffsets.visualEntrySelection(
                    linewise: fixture.linewise, in: fixture.text)
            }
        #expect(span(of: actual) == fixture.span)
    }

    @Test("wise switch table", arguments: visualSwitchFixtures)
    func visualSwitches(_ fixture: VisualSwitchFixture) {
        #expect(
            FocusedTextOffsets.visualSwitchSelection(
                toLinewise: fixture.toLinewise, anchor: fixture.state, in: fixture.text)
                == fixture.selection)
    }

    /// **End-to-end tests chaining a session** — this catches what single-action tables cannot: the desired
    /// column only means something across actions (`vjj` restoring the column), and a switch takes the
    /// state an earlier extension built as input. It runs exactly the way the adapter does (`output →
    /// moved(to:) → next output`), so the state derivation rules are pinned too.
    @Test("vjj — the column is restored past a short line")
    func desiredColumnSurvivesShortLine() {
        var session = beginSession(ragged, caret: 2, linewise: false)
        // `j` from `c` (column 2) of `abcdef` — lands on the terminator of the short line `xy` and
        // takes that newline.
        #expect(advance(&session, .lineDown) == .range(NSRange(location: 2, length: 8), anchor: 2, column: 2))
        // One more `j` — column 2 is restored, through `i` of `ghijkl` (a short line does not shave
        // the column).
        #expect(advance(&session, .lineDown) == .range(NSRange(location: 2, length: 11), anchor: 2, column: 2))
        #expect(session.state.side == .left)
        #expect(session.state.pinnedEnd == 2)
    }

    /// The desired column after `e` must count from **the cursor spot** (target − 1) — counting
    /// from the target makes the following `j` take one more column. A 1-character difference that
    /// stays hidden unless `j`/`k` mix in, and builds up quietly. Vim measurement: `vej` yields
    /// `"foo.bar\nabc"` (through column 2 of the second line).
    @Test("vej — e's cursor column carries to the next line")
    func wordEndColumnIsCursorColumn() {
        var session = beginSession("foo.bar\nabcdefg", caret: 0, linewise: false)
        #expect(advance(&session, .wordEndForward) == .range(NSRange(location: 0, length: 3), anchor: 0, column: 2))
        #expect(advance(&session, .lineDown) == .range(NSRange(location: 0, length: 11), anchor: 0, column: 2))
    }

    /// **The column must be a Character delta** — subtracting absolute offsets gives a UTF-16 delta that
    /// inflates for a caret before an emoji, and that value becomes the focus of `V`→`v`, widening the
    /// selection by one character. The grapheme boundary invariant passes anything that is an element of
    /// `offsets`, so it cannot catch this error.
    @Test("The column of V entry is in characters, not UTF-16")
    func linewiseEntryColumnIsCharacterDelta() {
        // "a👍bc\ndef" — a0 👍1 (2 units) b3 c4 ⏎5 d6…, `b` (offset 3) is character index 2.
        let text = focusedText("a👍bc\ndef", caret: 3)
        #expect(
            FocusedTextOffsets.visualEntrySelection(linewise: true, in: text)
                == .range(NSRange(location: 0, length: 6), anchor: 0, column: 2))

        var live = text
        live.selection = NSRange(location: 0, length: 6)
        let state = sessionState(
            anchor: 0, wise: .linewise, side: .left, selection: live.selection, column: 2,
            originalCaret: 3)
        // With a column of 3 (the UTF-16 delta) it would reach `c` and become `"bc"`.
        #expect(
            FocusedTextOffsets.visualSwitchSelection(toLinewise: false, anchor: state, in: live)
                == .range(NSRange(location: 3, length: 1), anchor: 3, column: 2))
    }

    /// The column after `$` is pinned to the line end — Vim curswant MAXCOL (measured: `v$j` takes
    /// through the next line's newline).
    @Test("v$j — sticks to the line end")
    func lineEndColumnSticks() {
        var session = beginSession(ragged, caret: 0, linewise: false)
        #expect(advance(&session, .lineEnd) == .range(NSRange(location: 0, length: 7), anchor: 0, column: FocusedTextOffsets.lineEndColumn))
        #expect(advance(&session, .lineDown) == .range(NSRange(location: 0, length: 10), anchor: 0, column: FocusedTextOffsets.lineEndColumn))
    }

    /// Counting the column for `G` needs the start of the last line, which the window cannot reach
    /// — leaving it unknown makes the following `j`/`k` skip honestly instead of approximating.
    @Test("j after vG does not know the column and skips")
    func unknownColumnSkipsVerticalMotion() {
        var session = beginSession(ragged, caret: 2, linewise: false)
        #expect(advance(&session, .documentEnd) == .range(NSRange(location: 2, length: 14), anchor: 2, column: nil))
        #expect(advance(&session, .lineUp) == .unproven)
    }

    /// `v`→`V`→`v` **restores the original selection** — Vim measurement (`llvjVv` gives the same
    /// selection as `llvj`), and the spot keyboard ⑥ gave up on because of column approximation, AX
    /// restores to the exact value.
    @Test("vjVv — returns to the original charwise selection")
    func switchRoundTripRestoresSelection() {
        var session = beginSession(ragged, caret: 2, linewise: false)
        let extended = advance(&session, .lineDown)
        #expect(extended == .range(NSRange(location: 2, length: 8), anchor: 2, column: 2))

        // `V` — rounds to logical lines and keeps the charwise anchor as `originalCaret` (the
        // adapter's rule).
        guard case .range(let rounded, let roundedAnchor, let roundedColumn) =
            FocusedTextOffsets.visualSwitchSelection(
                toLinewise: true, anchor: session.state, in: session.text)
        else { return #expect(Bool(false), "v→V was not proven") }
        let charwiseAnchor = session.state.anchor
        session.state = session.state.moved(
            to: rounded, anchor: roundedAnchor, column: roundedColumn)
        session.state.wise = .linewise
        session.state.originalCaret = charwiseAnchor
        session.text.selection = rounded
        #expect(rounded == NSRange(location: 0, length: 10))

        // `v` — the restored selection equals that of `vj`.
        #expect(
            FocusedTextOffsets.visualSwitchSelection(
                toLinewise: false, anchor: session.state, in: session.text) == extended)
    }

    // MARK: Exhaustive sweeps

    /// Does the `.motion` range table cover the whole vocabulary — so a new motion does not quietly
    /// slip in unimplemented.
    @Test("The range table covers every Motion case")
    func spanTableCoversEveryMotion() {
        var covered: Set<Motion> = []
        for fixture in spanFixtures {
            if case .motion(let motion, _) = fixture.range { covered.insert(motion) }
        }
        for motion in Motion.allCases {
            #expect(covered.contains(motion), "motion missing from the range table: \(motion)")
        }
    }

    /// Are all `TextRange` and `Operator` cases in the table? `TextRange` has associated values and
    /// cannot be `CaseIterable`, so an exhaustive switch plays that role — when cases grow,
    /// compilation breaks here.
    @Test("The range table covers every TextRange and Operator case")
    func spanTableCoversEveryRangeKind() {
        var kinds: Set<String> = []
        var linewiseMotions: Set<Motion> = []
        var operators: Set<VimAction.Operator> = []
        for fixture in spanFixtures {
            operators.insert(fixture.op)
            switch fixture.range {
            case .motion: kinds.insert("motion")
            case .line: kinds.insert("line")
            case .linewiseMotion(let motion, _):
                kinds.insert("linewiseMotion")
                linewiseMotions.insert(motion)
            case .textObject: kinds.insert("textObject")
            case .selection: kinds.insert("selection")
            }
        }
        #expect(kinds == ["motion", "line", "linewiseMotion", "textObject", "selection"])
        #expect(linewiseMotions == [.lineUp, .lineDown, .documentStart, .documentEnd])
        #expect(operators == [.delete, .change, .yank])
    }

    /// Are all three branches in the table — if any is empty, that branch exists only in code, unverified.
    @Test("The table covers all three branches")
    func tablesCoverEveryOutcome() {
        #expect(spanFixtures.contains { $0.span == .invalid })
        #expect(spanFixtures.contains { $0.span.isRange })
        #expect(spanFixtures.contains { $0.span == .unproven })

        #expect(insertionFixtures.contains { if case .at = $0.insertion { true } else { false } })
        #expect(
            insertionFixtures.contains {
                if case .appendingLine = $0.insertion { true } else { false }
            })
        #expect(insertionFixtures.contains { $0.insertion == .unproven })

        #expect(visualSpanFixtures.contains { $0.span == .invalid })
        #expect(visualSpanFixtures.contains { $0.span.isRange })
        #expect(visualSpanFixtures.contains { $0.span == .unproven })
    }

    /// **openLine never produces `.appendingLine`** — that case is only for linewise `p` on the last line,
    /// and `o`/`O` always post `Return`.
    @Test("openLine never produces appendingLine")
    func openLineNeverAppendsLine() {
        for fixture in insertionFixtures where fixture.paste == nil {
            if case .appendingLine = fixture.insertion {
                Issue.record("openLine produced appendingLine: \(fixture.name)")
            }
        }
    }

    /// Bounds invariant + **grapheme boundaries** — checks that output went through an element of
    /// `Window.offsets` or a document-bound constant. Convenience arithmetic (adding `caret + 1` in
    /// UTF-16 and the like) is caught here.
    @Test("Both ends of a range are grapheme boundaries inside the document", arguments: spanFixtures)
    func spansLandOnGraphemeBoundaries(_ fixture: SpanFixture) {
        expectBoundedSpan(fixture.span, in: fixture.text)
    }

    @Test("Visual ranges keep the same invariant", arguments: visualSpanFixtures)
    func visualSpansLandOnGraphemeBoundaries(_ fixture: VisualSpanFixture) {
        expectBoundedSpan(fixture.span, in: fixture.text)
    }

    @Test("Insertion points are grapheme boundaries too", arguments: insertionFixtures)
    func insertionsLandOnGraphemeBoundaries(_ fixture: InsertionFixture) {
        let boundaries = graphemeBoundaries(of: fixture.text)
        switch fixture.insertion {
        case .at(let offset), .appendingLine(let offset):
            #expect(boundaries.contains(offset))
            #expect(offset >= 0)
            #expect(offset <= fixture.text.characterCount)
        case .unproven:
            break
        }
    }

    /// Every document × every caret × every vocabulary entry — if the tables pin the answers, this sweep pins
    /// that **even where there is no answer, nothing traps and the bounds hold**. Off-by-one errors in index
    /// arithmetic die here.
    @Test("Exhaustive sweep — no caret ever leaves the bounds")
    func exhaustiveSweep() {
        let documents = [
            words, twoLines, indented, threeLines, trailingNewline, blankLine, combining,
            "", "\n", "  \n", "\r\n\r\n", "a",
        ]
        for document in documents {
            for caret in 0...document.utf16.count {
                let text = focusedText(document, caret: caret)
                let sessions = [sweepSession(text, linewise: false), sweepSession(text, linewise: true)]
                for motion in Motion.allCases {
                    for op in [VimAction.Operator.delete, .change, .yank] {
                        expectBoundedSpan(
                            FocusedTextOffsets.editSpan(
                                for: op, range: .motion(motion, count: 2), in: text), in: text)
                        expectBoundedSpan(
                            FocusedTextOffsets.editSpan(
                                for: op, range: .linewiseMotion(motion, count: 2), in: text),
                            in: text)
                    }
                    for case .some(let (live, anchor)) in sessions {
                        expectBoundedSelection(
                            FocusedTextOffsets.visualExtendSelection(
                                for: motion, anchor: anchor, in: live), in: live)
                    }
                }
                for op in [VimAction.Operator.delete, .change, .yank] {
                    expectBoundedSpan(
                        FocusedTextOffsets.editSpan(for: op, range: .line(count: 2), in: text),
                        in: text)
                    expectBoundedSpan(
                        FocusedTextOffsets.editSpan(
                            for: op, range: .textObject(.word(.inner)), in: text), in: text)
                }
                for linewise in [false, true] {
                    expectBoundedSelection(
                        FocusedTextOffsets.visualEntrySelection(linewise: linewise, in: text),
                        in: text)
                    for case .some(let (live, anchor)) in sessions {
                        expectBoundedSelection(
                            FocusedTextOffsets.visualSwitchSelection(
                                toLinewise: linewise, anchor: anchor, in: live), in: live)
                    }
                }
                expectBoundedInsertion(
                    FocusedTextOffsets.openLineInsertion(above: caret.isMultiple(of: 2), in: text),
                    in: text)
                for wise in [PasteWise.charwise, .linewise] {
                    for before in [false, true] {
                        expectBoundedInsertion(
                            FocusedTextOffsets.pasteInsertion(
                                before: before, wise: wise, in: text), in: text)
                    }
                }
            }
        }
    }

    // MARK: UTF-16 pitfalls

    /// **Combining characters** — `e` + U+0301 is 1 grapheme, 2 UTF-16 units. Unlike emoji
    /// (surrogates), both scalars are in the BMP, so code counting in UTF-16 units produces
    /// plausible values even when it splits one.
    @Test("Combining characters are handled whole")
    func combiningMarkIsOneCharacter() {
        // "é x" — é0 (2 units) ␣2 x3, document end 4.
        let text = focusedText(combining, caret: 0)
        #expect(
            FocusedTextOffsets.editSpan(for: .delete, range: .motion(.charRight, count: 1), in: text)
                == .range(NSRange(location: 0, length: 2)))
        #expect(
            FocusedTextOffsets.editSpan(for: .delete, range: .textObject(.word(.inner)), in: text)
                == .range(NSRange(location: 0, length: 2)))
        #expect(
            FocusedTextOffsets.visualEntrySelection(linewise: false, in: text)
                == .range(NSRange(location: 0, length: 2), anchor: 0, column: 0))
        #expect(FocusedTextOffsets.pasteInsertion(before: false, wise: .charwise, in: text) == .at(2))
        // `dh` coming back uses the same boundary.
        #expect(
            FocusedTextOffsets.editSpan(
                for: .delete, range: .motion(.charLeft, count: 1), in: focusedText(combining, caret: 2))
                == .range(NSRange(location: 0, length: 2)))
    }

    /// A caret in the middle of a combining character proves nothing — the same rule as for surrogates.
    @Test("A caret in the middle of a combining character is not proven")
    func midCombiningCaretIsUnproven() {
        let text = focusedText(combining, caret: 1)
        #expect(FocusedTextOffsets.editSpan(for: .delete, range: .line(count: 1), in: text) == .unproven)
        #expect(FocusedTextOffsets.visualEntrySelection(linewise: false, in: text) == .unproven)
        #expect(FocusedTextOffsets.openLineInsertion(above: false, in: text) == .unproven)
    }

    /// All 5 line terminator forms give the same answer for **ranges** too — `\r\n` is one `Character`, so even where the terminator
    /// **`ddp` end to end** — chains the two functions to pin the whole idiom. There is a regression
    /// here that neither side alone catches: if `dd` on the last line absorbed the preceding newline,
    /// the clipboard would become `"\nl3"` and the following `p` would make an empty line (dogfooding
    /// measurement). The clipboard is the register, so the cut range decides the register's shape
    /// (`20260810_ax-offset-semantics-caret-model-vim-exact.md`).
    @Test("ddp — on the last line the two lines swap")
    func lastLineDeleteThenPasteSwapsLines() {
        // ① `dd` goes from the line start to the document end — leaving the preceding newline (one
        // empty line remains).
        #expect(
            FocusedTextOffsets.editSpan(
                for: .delete, range: .line(count: 1), in: focusedText(threeLines, caret: 6))
                == .range(NSRange(location: 6, length: 2)))
        // ② After the cut the document is `"l1\nl2\n"` and the caret is on the empty last line (6).
        //    The separating newline already exists, so `p` does not synthesize a newline and pastes
        //    right there → `l1\nl2\nl3`.
        #expect(
            FocusedTextOffsets.pasteInsertion(
                before: false, wise: .linewise, in: focusedText(trailingNewline, caret: 6))
                == .at(6))
    }

    /// is 2 long, rounding does not slip.
    @Test("Ranges agree across all 5 line terminator forms", arguments: lineTerminators)
    func lineTerminatorsAgreeForSpans(_ terminator: String) {
        let document = "ab\(terminator)cd"
        let width = terminator.utf16.count
        let secondLine = 2 + width
        let first = focusedText(document, caret: 0)
        let last = focusedText(document, caret: secondLine)

        // `dd` includes the terminator, and `cc` keeps the line.
        #expect(
            FocusedTextOffsets.editSpan(for: .delete, range: .line(count: 1), in: first)
                == .range(NSRange(location: 0, length: secondLine)))
        #expect(
            FocusedTextOffsets.editSpan(for: .change, range: .line(count: 1), in: first)
                == .range(NSRange(location: 0, length: 2)))
        // The last line goes to the document end — the preceding terminator is not absorbed (one
        // empty line remains).
        #expect(
            FocusedTextOffsets.editSpan(for: .delete, range: .line(count: 1), in: last)
                == .range(NSRange(location: secondLine, length: 2)))
        // `V` entry takes the terminator too — the column is the distance from the caret to the
        // line start (0).
        #expect(
            FocusedTextOffsets.visualEntrySelection(linewise: true, in: first)
                == .range(NSRange(location: 0, length: secondLine), anchor: 0, column: 0))
        // Line-end `diw` is the previous character's run (it does not cross the terminator).
        #expect(
            FocusedTextOffsets.editSpan(
                for: .delete, range: .textObject(.word(.inner)), in: focusedText(document, caret: 2))
                == .range(NSRange(location: 0, length: 2)))
        // The insertion point of linewise `p` is the next line start.
        #expect(
            FocusedTextOffsets.pasteInsertion(before: false, wise: .linewise, in: first)
                == .at(secondLine))
    }

    /// **Non-ASCII is `keyword`** — the exact opposite of `FocusedText.RunClass` (non-ASCII = `other`),
    /// which is why this layer is a separate namespace. `w` has to work in CJK documents.
    @Test("CJK is a single word run")
    func cjkIsOneKeywordRun() {
        let document = "한글 abc"  // 한0 글1 ␣2 a3 b4 c5, document end 6
        #expect(
            FocusedTextOffsets.caretTarget(for: .wordForward, in: focusedText(document, caret: 0))
                == .caret(3))
        #expect(
            FocusedTextOffsets.caretTarget(
                for: .wordEndForward, in: focusedText(document, caret: 0)) == .caret(2))
    }
}
