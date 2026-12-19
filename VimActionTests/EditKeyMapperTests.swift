//
//  EditKeyMapperTests.swift
//  VimActionTests
//

import Carbon.HIToolbox
import CoreGraphics
import Testing
import VimEngine

@testable import VimAction

// MARK: - Notation constants

// Movement without selection — used only in the prefix that sets the selection start.
private let cmdLeft = KeyStroke(kVK_LeftArrow, [.maskCommand])
private let cmdRight = KeyStroke(kVK_RightArrow, [.maskCommand])
private let up = KeyStroke(kVK_UpArrow)
private let down = KeyStroke(kVK_DownArrow)
private let optLeft = KeyStroke(kVK_LeftArrow, [.maskAlternate])
private let optRight = KeyStroke(kVK_RightArrow, [.maskAlternate])

// Selection extension — a motion stroke with Shift added.
private let selLeft = KeyStroke(kVK_LeftArrow, [.maskShift])
private let selRight = KeyStroke(kVK_RightArrow, [.maskShift])
private let selDown = KeyStroke(kVK_DownArrow, [.maskShift])
private let selOptLeft = KeyStroke(kVK_LeftArrow, [.maskShift, .maskAlternate])
private let selOptRight = KeyStroke(kVK_RightArrow, [.maskShift, .maskAlternate])
private let selCmdLeft = KeyStroke(kVK_LeftArrow, [.maskShift, .maskCommand])
private let selCmdRight = KeyStroke(kVK_RightArrow, [.maskShift, .maskCommand])
private let selCmdUp = KeyStroke(kVK_UpArrow, [.maskShift, .maskCommand])
private let selCmdDown = KeyStroke(kVK_DownArrow, [.maskShift, .maskCommand])

// A single operator stroke + yank collapse.
private let cutKey = KeyStroke(kVK_ANSI_X, [.maskCommand])
private let copyKey = KeyStroke(kVK_ANSI_C, [.maskCommand])
private let collapseLeft = KeyStroke(kVK_LeftArrow)

// MARK: - Fixtures

/// One row of the mapping contract table. **This table is the contract** — when a sequence changes, this changes first.
/// `expected == nil` means "unsupported in this family" = something the adapter skips and logs.
struct EditMappingFixture: Sendable, CustomTestStringConvertible {
    var vim: String
    var op: VimAction.Operator
    var range: VimAction.TextRange
    var expected: [KeyStroke]?

    init(
        _ vim: String, _ op: VimAction.Operator, _ range: VimAction.TextRange,
        _ expected: [KeyStroke]?
    ) {
        self.vim = vim
        self.op = op
        self.range = range
        self.expected = expected
    }

    var testDescription: String { vim }
}

/// The 3 operator rows of one charwise motion. The selection sequence is written per motion, and
/// only the operator suffix (`Cmd-X` / `Cmd-C`+`←`) is appended in common.
private func charwise(
    _ vim: String, _ motion: Motion, _ selection: [KeyStroke], change: [KeyStroke]? = nil
) -> [EditMappingFixture] {
    [
        .init("d\(vim)", .delete, .motion(motion, count: 1), selection + [cutKey]),
        .init("c\(vim)", .change, .motion(motion, count: 1), (change ?? selection) + [cutKey]),
        .init("y\(vim)", .yank, .motion(motion, count: 1), selection + [copyKey, collapseLeft]),
    ]
}

/// 24 charwise combinations — 3 operators × the 8-entry opMotion whitelist.
/// Only `cw` is special-cased into a `ce` (word end) selection.
let charwiseEditFixtures: [EditMappingFixture] =
    charwise("h", .charLeft, [selLeft])
    + charwise("l", .charRight, [selRight])
    + charwise("w", .wordForward, [selOptRight, selOptRight, selOptLeft], change: [selOptRight])
    + charwise("b", .wordBackward, [selOptLeft])
    + charwise("e", .wordEndForward, [selOptRight])
    + charwise("0", .lineStart, [selCmdLeft])
    + charwise("^", .lineFirstNonBlank, [selCmdLeft, selOptRight, selOptLeft])
    + charwise("$", .lineEnd, [selCmdRight])

