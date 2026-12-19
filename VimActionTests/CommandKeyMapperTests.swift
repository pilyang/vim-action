//
//  CommandKeyMapperTests.swift
//  VimActionTests
//

import Carbon.HIToolbox
import CoreGraphics
import Testing
import VimActionConfig
import VimEngine

@testable import VimAction

// MARK: - Notation constants

// Positioning prefixes — all reused from the motion mapping.
private let right = KeyStroke(kVK_RightArrow)
private let up = KeyStroke(kVK_UpArrow)
private let down = KeyStroke(kVK_DownArrow)
private let cmdLeft = KeyStroke(kVK_LeftArrow, [.maskCommand])
private let cmdRight = KeyStroke(kVK_RightArrow, [.maskCommand])

// Command keys — the end of a sequence (except `O`, which ends with `↑`, and scrolling, which ends
// with no command key at all).
private let ret = KeyStroke(kVK_Return)
private let pasteKey = KeyStroke(kVK_ANSI_V, [.maskCommand])
private let undoKey = KeyStroke(kVK_ANSI_Z, [.maskCommand])
private let redoKey = KeyStroke(kVK_ANSI_Z, [.maskShift, .maskCommand])

/// The set of command keys — the "one command-key stroke per sequence" invariant (paste and scroll
/// excepted) counts this set.
private let commandKeys: Set<CGKeyCode> = [ret.keyCode, pasteKey.keyCode, undoKey.keyCode]

// MARK: - Fixtures

/// One row of the mapping contract table. **This table is the contract.**
/// `expected == nil` means unsupported = what the adapter skips and logs.
///
/// paste has a different entry point and carries `wise` and `count`; the rest use only `action` —
/// **merging both entry points' rows into one array is the point**. Kept apart, the paste rows
/// would quietly slip past the shared invariant tests.
struct CommandMappingFixture: Sendable, CustomTestStringConvertible {
    var vim: String
    var action: VimAction
    var wise: PasteWise?
    /// Scroll refinement input — `nil` is the stateless (code constant) path. Ignored for non-scroll actions.
    var viewportLines: Int?
    var expected: [KeyStroke]?

    init(
        _ vim: String, _ action: VimAction, wise: PasteWise? = nil, viewportLines: Int? = nil,
        _ expected: [KeyStroke]?
    ) {
        self.vim = vim
        self.action = action
        self.wise = wise
        self.viewportLines = viewportLines
        self.expected = expected
    }

    var testDescription: String { vim }

    /// The fixture even knows which entry point to pick — so the test bodies carry no branching.
    ///
    /// paste comes split into **atomic groups** for the execution abort latch, but is flattened here
    /// for comparison — the golden pins "which keys go out in which order"; the group boundaries are
    /// checked separately by `pasteSplitsIntoAbortableGroups` below. Thanks to this split, every
    /// existing golden confirms that grouping did not change the mapping.
    var actual: [KeyStroke]? { actual(family: .textArea) }

    func actual(family: ElementFamily) -> [KeyStroke]? {
        guard case .paste(let before, let count) = action, let wise else {
            return CommandKeyMapper.keyStrokes(
                for: action, family: family, viewportLines: viewportLines)
        }
        return CommandKeyMapper.pasteStrokeGroups(
            before: before, count: count, wise: wise, family: family)?.flatMap { $0 }
    }
}

/// `o`/`O` — the engine has already transitioned to Insert, so there is nothing to append.
///
/// The key point is that `O` is not `↑, Cmd-→, Return` — that order **quietly degrades into `o` on
/// the first line, where `↑` is a no-op**.
let openLineFixtures: [CommandMappingFixture] = [
    .init("o", .openLine(above: false), [cmdRight, ret]),
    .init("O", .openLine(above: true), [cmdLeft, ret, up]),
]

/// `u`/`Ctrl-r` — delegation to native undo. The conclusion of the stage 0 measurement is that the
/// sequence design has no undo-splitting constraint (`20260726_undo-unit-cmdz-policy.md`).
let undoRedoFixtures: [CommandMappingFixture] = [
    .init("u", .undo, [undoKey]),
    .init("Ctrl-r", .redo, [redoKey]),
]

/// The 4 scroll combinations — arrow repetition. The **only vocabulary in this mapper not delegated
/// to a native command**, because macOS has no primitive that "moves the caret by one viewport".
/// PageUp/PageDown only move the view and snap back on the next motion (measured). Vim's
/// `Ctrl-d`/`Ctrl-f` are cursor moves too (`20260730_scroll-arrow-repetition.md`).
let scrollFixtures: [CommandMappingFixture] = [
    .init("Ctrl-d", .scroll(.halfPage, forward: true), Array(repeating: down, count: 15)),
    .init("Ctrl-u", .scroll(.halfPage, forward: false), Array(repeating: up, count: 15)),
    .init("Ctrl-f", .scroll(.fullPage, forward: true), Array(repeating: down, count: 30)),
    .init("Ctrl-b", .scroll(.fullPage, forward: false), Array(repeating: up, count: 30)),
]

