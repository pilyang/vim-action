//
//  FocusedTextAnalysisTests.swift
//  VimActionTests
//

import Foundation
import Testing

@testable import VimAction

// MARK: - Fixtures

/// One row of the derived query contract table. **This table is the contract** — when a boundary check changes, this changes first.
struct FocusedTextQueryFixture: Sendable, CustomTestStringConvertible {
    var name: String
    var text: FocusedText
    var caretOffsetInWindow: Int?
    var isAtDocumentStart: Bool
    var isAtDocumentEnd: Bool
    var isAtLineStart: Bool
    var isAtLineEnd: Bool
    var charactersToLineEnd: Int?
    var charactersToLineStart: Int?
    var linesAboveCaret: Int?
    var isOnLastLine: Bool
    var provesNoWordStartAhead: Bool
    var isAtLineFirstNonBlank: Bool
    var caretRunIsSingleCharacter: Bool
    var caretIsAtRunEnd: Bool
    var runClassBeforeLineEnd: FocusedText.RunClass?

    var testDescription: String { name }
}

/// Builds a read whose window is the whole document — exactly the shape the reader's clamp produces on a short document.
/// (The saturation table in `EditKeyMapperTests` uses this helper too — both tables stand on the same document model.)
func focusedText(_ document: String, caret: Int, length: Int = 0) -> FocusedText {
    let count = document.utf16.count
    return FocusedText(
        selection: NSRange(location: caret, length: length), characterCount: count,
        window: document, windowRange: NSRange(location: 0, length: count))
}

/// Document `"ab\ncd"` — the minimal form with one newline. Offsets: a0 b1 \n2 c3 d4, document end is 5.
private let twoLines = "ab\ncd"