/// 15 linewise combinations. delete/yank include the newline (`Shift-↓`); change keeps the line and
/// turns only the last extension into `Shift-Cmd-→`, emptying just the content.
/// Absolute motions are asymmetric: `gg` is exact because it goes down a line to take it, while `G` has no
/// newline below, so 1 empty line remains (accepted).
let linewiseEditFixtures: [EditMappingFixture] = [
    .init("dd", .delete, .line(count: 1), [cmdLeft, selDown, cutKey]),
    .init("cc", .change, .line(count: 1), [cmdLeft, selCmdRight, cutKey]),
    .init("yy", .yank, .line(count: 1), [cmdLeft, selDown, copyKey, collapseLeft]),

    .init("dj", .delete, .linewiseMotion(.lineDown, count: 1), [cmdLeft, selDown, selDown, cutKey]),
    .init("cj", .change, .linewiseMotion(.lineDown, count: 1), [cmdLeft, selDown, selCmdRight, cutKey]),
    .init(
        "yj", .yank, .linewiseMotion(.lineDown, count: 1),
        [cmdLeft, selDown, selDown, copyKey, collapseLeft]),

    .init(
        "dk", .delete, .linewiseMotion(.lineUp, count: 1),
        [cmdLeft, up, cmdLeft, selDown, selDown, cutKey]),
    .init(
        "ck", .change, .linewiseMotion(.lineUp, count: 1),
        [cmdLeft, up, cmdLeft, selDown, selCmdRight, cutKey]),
    .init(
        "yk", .yank, .linewiseMotion(.lineUp, count: 1),
        [cmdLeft, up, cmdLeft, selDown, selDown, copyKey, collapseLeft]),

    // G is the same sequence for delete and change — the empty line left over is exactly right for change.
    .init("dG", .delete, .linewiseMotion(.documentEnd, count: 1), [cmdLeft, selCmdDown, cutKey]),
    .init("cG", .change, .linewiseMotion(.documentEnd, count: 1), [cmdLeft, selCmdDown, cutKey]),
    .init(
        "yG", .yank, .linewiseMotion(.documentEnd, count: 1),
        [cmdLeft, selCmdDown, copyKey, collapseLeft]),

    .init(
        "dgg", .delete, .linewiseMotion(.documentStart, count: 1),
        [cmdLeft, down, cmdLeft, selCmdUp, cutKey]),
    .init("cgg", .change, .linewiseMotion(.documentStart, count: 1), [cmdRight, selCmdUp, cutKey]),
    .init(
        "ygg", .yank, .linewiseMotion(.documentStart, count: 1),
        [cmdLeft, down, cmdLeft, selCmdUp, copyKey, collapseLeft]),
]

/// word text object approximation — step back to the word start, then select to the word end.
let wordObjectEditFixtures: [EditMappingFixture] = [
    .init("diw", .delete, .textObject(.word(.inner)), [optRight, optLeft, selOptRight, cutKey]),
    .init("ciw", .change, .textObject(.word(.inner)), [optRight, optLeft, selOptRight, cutKey]),
    .init(
        "yiw", .yank, .textObject(.word(.inner)),
        [optRight, optLeft, selOptRight, copyKey, collapseLeft]),
]