/// Viewport refinement golden (M5 PR-C2 ②) — the read **displayed line count** replaces only the code
/// constant. The formula is Vim's: half = viewport/2, full = viewport − 2 (2 lines of context overlap).
/// Two bounds are the contract — a floor of 1 (at a 1–2 line viewport `full = n − 2` drops to 0 or below
/// and `Array(repeating:count:)` traps) and a ceiling of 200 (aligned with the parser's `scrollLineRange`
/// ceiling — guards against misreads and runaway huge windows).
let refinedScrollFixtures: [CommandMappingFixture] = [
    .init(
        "Ctrl-d (viewport 40)", .scroll(.halfPage, forward: true), viewportLines: 40,
        Array(repeating: down, count: 20)),
    .init(
        "Ctrl-u (viewport 40)", .scroll(.halfPage, forward: false), viewportLines: 40,
        Array(repeating: up, count: 20)),
    .init(
        "Ctrl-f (viewport 40)", .scroll(.fullPage, forward: true), viewportLines: 40,
        Array(repeating: down, count: 38)),
    .init(
        "Ctrl-b (viewport 40)", .scroll(.fullPage, forward: false), viewportLines: 40,
        Array(repeating: up, count: 38)),
    .init(
        "Ctrl-d (viewport 41 — half rounds down)", .scroll(.halfPage, forward: true), viewportLines: 41,
        Array(repeating: down, count: 20)),
    .init("Ctrl-d (viewport 1 — floor)", .scroll(.halfPage, forward: true), viewportLines: 1, [down]),
    .init("Ctrl-f (viewport 1 — floor)", .scroll(.fullPage, forward: true), viewportLines: 1, [down]),
    .init(
        "Ctrl-d (viewport 500 — ceiling)", .scroll(.halfPage, forward: true), viewportLines: 500,
        Array(repeating: down, count: 200)),
    .init(
        "Ctrl-f (viewport 500 — ceiling)", .scroll(.fullPage, forward: true), viewportLines: 500,
        Array(repeating: down, count: 200)),
]

/// The 8 paste combinations — 2 wise kinds × 2 before kinds × count variants.
///
/// The positioning prefix comes **only once** and only `Cmd-V` repeats. The trailing `Cmd-←` of linewise
/// `p` is an idempotent corrector — a no-op on inner lines; on the last line it corrects the `→`
/// saturation, degrading "append + newline" into "paste one line above" instead.
let pasteFixtures: [CommandMappingFixture] = [
    .init("p (charwise)", .paste(before: false, count: 1), wise: .charwise, [right, pasteKey]),
    .init("P (charwise)", .paste(before: true, count: 1), wise: .charwise, [pasteKey]),
    .init(
        "p (linewise)", .paste(before: false, count: 1), wise: .linewise,
        [cmdRight, right, cmdLeft, pasteKey]),
    .init("P (linewise)", .paste(before: true, count: 1), wise: .linewise, [cmdLeft, pasteKey]),

    .init(
        "3p (charwise)", .paste(before: false, count: 3), wise: .charwise,
        [right, pasteKey, pasteKey, pasteKey]),
    .init(
        "3P (charwise)", .paste(before: true, count: 3), wise: .charwise,
        [pasteKey, pasteKey, pasteKey]),
    .init(
        "3p (linewise)", .paste(before: false, count: 3), wise: .linewise,
        [cmdRight, right, cmdLeft, pasteKey, pasteKey, pasteKey]),
    .init(
        "3P (linewise)", .paste(before: true, count: 3), wise: .linewise,
        [cmdLeft, pasteKey, pasteKey, pasteKey]),
]

/// Outside this mapper's vocabulary — checks that the `default:` catch-all is alive. If an action owned
/// by one of the other three mappers leaked in here, the same action would produce two sequences.
let outOfVocabularyFixtures: [CommandMappingFixture] = [
    .init("h", .move(.charLeft), nil),
    .init("v", .beginSelection(linewise: false), nil),
    .init("dd", .edit(.delete, .line(count: 1)), nil),
    .init("Esc (Visual)", .clearSelection, nil),
    // The engine never emits it, but the mapper is a total function.
    .init("p (count 0)", .paste(before: false, count: 0), wise: .charwise, nil),
]