let focusedTextQueryFixtures: [FocusedTextQueryFixture] = [
    .init(
        name: "Middle of the first line (a|b)", text: focusedText(twoLines, caret: 1),
        caretOffsetInWindow: 1, isAtDocumentStart: false, isAtDocumentEnd: false,
        isAtLineStart: false, isAtLineEnd: false,
        charactersToLineEnd: 1, charactersToLineStart: 1, linesAboveCaret: 0,
        isOnLastLine: false, provesNoWordStartAhead: false, isAtLineFirstNonBlank: false,
        // `b` is the last character of the `ab` run — the newline ends the run.
        caretRunIsSingleCharacter: false, caretIsAtRunEnd: true, runClassBeforeLineEnd: nil),
    .init(
        name: "Document start (|ab)", text: focusedText(twoLines, caret: 0),
        caretOffsetInWindow: 0, isAtDocumentStart: true, isAtDocumentEnd: false,
        isAtLineStart: true, isAtLineEnd: false,
        charactersToLineEnd: 2, charactersToLineStart: 0, linesAboveCaret: 0,
        isOnLastLine: false, provesNoWordStartAhead: false, isAtLineFirstNonBlank: true,
        caretRunIsSingleCharacter: false, caretIsAtRunEnd: false, runClassBeforeLineEnd: nil),
    .init(
        name: "End of the first line — just before the newline (ab|\\n)", text: focusedText(twoLines, caret: 2),
        caretOffsetInWindow: 2, isAtDocumentStart: false, isAtDocumentEnd: false,
        isAtLineStart: false, isAtLineEnd: true,
        charactersToLineEnd: 0, charactersToLineStart: 2, linesAboveCaret: 0,
        isOnLastLine: false, provesNoWordStartAhead: false, isAtLineFirstNonBlank: false,
        // On the caret is a newline, so there is no run. Vim's cursor sits on the **preceding** character.
        caretRunIsSingleCharacter: false, caretIsAtRunEnd: false, runClassBeforeLineEnd: .keyword),
    .init(
        name: "Start of the second line — just after the newline (\\n|cd)", text: focusedText(twoLines, caret: 3),
        caretOffsetInWindow: 3, isAtDocumentStart: false, isAtDocumentEnd: false,
        isAtLineStart: true, isAtLineEnd: false,
        charactersToLineEnd: 2, charactersToLineStart: 0, linesAboveCaret: 1,
        isOnLastLine: true, provesNoWordStartAhead: true, isAtLineFirstNonBlank: true,
        caretRunIsSingleCharacter: false, caretIsAtRunEnd: false, runClassBeforeLineEnd: nil),
    .init(
        name: "Document end (cd|) — also the end of the last line", text: focusedText(twoLines, caret: 5),
        caretOffsetInWindow: 5, isAtDocumentStart: false, isAtDocumentEnd: true,
        isAtLineStart: false, isAtLineEnd: true,
        charactersToLineEnd: 0, charactersToLineStart: 2, linesAboveCaret: 1,
        isOnLastLine: true, provesNoWordStartAhead: true, isAtLineFirstNonBlank: false,
        caretRunIsSingleCharacter: false, caretIsAtRunEnd: false, runClassBeforeLineEnd: .keyword),
    .init(
        name: "Empty document — both start and end", text: focusedText("", caret: 0),
        caretOffsetInWindow: 0, isAtDocumentStart: true, isAtDocumentEnd: true,
        isAtLineStart: true, isAtLineEnd: true,
        charactersToLineEnd: 0, charactersToLineStart: 0, linesAboveCaret: 0,
        isOnLastLine: true, provesNoWordStartAhead: true, isAtLineFirstNonBlank: false,
        // Nothing to delete and nothing to change — the only spot where `cw` stays invalid.
        caretRunIsSingleCharacter: false, caretIsAtRunEnd: false, runClassBeforeLineEnd: nil),
    .init(
        name: "On an empty line (ab\\n|\\ncd)", text: focusedText("ab\n\ncd", caret: 3),
        caretOffsetInWindow: 3, isAtDocumentStart: false, isAtDocumentEnd: false,
        isAtLineStart: true, isAtLineEnd: true,
        charactersToLineEnd: 0, charactersToLineStart: 0, linesAboveCaret: 1,
        isOnLastLine: false, provesNoWordStartAhead: false, isAtLineFirstNonBlank: false,
        // At line end, but the preceding character is a newline too — a newline is a run terminator, so there is nothing to take.
        caretRunIsSingleCharacter: false, caretIsAtRunEnd: false, runClassBeforeLineEnd: nil),
    // With a live selection, line-end checks use the **selection end** — using the start would throw off every
    // check after a Visual extension. (Only the line-**start** queries look at the selection start.)
    // Run queries follow the same rule; blocking refinement on a live selection is the mapper's guard.
    .init(
        name: "Selection (a[b]\\ncd) — ends at line end", text: focusedText(twoLines, caret: 1, length: 1),
        caretOffsetInWindow: 1, isAtDocumentStart: false, isAtDocumentEnd: false,
        isAtLineStart: false, isAtLineEnd: true,
        charactersToLineEnd: 0, charactersToLineStart: 1, linesAboveCaret: 0,
        isOnLastLine: false, provesNoWordStartAhead: false, isAtLineFirstNonBlank: false,
        caretRunIsSingleCharacter: false, caretIsAtRunEnd: true, runClassBeforeLineEnd: .keyword),
]

// MARK: - Tests