/// Count variants — the engine folds both counts into a product, so the mapper just repeats the selection that many times.
let countEditFixtures: [EditMappingFixture] = [
    .init("3x", .delete, .motion(.charRight, count: 3), [selRight, selRight, selRight, cutKey]),
    .init(
        "d3w", .delete, .motion(.wordForward, count: 3),
        [
            selOptRight, selOptRight, selOptLeft,
            selOptRight, selOptRight, selOptLeft,
            selOptRight, selOptRight, selOptLeft,
            cutKey,
        ]),
    // The cw special case holds with a count too — all 3 times are word-end selections.
    .init(
        "c3w", .change, .motion(.wordForward, count: 3),
        [selOptRight, selOptRight, selOptRight, cutKey]),
    // 2d3w = product 6 (the engine folds it).
    .init(
        "2y3w", .yank, .motion(.wordForward, count: 6),
        Array(repeating: [selOptRight, selOptRight, selOptLeft], count: 6).flatMap { $0 }
            + [copyKey, collapseLeft]),
    .init("2dd", .delete, .line(count: 2), [cmdLeft, selDown, selDown, cutKey]),
    // 2cc empties two lines and leaves **one line** — only the last extension goes to the line end.
    .init("2cc", .change, .line(count: 2), [cmdLeft, selDown, selCmdRight, cutKey]),
    .init(
        "d2j", .delete, .linewiseMotion(.lineDown, count: 2),
        [cmdLeft, selDown, selDown, selDown, cutKey]),
    .init(
        "d2k", .delete, .linewiseMotion(.lineUp, count: 2),
        [cmdLeft, up, up, cmdLeft, selDown, selDown, selDown, cutKey]),
]

/// Unsupported — something the adapter skips and logs. **No silent swallowing** is a release-gate rule,
/// so this must be `nil`, not an "empty array".
let unsupportedEditFixtures: [EditMappingFixture] = [
    .init("daw", .delete, .textObject(.word(.around)), nil),
    .init("ci\"", .change, .textObject(.quote(.double, .inner)), nil),
    .init("ya(", .yank, .textObject(.pair(.paren, .around)), nil),
    // The engine does not emit it, but the mapper is a total function — even an unfamiliar motion in a linewise slot has an answer.
    .init("d<linewise w>", .delete, .linewiseMotion(.wordForward, count: 1), nil),
]

/// Visual selection actions — a selection is already on screen, so it is **just one operator stroke with no
/// selection sequence**, independent of the element family too (`Cmd-X`/`Cmd-C` on an existing selection is the same in a TextField).
///
/// The point is that `v_y` has no `←` — for Visual `y` the engine emits `.edit(.yank, .selection)` followed by
/// `clearSelection`, so the collapse is owned entirely by the trailing `clearSelection`.
/// If both emitted it, the caret would move one more position. Normal `yw` stays `Cmd-C`+`←`.
let selectionEditFixtures: [EditMappingFixture] = [
    .init("v_d", .delete, .selection, [cutKey]),
    .init("v_c", .change, .selection, [cutKey]),
    .init("v_y", .yank, .selection, [copyKey]),
]

let editMappingFixtures: [EditMappingFixture] =
    charwiseEditFixtures + linewiseEditFixtures + wordObjectEditFixtures + countEditFixtures
    + unsupportedEditFixtures + selectionEditFixtures

// MARK: - Refinement fixtures (accepted edges 1–5 + `^`)

/// What the read proved about the stateless sequence.
enum EditRefinementOutcome: Sendable, Equatable {
    /// Not proven — the stateless sequence must go out as is, **not a single stroke different**.
    case unchanged
    /// Invalid in Vim — the mapper returns `nil` and the adapter classifies it as `.skipped` (not unsupported).
    case invalid
    /// The reassembled **selection** sequence. The table appends the operator suffix automatically — that way
    /// all three operators are checked by one row, and a fixture with a wrong suffix cannot imitate the contract.
    case selection([KeyStroke])
}

/// One row of the refinement verdict table.
struct EditRefinementFixture: Sendable, CustomTestStringConvertible {
    var vim: String
    var op: VimAction.Operator
    var range: VimAction.TextRange
    var document: String
    var caret: Int
    var selectionLength: Int
    var outcome: EditRefinementOutcome

    init(
        _ vim: String, _ op: VimAction.Operator, _ range: VimAction.TextRange,
        document: String = refinementDocument, caret: Int, selectionLength: Int = 0,
        _ outcome: EditRefinementOutcome
    ) {
        self.vim = vim
        self.op = op
        self.range = range
        self.document = document
        self.caret = caret
        self.selectionLength = selectionLength
        self.outcome = outcome
    }