let commandMappingFixtures: [CommandMappingFixture] =
    openLineFixtures + undoRedoFixtures + scrollFixtures + refinedScrollFixtures + pasteFixtures
    + outOfVocabularyFixtures

/// The full vocabulary this mapper must cover. If the golden misses even one, that action is quietly
/// skipped even after wiring.
let commandVocabulary: [VimAction] = [
    .openLine(above: false), .openLine(above: true),
    .undo, .redo,
    .scroll(.halfPage, forward: true), .scroll(.halfPage, forward: false),
    .scroll(.fullPage, forward: true), .scroll(.fullPage, forward: false),
]

// MARK: - wise heuristic fixtures

struct PasteWiseFixture: Sendable, CustomTestStringConvertible {
    var label: String
    var text: String?
    var expected: PasteWise?

    init(_ label: String, _ text: String?, _ expected: PasteWise?) {
        self.label = label
        self.text = text
        self.expected = expected
    }

    var testDescription: String { label }
}

/// Trailing-newline heuristic. Consistency with our own edits is why this table exists — `dd` and
/// `yy` grab through the newline with `Shift-↓` and classify as linewise; `cc` uses `Shift-Cmd-→`,
/// has no newline and becomes charwise (`20260806_paste-wise-resolution.md`).
let pasteWiseFixtures: [PasteWiseFixture] = [
    .init("no text (non-text clipboard)", nil, nil),
    .init("empty string", "", nil),
    .init("one word (dw result)", "word", .charwise),
    .init("one newline (dd result)", "line\n", .linewise),
    .init("newline only", "\n", .linewise),
    .init("CRLF", "line\r\n", .linewise),
    .init("CR only", "line\r", .linewise),
    .init("multiple lines, no trailing newline (cG result)", "a\nb", .charwise),
    .init("multiple lines, trailing newline (2yy result)", "a\nb\n", .linewise),
    .init("trailing space", "word ", .charwise),
]

// MARK: - Tests

struct CommandKeyMapperTests {
    @Test("Mapping table golden — the command vocabulary becomes keystrokes as contracted", arguments: commandMappingFixtures)
    func mapsCommandsAsContracted(_ fixture: CommandMappingFixture) {
        #expect(fixture.actual == fixture.expected, "\(fixture.vim)")
    }

    /// The contract that `o`/`O` is **the only place where the family actually changes the sequence**. In a
    /// single-line field `Return` usually submits instead of making a line, and cannot be undone.
    @Test("In a TextField only o and O are unsupported; the rest are unchanged", arguments: commandMappingFixtures)
    func textFieldFiltersOnlyOpenLine(_ fixture: CommandMappingFixture) {
        let asField = fixture.actual(family: .textField)
        if case .openLine = fixture.action {
            #expect(asField == nil, "\(fixture.vim)")
        } else {
            #expect(asField == fixture.expected, "\(fixture.vim)")
        }
    }

    /// Invariant shared by all four mappers — an empty array means "quietly do nothing" and cannot be
    /// told apart from unsupported (`nil` → skip + log). No silent swallowing is a release-gate rule.
    @Test("Supported actions never map to an empty sequence", arguments: commandMappingFixtures)
    func supportedActionsNeverMapToEmpty(_ fixture: CommandMappingFixture) {
        guard let expected = fixture.expected else { return }
        #expect(!expected.isEmpty, "\(fixture.vim)")
    }

    /// Whether the golden covers this mapper's vocabulary completely. paste has separate count and wise
    /// axes and is covered by its own fixtures.
    @Test("The golden covers all 8 command vocabulary entries")
    func goldenCoversVocabulary() {
        let covered = (openLineFixtures + undoRedoFixtures + scrollFixtures).map(\.action)
        #expect(Set(covered) == Set(commandVocabulary))
        #expect(covered.count == commandVocabulary.count, "no duplicate rows")
    }