struct FocusedTextAnalysisTests {
    @Test("Derived query golden — boundary checks follow the contract", arguments: focusedTextQueryFixtures)
    func derivesQueriesAsContracted(_ fixture: FocusedTextQueryFixture) {
        #expect(fixture.text.caretOffsetInWindow == fixture.caretOffsetInWindow, "\(fixture.name)")
        #expect(fixture.text.isAtDocumentStart == fixture.isAtDocumentStart, "\(fixture.name)")
        #expect(fixture.text.isAtDocumentEnd == fixture.isAtDocumentEnd, "\(fixture.name)")
        #expect(fixture.text.isAtLineStart == fixture.isAtLineStart, "\(fixture.name)")
        #expect(fixture.text.isAtLineEnd == fixture.isAtLineEnd, "\(fixture.name)")
        #expect(fixture.text.charactersToLineEnd == fixture.charactersToLineEnd, "\(fixture.name)")
        #expect(
            fixture.text.charactersToLineStart == fixture.charactersToLineStart, "\(fixture.name)")
        #expect(fixture.text.linesAboveCaret == fixture.linesAboveCaret, "\(fixture.name)")
        #expect(fixture.text.isOnLastLine == fixture.isOnLastLine, "\(fixture.name)")
        #expect(
            fixture.text.provesNoWordStartAhead == fixture.provesNoWordStartAhead, "\(fixture.name)")
        #expect(
            fixture.text.isAtLineFirstNonBlank == fixture.isAtLineFirstNonBlank, "\(fixture.name)")
        #expect(
            fixture.text.caretRunIsSingleCharacter == fixture.caretRunIsSingleCharacter,
            "\(fixture.name)")
        #expect(fixture.text.caretIsAtRunEnd == fixture.caretIsAtRunEnd, "\(fixture.name)")
        #expect(
            fixture.text.runClassBeforeLineEnd == fixture.runClassBeforeLineEnd, "\(fixture.name)")
    }

    /// A 1-character run is where the range of `iw` is **settled as that 1 character** — with longer runs the strokes
    /// would scale with the offset, so no answer is given there (refinement given up = the current 3 strokes).
    @Test("The 1-character run check is true only when the classes on both sides differ")
    func detectsSingleCharacterRuns() {
        let document = "foo bar.baz  qux"

        #expect(focusedText(document, caret: 3).caretRunIsSingleCharacter, "1 space between words")
        #expect(focusedText(document, caret: 7).caretRunIsSingleCharacter, "1-character punctuation (.)")
        #expect(focusedText(document, caret: 1).caretRunIsSingleCharacter == false, "middle of a word")
        #expect(focusedText(document, caret: 11).caretRunIsSingleCharacter == false, "2 spaces")
        #expect(focusedText(document, caret: 12).caretRunIsSingleCharacter == false, "end of 2 spaces")
        #expect(focusedText(document, caret: 16).caretRunIsSingleCharacter == false, "document end — no character")

        // Document boundaries are run boundaries too — if one side is the window start/end, that direction counts as proven.
        #expect(focusedText("a b", caret: 0).caretRunIsSingleCharacter, "1-character word at document start")
        #expect(focusedText("a b", caret: 2).caretRunIsSingleCharacter, "1-character word at document end")
        // A newline is a run terminator — on a newline there is no run to take (taking it would merge lines).
        #expect(focusedText("a\nb", caret: 1).caretRunIsSingleCharacter == false, "on a newline")
    }

    /// The condition for `cw` to finish in 1 stroke. In a whitespace run, true is right on the **last space** — `cw` on
    /// whitespace changes up to the next word start, so that one cell is all of it there.
    @Test("The run-end check is true only when the next character ends the run")
    func detectsRunEnds() {
        let document = "foo  bar"

        #expect(focusedText(document, caret: 2).caretIsAtRunEnd, "last character of a word (fo|o)")
        #expect(focusedText(document, caret: 1).caretIsAtRunEnd == false, "middle of a word")
        #expect(focusedText(document, caret: 4).caretIsAtRunEnd, "last of 2 spaces")
        #expect(focusedText(document, caret: 3).caretIsAtRunEnd == false, "first of 2 spaces")
        #expect(focusedText(document, caret: 7).caretIsAtRunEnd, "on the last character of the document")
        #expect(focusedText(document, caret: 8).caretIsAtRunEnd == false, "document end — no character")
    }

    /// If the window does not reach a document boundary, the run may continue outside it — **a clipped run** is not proof.
    @Test("A run cut by the window edge is not proven")
    func runsClippedByTheWindowProveNothing() {
        // Both window ends are inside the document — `x` looks like 1 character in the window, but it cannot really be known.
        let clipped = FocusedText(
            selection: NSRange(location: 1_000, length: 0), characterCount: 5_000,
            window: "x y", windowRange: NSRange(location: 1_000, length: 3))

        #expect(clipped.caretRunIsSingleCharacter == false, "the left boundary was not seen")
        #expect(clipped.caretIsAtRunEnd, "the right side is proven inside the window")

        let atWindowEnd = FocusedText(
            selection: NSRange(location: 1_002, length: 0), characterCount: 5_000,
            window: "x y", windowRange: NSRange(location: 1_000, length: 3))

        #expect(atWindowEnd.caretIsAtRunEnd == false, "the right side is the window end, not the document end")
        #expect(atWindowEnd.caretRunIsSingleCharacter == false)
    }

    /// **Non-ASCII falls to the give-up side** — an emoji is 2 UTF-16 units so it does not count as a 1-character run,
    /// and adjacent CJK characters share the `other` class so the run gets longer. Better than refining wrongly.
    @Test("Non-ASCII runs do not trigger refinement")
    func nonASCIIRunsFallBack() {
        #expect(focusedText("a 👍 b", caret: 2).caretRunIsSingleCharacter == false, "emoji = 2 units")
        #expect(focusedText("a 한글 b", caret: 2).caretRunIsSingleCharacter == false, "adjacent CJK")
        #expect(focusedText("a 한 b", caret: 2).caretRunIsSingleCharacter, "a lone 1-unit CJK character")
        #expect(focusedText("한글\nx", caret: 2).runClassBeforeLineEnd == .other, "not a keyword")
    }

    /// Line boundary queries **count the same fact differently** from `isAtLine*` — if they diverged, the clamp would be 0
    /// without suppression (or the reverse), a contradiction where refinements undermine each other.
    @Test("Distance 0 and the boundary check give the same answer", arguments: focusedTextQueryFixtures)
    func distanceAndBoundaryQueriesAgree(_ fixture: FocusedTextQueryFixture) {
        if let toEnd = fixture.charactersToLineEnd {
            #expect((toEnd == 0) == fixture.isAtLineEnd, "\(fixture.name)")
        }
        if let toStart = fixture.charactersToLineStart {
            #expect((toStart == 0) == fixture.isAtLineStart, "\(fixture.name)")
        }
        if fixture.isAtDocumentEnd { #expect(fixture.isOnLastLine, "\(fixture.name)") }
    }

    /// When the window is part of the document — the real shape the reader's radius clamp produces on a long document.
    /// Shifting absolute offsets to be relative to the window is why `windowRange` is in the return type.
    @Test("With a partial window, offsets are pulled back by the window start")
    func convertsAbsoluteOffsetIntoTheWindow() {
        let text = FocusedText(
            selection: NSRange(location: 1_002, length: 0), characterCount: 5_000,
            window: "ab\ncd", windowRange: NSRange(location: 1_000, length: 5))

        #expect(text.caretOffsetInWindow == 2)
        #expect(text.isAtDocumentStart == false)
        #expect(text.isAtDocumentEnd == false)
        #expect(text.isAtLineEnd, "offset 2 in the window is the newline")
        #expect(text.isAtLineStart == false)
    }

    /// With the caret outside the window, that window cannot be used as evidence — every proof failure means "do not refine".
    @Test("A caret outside the window is unprovable")
    func caretOutsideTheWindowProvesNothing() {
        let text = FocusedText(
            selection: NSRange(location: 10, length: 0), characterCount: 5_000,
            window: "ab\ncd", windowRange: NSRange(location: 1_000, length: 5))

        #expect(text.caretOffsetInWindow == nil)
        #expect(text.isAtLineStart == false)
        #expect(text.isAtLineEnd == false)
    }

    /// If the window text length disagrees with `windowRange`, all indexing shifts — that window is discarded.
    /// (For the same reason `isAtDocumentEnd` below requires corroboration that the window reached the document end.)
    @Test("A window whose length disagrees with its own range is unprovable")
    func inconsistentWindowLengthProvesNothing() {
        let text = FocusedText(
            selection: NSRange(location: 4, length: 0), characterCount: 40,
            window: "the quick brown fox", windowRange: NSRange(location: 0, length: 19))

        #expect(text.caretOffsetInWindow == 4, "the length matches — proven up to here")
        #expect(text.isAtLineEnd == false, "no newline on the right does not mean line end")

        let mismatched = FocusedText(
            selection: NSRange(location: 4, length: 0), characterCount: 40,
            window: "the quick brown fox", windowRange: NSRange(location: 0, length: 30))

        #expect(mismatched.caretOffsetInWindow == nil)
        #expect(mismatched.isAtLineEnd == false)
    }

    /// In apps that report `AXNumberOfCharacters` inconsistently with the selection range (the Chromium and Electron family),
    /// a `>=` comparison becomes "always at document end" and swallows that app's edit keys forever.
    @Test("A caret beyond the reported document length is not at document end")
    func caretPastReportedLengthIsNotDocumentEnd() {
        let text = FocusedText(
            selection: NSRange(location: 12, length: 0), characterCount: 5,
            window: twoLines, windowRange: NSRange(location: 0, length: 5))

        #expect(text.isAtDocumentEnd == false)
    }

    /// A report where only `characterCount` lines up while the window does not reach the document end is not proof either.
    @Test("Document end requires the window to reach the document end")
    func documentEndRequiresTheWindowToReachIt() {
        let text = FocusedText(
            selection: NSRange(location: 40, length: 0), characterCount: 40,
            window: "the quick brown fox", windowRange: NSRange(location: 0, length: 19))

        #expect(text.isAtDocumentEnd == false)
    }

    /// **UTF-16 consistency** — indexing by `Character` would shift the newline position in a window containing an emoji,
    /// leading to "wrong refinement" (the unsafe direction). One emoji is 2 UTF-16 units.
    @Test("Newline positions do not shift with an emoji present")
    func indexesInUTF16Units() {
        // "👍ab\ncd" — 👍0..1, a2, b3, \n4, c5, d6. Document end is 7.
        let document = "👍ab\ncd"
        #expect(document.utf16.count == 7)
        #expect(document.count == 6, "counted in Characters it is one short — the cause of the shift")

        #expect(focusedText(document, caret: 4).isAtLineEnd, "just before the newline")
        #expect(focusedText(document, caret: 5).isAtLineStart, "just after the newline")
        #expect(focusedText(document, caret: 3).isAtLineEnd == false)
        #expect(focusedText(document, caret: 4).isAtLineStart == false)

        // Distance queries must use the same unit too — in `Character` units the clamp would be off by one stroke.
        #expect(focusedText(document, caret: 2).charactersToLineEnd == 2, "the two characters a, b")
        #expect(focusedText(document, caret: 2).charactersToLineStart == 2, "👍 is 2 units")
    }

    /// If the window does not reach the document start or end, where the line breaks cannot be proven — `nil` is the answer,
    /// and **mistaking the window end for the line end makes the clamp cut by a wrong amount** (not on the cutting-less side).
    @Test("With a window not reaching a document boundary, a line without a newline is unprovable")
    func lineDistancesNeedTheWindowToReachTheDocumentEdge() {
        // The shape of a window cut from the middle of the document — no newline inside at all.
        let text = FocusedText(
            selection: NSRange(location: 1_004, length: 0), characterCount: 5_000,
            window: "the quick brown fox", windowRange: NSRange(location: 1_000, length: 19))

        #expect(text.charactersToLineEnd == nil)
        #expect(text.charactersToLineStart == nil)
        #expect(text.linesAboveCaret == nil)
        #expect(text.isOnLastLine == false)
        #expect(text.provesNoWordStartAhead == false)
        #expect(text.isAtLineFirstNonBlank == false)

        // If the same window **has** a newline, only that direction is proven.
        let withNewline = FocusedText(
            selection: NSRange(location: 1_004, length: 0), characterCount: 5_000,
            window: "the\nquick brown fox", windowRange: NSRange(location: 1_000, length: 19))

        #expect(withNewline.charactersToLineStart == 0, "just after the newline")
        #expect(withNewline.charactersToLineEnd == nil, "the newline on the right is still unseen")
        #expect(withNewline.linesAboveCaret == nil, "the window does not reach the document start, so it cannot count")
    }

    /// The basis for telling whether `dk` is invalid as in Vim — counting only newlines in the window always comes out
    /// lower than the truth and swallows a valid `dk`, so it answers only for a window that reaches the document start.
    @Test("Lines above are counted only in a window that reaches the document start")
    func countsLinesAboveOnlyFromTheDocumentStart() {
        let document = "one\ntwo\nthree"

        #expect(focusedText(document, caret: 1).linesAboveCaret == 0, "first line")
        #expect(focusedText(document, caret: 4).linesAboveCaret == 1, "start of the second line")
        #expect(focusedText(document, caret: 8).linesAboveCaret == 2, "start of the third line")
        #expect(focusedText(document, caret: 3).linesAboveCaret == 0, "end of the first line — the newline is not behind yet")
    }

    /// The condition of edge 3 — true only if there is no "non-blank after whitespace" at all after the caret.
    /// A word start **right on** the caret is not counted: `w` goes to the next word, so that is the current word.
    @Test("Absence of a next word start is proven only by looking to the document end")
    func provesNoWordStartOnlyWithinTheLastWord() {
        let document = "foo bar baz"

        #expect(focusedText(document, caret: 9).provesNoWordStartAhead, "inside the last word (ba|z)")
        #expect(focusedText(document, caret: 8).provesNoWordStartAhead, "start of the last word (|baz)")
        #expect(focusedText(document, caret: 11).provesNoWordStartAhead, "document end")
        #expect(focusedText(document, caret: 7).provesNoWordStartAhead == false, "on a space — baz follows")
        #expect(focusedText(document, caret: 5).provesNoWordStartAhead == false, "b|ar — baz follows")

        // Trailing whitespace is not a word — inside the last word it is still true.
        #expect(focusedText("foo baz   ", caret: 6).provesNoWordStartAhead, "ba|z + trailing whitespace")
        // A newline is a word boundary too — false if the line below has a word.
        #expect(focusedText("foo baz\nqux", caret: 6).provesNoWordStartAhead == false)
    }

    /// The condition for suppressing `^`. An all-whitespace line is **false** — on that line `^` is not a no-op but a
    /// separate misbehavior that crosses to the next line, so returning true would swallow a real edit.
    @Test("The first non-blank check is true only at the one spot past the indentation")
    func detectsTheFirstNonBlankOfTheLine() {
        let document = "\t  foo\n   \nbar"

        #expect(focusedText(document, caret: 3).isAtLineFirstNonBlank, "after \\t and 2 spaces, before f")
        #expect(focusedText(document, caret: 0).isAtLineFirstNonBlank == false, "on the indentation")
        #expect(focusedText(document, caret: 4).isAtLineFirstNonBlank == false, "after f")
        #expect(focusedText(document, caret: 6).isAtLineFirstNonBlank == false, "line end — on the newline")
        #expect(focusedText(document, caret: 7).isAtLineFirstNonBlank == false, "an all-whitespace line")
        #expect(focusedText(document, caret: 10).isAtLineFirstNonBlank == false, "end of an all-whitespace line")
        #expect(focusedText(document, caret: 11).isAtLineFirstNonBlank, "last line (|bar)")
        #expect(focusedText(document, caret: 14).isAtLineFirstNonBlank == false, "document end")
    }
}