    var testDescription: String { "\(vim) @\(caret) in \(document.debugDescription)" }
}

/// The base document the verdicts stand on — `"ab\ncd"`. Offsets: a0 b1 `\n`2 c3 d4, document end is 5.
/// Line boundaries (2, 3) and document boundaries (0, 5) are at different positions, so an implementation that confuses them is caught.
let refinementDocument = "ab\ncd"

/// Operator suffix — appended to the table's `.selection`.
private func operatorSuffix(_ op: VimAction.Operator) -> [KeyStroke] {
    op == .yank ? [copyKey, collapseLeft] : [cutKey]
}

let editRefinementFixtures: [EditRefinementFixture] = [
    // MARK: Edge 1 — line boundary of forward charwise
    // At line end `Shift-→` is not zero-width but **picks up the newline**. Vim's cursor is on the last character, so
    // that character is deleted — this is the one spot where the selection direction flips.
    .init("x", .delete, .motion(.charRight, count: 1), caret: 2, .selection([selLeft])),
    // The document end is **a special case of line end** — if `x` were a no-op only on the last line, the same key would
    // behave differently by line. This overrides session 1's zero-width suppression (`x` at document end → skip).
    .init("x", .delete, .motion(.charRight, count: 1), caret: 5, .selection([selLeft])),
    .init("3x", .delete, .motion(.charRight, count: 3), caret: 5, .selection([selLeft])),
    // An empty line has no character to delete — only then is it invalid.
    .init(
        "x", .delete, .motion(.charRight, count: 1), document: "ab\n\ncd", caret: 3, .invalid),
    .init("x", .delete, .motion(.charRight, count: 1), document: "", caret: 0, .invalid),
    // Not at line end, so it only clamps — `min` is capped by the count, so it cannot get worse than today.
    .init("x", .delete, .motion(.charRight, count: 1), caret: 0, .unchanged),
    .init("x", .delete, .motion(.charRight, count: 1), caret: 1, .unchanged),
    .init("3x", .delete, .motion(.charRight, count: 3), caret: 0, .selection([selRight, selRight])),
    .init("3x", .delete, .motion(.charRight, count: 3), caret: 3, .selection([selRight, selRight])),
    .init("2x", .delete, .motion(.charRight, count: 2), caret: 0, .unchanged),

    // MARK: Mirror of edge 1 — backward charwise does not flip direction
    // Vim's `h` does not cross to the previous line, so at line start it is simply invalid (document start is the special case of that).
    .init("dh", .delete, .motion(.charLeft, count: 1), caret: 0, .invalid),
    .init("dh", .delete, .motion(.charLeft, count: 1), caret: 3, .invalid),
    .init("dh", .delete, .motion(.charLeft, count: 1), caret: 1, .unchanged),
    .init("dh", .delete, .motion(.charLeft, count: 1), caret: 5, .unchanged),
    .init("d3h", .delete, .motion(.charLeft, count: 3), caret: 1, .selection([selLeft])),
    .init("d3h", .delete, .motion(.charLeft, count: 3), caret: 4, .selection([selLeft])),

    // MARK: Edge 3 — selection flip of `dw` on the last word
    // If only the current word remains, Vim's `w` also stops at that word's end = 1 stroke of `e`. Independent of count.
    .init("dw", .delete, .motion(.wordForward, count: 1), caret: 5, .selection([selOptRight])),
    .init("yw", .yank, .motion(.wordForward, count: 1), caret: 5, .selection([selOptRight])),
    .init("d3w", .delete, .motion(.wordForward, count: 3), caret: 5, .selection([selOptRight])),
    .init(
        "dw", .delete, .motion(.wordForward, count: 1), document: "foo bar", caret: 5,
        .selection([selOptRight])),
    .init(
        "dw", .delete, .motion(.wordForward, count: 1), document: "foo bar", caret: 1, .unchanged),
    .init("dw", .delete, .motion(.wordForward, count: 1), caret: 0, .unchanged),
    // MARK: `cw` special case — Vim's cw changes only to the end of the run the cursor is on
    // A single `Shift-Opt-→` is right only when the cursor is **inside** a run. On the run's last character macOS
    // jumps to the end of the next word, while Vim changes only that one character.
    .init(
        "cw", .change, .motion(.wordForward, count: 1), document: "foo bar", caret: 2,
        .selection([selRight])),
    .init(
        "cw", .change, .motion(.wordForward, count: 1), document: "foo bar", caret: 1, .unchanged),
    // `cw` on whitespace changes up to the next word start — on the run's last space that one cell is all of it.
    .init(
        "cw", .change, .motion(.wordForward, count: 1), document: "foo bar", caret: 3,
        .selection([selRight])),
    .init(
        "cw", .change, .motion(.wordForward, count: 1), document: "foo  bar", caret: 3, .unchanged),
    // With the caret at line end, Vim's cursor is on the last character — the direction flips. The document end is the special
    // case of that, so this overrides session 1's zero-width suppression (the same logic as `x` at document end in edge 1).
    .init(
        "cw", .change, .motion(.wordForward, count: 1), document: "foo\nbar", caret: 3,
        .selection([selLeft])),
    .init("cw", .change, .motion(.wordForward, count: 1), caret: 5, .selection([selLeft])),
    // The only invalid case left is the **empty document** — there is no character to change.
    .init("cw", .change, .motion(.wordForward, count: 1), document: "", caret: 0, .invalid),
    // With a count it crosses one run, so it cannot be reduced to 1 stroke.
    .init(
        "c3w", .change, .motion(.wordForward, count: 3), document: "foo bar", caret: 2, .unchanged),
    // **Real `ce` and `de` diverge at the same spot** — Vim's `e` jumps from a word end to the next word end,
    // so the current `Shift-Opt-→` is right there. That is why whether to retarget is part of the verdict.
    .init(
        "ce", .change, .motion(.wordEndForward, count: 1), document: "foo bar", caret: 2,
        .unchanged),
    .init(
        "de", .delete, .motion(.wordEndForward, count: 1), document: "foo bar", caret: 2,
        .unchanged),

    // MARK: Zero-width suppression set up in session 1 — still valid
    .init("de", .delete, .motion(.wordEndForward, count: 1), caret: 5, .invalid),
    .init("de", .delete, .motion(.wordEndForward, count: 1), caret: 0, .unchanged),
    .init("db", .delete, .motion(.wordBackward, count: 1), caret: 0, .invalid),
    .init("db", .delete, .motion(.wordBackward, count: 1), caret: 5, .unchanged),
    .init("d$", .delete, .motion(.lineEnd, count: 1), caret: 2, .invalid),
    .init("d$", .delete, .motion(.lineEnd, count: 1), caret: 5, .invalid),
    .init("d$", .delete, .motion(.lineEnd, count: 1), caret: 1, .unchanged),
    .init("d0", .delete, .motion(.lineStart, count: 1), caret: 3, .invalid),
    .init("d0", .delete, .motion(.lineStart, count: 1), caret: 0, .invalid),
    .init("d0", .delete, .motion(.lineStart, count: 1), caret: 1, .unchanged),
    // The operator does not split the verdict — at zero width there is nothing to emit, whether `Cmd-X` or `Cmd-C`.
    .init("y$", .yank, .motion(.lineEnd, count: 1), caret: 2, .invalid),
    .init("c$", .change, .motion(.lineEnd, count: 1), caret: 2, .invalid),

    // MARK: `^` — releasing what session 1 held back
    // Invalid only when **on** the first non-blank. On an all-whitespace line `^` is not a no-op but a separate
    // misbehavior that crosses to the next line, so suppressing it there would swallow a real edit.
    .init("d^", .delete, .motion(.lineFirstNonBlank, count: 1), caret: 0, .invalid),
    .init("d^", .delete, .motion(.lineFirstNonBlank, count: 1), caret: 3, .invalid),
    .init("d^", .delete, .motion(.lineFirstNonBlank, count: 1), caret: 1, .unchanged),
    .init(
        "d^", .delete, .motion(.lineFirstNonBlank, count: 1), document: "  ab", caret: 2, .invalid),
    .init(
        "d^", .delete, .motion(.lineFirstNonBlank, count: 1), document: "  ab", caret: 0,
        .unchanged),
    .init(
        "d^", .delete, .motion(.lineFirstNonBlank, count: 1), document: "  \nx", caret: 1,
        .unchanged),

    // MARK: Edge 2 — `dk` on the first line
    // The current sequence extends downward while `↑` saturates, **deleting the line below**. In Vim the whole command is invalid.
    .init("dk", .delete, .linewiseMotion(.lineUp, count: 1), caret: 1, .invalid),
    .init("dk", .delete, .linewiseMotion(.lineUp, count: 1), caret: 3, .unchanged),
    .init("d2k", .delete, .linewiseMotion(.lineUp, count: 2), caret: 3, .invalid),
    .init(
        "d2k", .delete, .linewiseMotion(.lineUp, count: 2), document: "a\nb\nc", caret: 4,
        .unchanged),

    // MARK: Edge 4 — `dgg` on the last line
    // The leading `↓` saturates to the line end and the last line drops out of the range. "From the line end upward",
    // which `cgg` already uses, is the right answer there.
    .init(
        "dgg", .delete, .linewiseMotion(.documentStart, count: 1), caret: 3,
        .selection([cmdRight, selCmdUp])),
    .init(
        "ygg", .yank, .linewiseMotion(.documentStart, count: 1), caret: 5,
        .selection([cmdRight, selCmdUp])),
    .init("dgg", .delete, .linewiseMotion(.documentStart, count: 1), caret: 1, .unchanged),
    // `cgg` already is that sequence, so it needs no refinement — the reassembly must not be layered on twice.
    .init("cgg", .change, .linewiseMotion(.documentStart, count: 1), caret: 3, .unchanged),

    // MARK: `iw` — the run the caret is on
    // If the run is 1 character, that character is the range. The current 3 strokes **take the next word** when the caret is on whitespace.
    .init(
        "diw", .delete, .textObject(.word(.inner)), document: "foo bar", caret: 3,
        .selection([selRight])),
    .init(
        "yiw", .yank, .textObject(.word(.inner)), document: "foo bar", caret: 3,
        .selection([selRight])),
    .init(
        "diw", .delete, .textObject(.word(.inner)), document: "foo.bar", caret: 3,
        .selection([selRight])),
    // With a run of 2+ characters the strokes would scale with the offset — give up there.
    .init("diw", .delete, .textObject(.word(.inner)), document: "foo  bar", caret: 3, .unchanged),
    .init("diw", .delete, .textObject(.word(.inner)), document: "foo bar", caret: 1, .unchanged),
    // At line end Vim's cursor is on the last character — the current 3 strokes **destroy the first word of the next line**.
    .init(
        "diw", .delete, .textObject(.word(.inner)), document: "foo\nbar", caret: 3,
        .selection([selOptLeft])),
    .init("diw", .delete, .textObject(.word(.inner)), caret: 5, .selection([selOptLeft])),
    // If the preceding character is punctuation, `Shift-Opt-←` crosses into the previous word and the proof does not hold.
    .init("diw", .delete, .textObject(.word(.inner)), document: "foo.\nbar", caret: 4, .unchanged),
    .init(
        "diw", .delete, .textObject(.word(.inner)), document: "foo bar", caret: 3,
        selectionLength: 1, .unchanged),

    // MARK: Ranges that do not ask — even with a read the sequence does not diverge
    .init("dd", .delete, .line(count: 1), caret: 5, .unchanged),
    .init("dj", .delete, .linewiseMotion(.lineDown, count: 1), caret: 5, .unchanged),
    .init("dG", .delete, .linewiseMotion(.documentEnd, count: 1), caret: 5, .unchanged),
    .init("v_d", .delete, .selection, caret: 5, .unchanged),

    // With a live selection, where our selection would start cannot be known — unprovable.
    .init(
        "x", .delete, .motion(.charRight, count: 1), caret: 4, selectionLength: 1, .unchanged),
    .init(
        "dgg", .delete, .linewiseMotion(.documentStart, count: 1), caret: 3, selectionLength: 2,
        .unchanged),
]