    /// **Arrow strokes must not carry Shift** — the prefix positions, it does not select, and a leaked
    /// Shift makes the following `Cmd-V` **overwrite** that selection. Counting only arrows is because
    /// `Shift-Cmd-Z` legitimately carries Shift.
    @Test("Prefix arrows carry no Shift", arguments: commandMappingFixtures)
    func positioningArrowsCarryNoShift(_ fixture: CommandMappingFixture) {
        guard let expected = fixture.expected else { return }
        let arrows: Set<CGKeyCode> = [
            CGKeyCode(kVK_LeftArrow), CGKeyCode(kVK_RightArrow),
            CGKeyCode(kVK_UpArrow), CGKeyCode(kVK_DownArrow),
        ]
        #expect(
            expected.allSatisfy { !arrows.contains($0.keyCode) || !$0.flags.contains(.maskShift) },
            "\(fixture.vim)")
    }

    /// One command-key stroke per sequence — a prefix mixing in command keys makes positioning
    /// cause side effects. Two exceptions: paste has `Cmd-V` count times as a **contiguous run** (a
    /// move in between sends the second paste somewhere wrong), and scroll is arrows only, so
    /// **zero** command-key strokes.
    @Test("One command-key stroke; paste alone is a contiguous run × count; scroll has zero", arguments: commandMappingFixtures)
    func commandKeyAppearsOnce(_ fixture: CommandMappingFixture) {
        guard let expected = fixture.expected else { return }
        if case .scroll = fixture.action {
            #expect(expected.allSatisfy { !commandKeys.contains($0.keyCode) }, "\(fixture.vim)")
            return
        }
        guard case .paste(_, let count) = fixture.action else {
            #expect(expected.filter { commandKeys.contains($0.keyCode) }.count == 1, "\(fixture.vim)")
            return
        }
        #expect(expected.filter { $0 == pasteKey }.count == count, "\(fixture.vim)")
        #expect(expected.suffix(count).allSatisfy { $0 == pasteKey }, "\(fixture.vim) — contiguous run")
    }

    /// `O` ends with `↑`, not a command key — it has to move up to the empty line newly created after
    /// the newline. This is why "a sequence ends with a command key" must not be an invariant.
    @Test("O ends with ↑")
    func openAboveEndsWithMoveUp() {
        let strokes = CommandKeyMapper.keyStrokes(for: .openLine(above: true), family: .textArea)
        #expect(strokes?.last == up)
        #expect(strokes?.contains(ret) == true)
    }

    /// Scroll repeats **a single kind of arrow** — another key mixed in would push the caret sideways or
    /// make an edit. "full is exactly twice half" is an invariant **only on the constant (fallback) path** —
    /// the viewport path's formula is pinned by `viewportFormulae` below.
    @Test("Scroll repeats a single arrow and on the constant path full is twice half")
    func scrollRepeatsSingleArrow() {
        for (forward, arrow) in [(true, down), (false, up)] {
            let half = CommandKeyMapper.keyStrokes(
                for: .scroll(.halfPage, forward: forward), family: .textArea)
            let full = CommandKeyMapper.keyStrokes(
                for: .scroll(.fullPage, forward: forward), family: .textArea)
            #expect(half?.allSatisfy { $0 == arrow } == true, "forward: \(forward)")
            #expect(full?.allSatisfy { $0 == arrow } == true, "forward: \(forward)")
            #expect(full?.count == (half?.count ?? 0) * 2, "forward: \(forward)")
        }
    }

    /// The viewport path's formula — half = viewport/2 (rounded down), full = viewport − 2 (Vim's 2
    /// lines of context overlap). full **not** being twice half is the intended difference from the
    /// constant path.
    @Test("Viewport formula — half rounds down, full is viewport − 2")
    func viewportFormulae() {
        for (viewport, half, full) in [(40, 20, 38), (41, 20, 39), (3, 1, 1), (2, 1, 1)] {
            #expect(
                CommandKeyMapper.keyStrokes(
                    for: .scroll(.halfPage, forward: true), family: .textArea,
                    viewportLines: viewport)?.count == half, "viewport \(viewport)")
            #expect(
                CommandKeyMapper.keyStrokes(
                    for: .scroll(.fullPage, forward: true), family: .textArea,
                    viewportLines: viewport)?.count == full, "viewport \(viewport)")
        }
    }

    /// Only paste has **several atomic groups** — the only action whose count multiplies inside one
    /// action (`1000p` = 1,000 `Cmd-V` strokes), so the mapper itself opens gaps for the execution
    /// abort latch.
    ///
    /// The only unsplittable part is `prefix + first Cmd-V`: if only the prefix is posted and it stops,
    /// the caret just moves without a paste — a silent malfunction. Each following `Cmd-V` is
    /// independent, so stopping anywhere ends as "pasted fewer times".
    @Test("paste splits into [prefix + first Cmd-V] + single Cmd-V groups")
    func pasteSplitsIntoAbortableGroups() {
        let groups = CommandKeyMapper.pasteStrokeGroups(
            before: false, count: 3, wise: .linewise, family: .textArea)

        #expect(groups?.count == 3)
        #expect(groups?.first == [cmdRight, right, cmdLeft, pasteKey], "the prefix travels with the first paste")
        #expect(groups?.dropFirst().allSatisfy { $0 == [pasteKey] } == true)
    }

    /// count 1 is one group too — with no single repeats, `count - 1` never leaks out as a negative count.
    @Test("A count-1 paste is a single group")
    func singlePasteIsOneGroup() {
        let groups = CommandKeyMapper.pasteStrokeGroups(
            before: true, count: 1, wise: .charwise, family: .textArea)

        #expect(groups == [[pasteKey]])
    }

    @Test("wise heuristic — a trailing newline decides linewise", arguments: pasteWiseFixtures)
    func classifiesPasteWise(_ fixture: PasteWiseFixture) {
        #expect(PasteWise(clipboardText: fixture.text) == fixture.expected, "\(fixture.label)")
    }

    /// The contract that **the hybrid swaps out only the prefix** — the keyboard sequence must be
    /// exactly `prefix + delegated part`. If they diverge, the `new_line` override and the family
    /// gate apply to only one side.
    @Test("openLine's keyboard sequence is prefix + delegated part", arguments: [false, true])
    func openLineSplitsIntoPrefixAndDelegated(_ above: Bool) {
        let full = CommandKeyMapper.keyStrokes(for: .openLine(above: above), family: .textArea)
        let delegated = CommandKeyMapper.openLineDelegatedStrokes(above: above, family: .textArea)

        #expect(delegated?.isEmpty == false)
        #expect(full?.suffix(delegated?.count ?? 0) == delegated?[...])
        // What remains in front is the positioning prefix — the hybrid replaces only this spot with
        // an AX caret write.
        #expect(full?.count == (delegated?.count ?? 0) + 1)
    }

    /// The paste side of the same contract — only the first group carries the prefix; the other
    /// groups equal the delegated part.
    @Test("paste's keyboard groups are prefix + delegated part")
    func pasteSplitsIntoPrefixAndDelegated() {
        let full = CommandKeyMapper.pasteStrokeGroups(
            before: false, count: 3, wise: .linewise, family: .textArea)
        let delegated = CommandKeyMapper.pasteDelegatedGroups(
            count: 3, appendsLine: false, family: .textArea)

        #expect(delegated == [[pasteKey], [pasteKey], [pasteKey]])
        #expect(full?.first?.suffix(1) == [pasteKey])
        #expect(full?.dropFirst().map { $0 } == delegated?.dropFirst().map { $0 })
    }

    /// `.appendingLine` (linewise `p` on the last line) puts a newline only on the first group —
    /// the following `Cmd-V`s continue from the end of the pasted content (after the newline), so
    /// there is no reason to make a newline again.
    @Test("appendingLine puts Return only on the first group")
    func appendingLinePrependsReturnOnce() {
        let groups = CommandKeyMapper.pasteDelegatedGroups(
            count: 2, appendsLine: true, family: .textArea)

        #expect(groups == [[KeyStroke(kVK_Return), pasteKey], [pasteKey]])
    }

    /// A single-line field is always "the last line without a terminator", so this path always fires there,
    /// and `Return` there usually submits — the same axis as the `o`/`O` gate.
    @Test("In a textField appendingLine is nil and a plain paste is unchanged")
    func appendingLineIsGatedInTextField() {
        #expect(
            CommandKeyMapper.pasteDelegatedGroups(
                count: 1, appendsLine: true, family: .textField) == nil)
        #expect(
            CommandKeyMapper.pasteDelegatedGroups(
                count: 1, appendsLine: false, family: .textField) == [[pasteKey]])
    }

    /// **`open_line` disable blocks the synthesized newline too.** The `nil` of `newLineStrokes` lumps
    /// "no override" and "disable" together, so failing open to the default `Return` would make a single
    /// `p` send a message for a user who chose disable in an app where `Return` sends. `o`/`O` are caught
    /// first by the adapter's `actions:` gate, but `.paste` does not go through that gate.
    @Test("With open_line disabled, appendingLine is nil too")
    func appendingLineIsGatedByOpenLineDisable() {
        let profile = ResolvedProfile(AppProfile(actions: [.openLine: .disabled]))

        #expect(
            CommandKeyMapper.pasteDelegatedGroups(
                count: 1, appendsLine: true, family: .textArea, profile: profile) == nil)
        // A paste that makes no newline is unchanged — the gate's axis is "does it make a line".
        #expect(
            CommandKeyMapper.pasteDelegatedGroups(
                count: 1, appendsLine: false, family: .textArea, profile: profile) == [[pasteKey]])
        // `o`/`O` go through the same gate (even if the adapter filters first, the mapper does not
        // fail open).
        #expect(
            CommandKeyMapper.openLineDelegatedStrokes(
                above: false, family: .textArea, profile: profile) == nil)
    }
}