// MARK: - Derived queries based on the Visual selection (M5 PR-C1 session 2)

/// Queries that answer based on the **selection range** rather than the caret — the basis for Visual re-anchoring and wise switches.
/// The common contract is the same as above: anything unproven is `false`/`nil` (= do not refine).
struct VisualSelectionQueryTests {
    /// Document `"ab\ncd\nef"` — offsets: a0 b1 \n2 c3 d4 \n5 e6 f7, document end 8.
    private static let threeLines = "ab\ncd\nef"

    /// The condition for `vb` ×2 — the word start definition is the same narrow one as `provesNoWordStartAhead`
    /// ("non-blank after whitespace"). Punctuation boundaries cannot be proven, so they stay at ×1 (the conservative direction).
    @Test("Word start check — true only for a non-blank after whitespace")
    func caretIsAtWordStartRequiresWhitespaceBoundary() {
        let document = "foo b.ar\nbaz"

        #expect(focusedText(document, caret: 0, length: 1).caretIsAtWordStart, "document start (|foo)")
        #expect(focusedText(document, caret: 4, length: 1).caretIsAtWordStart, "after a space (|b.ar)")
        #expect(focusedText(document, caret: 9, length: 1).caretIsAtWordStart, "after a newline (|baz)")
        #expect(
            focusedText(document, caret: 1, length: 1).caretIsAtWordStart == false, "middle of a word")
        #expect(
            focusedText(document, caret: 6, length: 1).caretIsAtWordStart == false,
            "after punctuation — may differ from macOS boundaries, so not proven")
        #expect(
            focusedText(document, caret: 3, length: 1).caretIsAtWordStart == false, "the space itself")
        // A caret at the window start cannot see its left — it counts as a boundary only when the window reaches the document start.
        let truncated = FocusedText(
            selection: NSRange(location: 4, length: 1), characterCount: 12,
            window: "b.ar", windowRange: NSRange(location: 4, length: 4))
        #expect(truncated.caretIsAtWordStart == false)
    }

    /// The condition for extending `Vj` — a character (newline included) must really exist at the selection end for
    /// `Shift-↓` to actually consume a line. Keeps document-end saturation from skewing distance tracking.
    @Test("Proving a character after the selection end — document end and window end are false")
    func provesCharacterAfterSelectionEnd() {
        #expect(
            focusedText(Self.threeLines, caret: 3, length: 3).provesCharacterAfterSelectionEnd,
            "[3,6) is followed by e")
        #expect(
            focusedText(Self.threeLines, caret: 3, length: 5).provesCharacterAfterSelectionEnd
                == false, "[3,8) is the document end")
        // If the window is cut at the selection end, whether anything follows is unknown — a proof failure.
        let truncated = FocusedText(
            selection: NSRange(location: 3, length: 3), characterCount: 20,
            window: "cd\n", windowRange: NSRange(location: 3, length: 3))
        #expect(truncated.provesCharacterAfterSelectionEnd == false)
    }

    /// The condition for `Vk`/`Vj` re-anchoring — requires the collapse to land at column 0. A last line without a newline
    /// is false, which blocks a partial selection where the re-anchor drags the column up.
    @Test("Line start check at the selection end — true only when preceded by a newline")
    func selectionEndIsAtLineStart() {
        #expect(
            focusedText(Self.threeLines, caret: 3, length: 3).selectionEndIsAtLineStart,
            "[3,6) is preceded by a newline")
        #expect(
            focusedText(Self.threeLines, caret: 3, length: 2).selectionEndIsAtLineStart == false,
            "[3,5) is preceded by d")
        #expect(
            focusedText(Self.threeLines, caret: 3, length: 5).selectionEndIsAtLineStart == false,
            "[3,8) — document end without a newline")
    }

    /// The line distance for `v`→`V` — countable only when the selection fits entirely in the window.
    @Test("Newlines inside the selection — a value only when the window covers the whole selection")
    func newlinesInsideSelection() {
        #expect(focusedText(Self.threeLines, caret: 3, length: 2).newlinesInsideSelection == 0)
        #expect(focusedText(Self.threeLines, caret: 1, length: 6).newlinesInsideSelection == 2)
        let truncated = FocusedText(
            selection: NSRange(location: 1, length: 6), characterCount: 8,
            window: "cd\nef", windowRange: NSRange(location: 3, length: 5))
        #expect(truncated.newlinesInsideSelection == nil)
    }

    /// The anchor line end for `Vgg` and `v`→`V` re-anchoring — unlike `charactersToLineEnd`, it has a value **only when a
    /// newline was found** (no document-end fallback). The newline's very existence is what guarantees the landing.
    @Test("Distance to a proven newline — no document-end fallback")
    func provenNewlineDistances() {
        #expect(
            focusedText(Self.threeLines, caret: 3, length: 1).newlineDistanceAfterSelectionStart
                == 2)
        #expect(
            focusedText(Self.threeLines, caret: 6, length: 1).newlineDistanceAfterSelectionStart
                == nil, "last line — no newline")
        #expect(
            focusedText(Self.threeLines, caret: 3, length: 1).newlineDistanceAfterSelectionEnd
                == 1, "from selection end 4 to newline 5")
        #expect(
            focusedText(Self.threeLines, caret: 6, length: 2).newlineDistanceAfterSelectionEnd
                == nil)
    }

    /// The anchor line start for the backward form of `v`→`V` — the mirror of `charactersToLineStart` based on the selection **end**.
    @Test("Distance to the line start from the selection end")
    func selectionEndCharactersToLineStart() {
        #expect(
            focusedText(Self.threeLines, caret: 1, length: 4).selectionEndCharactersToLineStart
                == 2, "selection end 5 — line start 3")
        #expect(
            focusedText(Self.threeLines, caret: 0, length: 2).selectionEndCharactersToLineStart
                == 2, "the first line goes to the document start")
        #expect(
            focusedText(Self.threeLines, caret: 1, length: 5).selectionEndCharactersToLineStart
                == 0, "0 when a newline precedes the selection end — where the anchor line concept does not hold")
        let truncated = FocusedText(
            selection: NSRange(location: 1, length: 4), characterCount: 8,
            window: "d", windowRange: NSRange(location: 4, length: 1))
        #expect(truncated.selectionEndCharactersToLineStart == nil, "the window does not reach the line start")
    }
}

extension VisualSelectionQueryTests {
    /// The basis for blocking the superset in the forward form of `V`→`v` — the length of the focus line (the last line in the selection).
    @Test("Length of the selection's last line — the previous line for a V-form end, that line for document-end saturation")
    func selectionLastLineLength() {
        // [3,6) — the end is the start of the third line (preceded by a newline), so the last line is "cd" (2).
        #expect(focusedText(Self.threeLines, caret: 3, length: 3).selectionLastLineLength == 2)
        // [3,8) — the end is the document end (last line without a newline), so that line "ef" (2).
        #expect(focusedText(Self.threeLines, caret: 3, length: 5).selectionLastLineLength == 2)
        // [3,5) — the end is mid-line and not the document end: proof failure.
        #expect(focusedText(Self.threeLines, caret: 3, length: 2).selectionLastLineLength == nil)
        // An empty focus line ("ab\n\n…") has length 0 — no column really exists.
        #expect(focusedText("ab\n\ncd", caret: 0, length: 4).selectionLastLineLength == 0)
    }
}