// MARK: - Tests

struct EditKeyMapperTests {
    @Test("Mapping table golden — edits become keystrokes per the contract", arguments: editMappingFixtures)
    func mapsEditAsContracted(_ fixture: EditMappingFixture) {
        let actual = EditKeyMapper.keyStrokes(for: fixture.op, range: fixture.range, family: .textArea)
        #expect(actual == fixture.expected, "\(fixture.vim)")
    }

    /// **Pins the decision not to build TextField-only sequences across the whole table**.
    /// In single-line fields the TextArea sequence converges naturally (`Shift-↓` in an address bar selects to
    /// the end), and a dedicated branch would, on a misreported role, worsen `dd` in a multi-line search box
    /// from a 1-line delete into a delete-all — the failure directions are asymmetric.
    @Test("TextField emits the same sequence as TextArea", arguments: editMappingFixtures)
    func textFieldConvergesOnTextArea(_ fixture: EditMappingFixture) {
        let asField = EditKeyMapper.keyStrokes(
            for: fixture.op, range: fixture.range, family: .textField)
        #expect(asField == fixture.expected, "\(fixture.vim)")
    }

    /// Non-text is filtered out by the adapter gate first, so this is never reached in practice, but the mapper's
    /// block must stay alive so that a change moving the gate into the mapper does not emit `Cmd-X` on a Finder
    /// selection. **The structure that had `.selection` before the family branch was exactly that trap.**
    @Test("Everything is unsupported for non-text", arguments: editMappingFixtures)
    func nonTextIsAlwaysUnsupported(_ fixture: EditMappingFixture) {
        let asNonText = EditKeyMapper.keyStrokes(
            for: fixture.op, range: fixture.range, family: .nonText)
        #expect(asNonText == nil, "\(fixture.vim)")
    }

    /// Supported ranges must map to an executable form — an empty array means "silently do nothing",
    /// which cannot be told from unsupported (`nil` → skip + log).
    @Test("Supported ranges do not map to an empty sequence", arguments: editMappingFixtures)
    func supportedRangesNeverMapToEmpty(_ fixture: EditMappingFixture) {
        guard let expected = fixture.expected else { return }
        #expect(!expected.isEmpty)
    }

    /// Every edit ends with selection followed by a single operator stroke — only yank is followed by a collapse.
    /// If the suffix is off, it either selects and does nothing, or leaves the selection to pollute the next input.
    ///
    /// Only `.selection` yank has no collapse — the `clearSelection` the engine emits next owns it, so emitting
    /// it here too would move the caret one more position. **This branch is the line of defense against that trap.**
    @Test("The sequence ends with the operator key", arguments: editMappingFixtures)
    func sequenceEndsWithOperatorKey(_ fixture: EditMappingFixture) {
        guard let expected = fixture.expected else { return }
        switch fixture.op {
        case .delete, .change:
            #expect(expected.last == cutKey, "\(fixture.vim)")
        case .yank where fixture.range == .selection:
            #expect(expected == [copyKey], "\(fixture.vim)")
        case .yank:
            #expect(expected.suffix(2) == [copyKey, collapseLeft], "\(fixture.vim)")
        }
    }

    /// Every stroke in the selection part carries Shift — if even one stroke drops Shift, the selection collapses
    /// right there and only the caret moves, so the following `Cmd-X` cuts the wrong range.
    /// (The only strokes allowed without Shift are the prefix that sets the selection start and the yank collapse.)
    @Test("Every charwise selection stroke carries Shift", arguments: charwiseEditFixtures)
    func charwiseSelectionAlwaysCarriesShift(_ fixture: EditMappingFixture) {
        guard let expected = fixture.expected else { return }
        let selection = fixture.op == .yank ? expected.dropLast(2) : expected.dropLast()
        #expect(selection.allSatisfy { $0.flags.contains(.maskShift) }, "\(fixture.vim)")
    }
}

/// The contract of the side that **consumes** the read around the caret — the sequence diverges only as far as the read proved.
struct EditRefinementTests {
    /// Refinement golden. The point is to **compare `.unchanged` directly with the stateless sequence** —
    /// rewriting the expected strokes by hand would let the two tables silently drift apart when the stateless side changes.
    @Test("Refinement golden — the sequence diverges only where the read proved it", arguments: editRefinementFixtures)
    func refinesAsContracted(_ fixture: EditRefinementFixture) {
        let text = focusedText(
            fixture.document, caret: fixture.caret, length: fixture.selectionLength)
        let stateless = EditKeyMapper.keyStrokes(
            for: fixture.op, range: fixture.range, family: .textArea)
        let actual = EditKeyMapper.keyStrokes(
            for: fixture.op, range: fixture.range, family: .textArea, text: text)

        switch fixture.outcome {
        case .unchanged:
            #expect(actual == stateless, "\(fixture.testDescription)")
        case .invalid:
            #expect(actual == nil, "\(fixture.testDescription)")
            #expect(stateless != nil, "must be vocabulary supported statelessly — otherwise it mixes with unsupported")
        case .selection(let selection):
            #expect(actual == selection + operatorSuffix(fixture.op), "\(fixture.testDescription)")
            #expect(actual != stateless, "a reassembly equal to the stateless sequence means the table is stale")
        }
    }

    /// Refinement results must also be executable — an empty array means "silently do nothing",
    /// which cannot be told from invalid (`nil` → `.skipped`).
    @Test("Refinement never emits an empty sequence", arguments: editRefinementFixtures)
    func refinementNeverMapsToEmpty(_ fixture: EditRefinementFixture) {
        let text = focusedText(
            fixture.document, caret: fixture.caret, length: fixture.selectionLength)
        guard
            let actual = EditKeyMapper.keyStrokes(
                for: fixture.op, range: fixture.range, family: .textArea, text: text)
        else { return }

        #expect(!actual.isEmpty, "\(fixture.testDescription)")
    }

    /// **Keeps the range table from splitting in two.** The adapter decides whether to read from `consultsFocusedText`
    /// alone, so a refinement that fires in a range that does not ask would sit in the code forever dead — and
    /// conversely, a refinement silently disappearing is caught here too.
    @Test("Ranges that do not ask never diverge at any caret", arguments: editMappingFixtures)
    func refinementOnlyHappensWhereTheReadIsConsulted(_ fixture: EditMappingFixture) {
        guard !EditKeyMapper.consultsFocusedText(fixture.range) else { return }

        for caret in 0...refinementDocument.utf16.count {
            let text = focusedText(refinementDocument, caret: caret)
            #expect(
                EditKeyMapper.keyStrokes(
                    for: fixture.op, range: fixture.range, family: .textArea, text: text)
                    == fixture.expected, "\(fixture.vim) @\(caret)")
        }
    }

    /// The ranges that ask are all of `.motion` + `dk`, `dgg`, `iw` only. **Widening them adds AX round trips**
    /// (measured on Notion at ~7ms each) — `.line` (`dd`) and `dj` are left out because this read does not resolve
    /// soft-wrapped logical lines, so there is no reason to ask.
    @Test("Only the ranges listed in the table ask for a read", arguments: editMappingFixtures)
    func onlyTabulatedRangesConsultTheRead(_ fixture: EditMappingFixture) {
        let expected: Bool
        switch fixture.range {
        case .motion, .linewiseMotion(.lineUp, _), .linewiseMotion(.documentStart, _),
            .textObject(.word(.inner)):
            expected = true
        default:
            expected = false
        }

        #expect(EditKeyMapper.consultsFocusedText(fixture.range) == expected, "\(fixture.vim)")
    }
}
