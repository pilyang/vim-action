//
//  VisualKeyMapperTests.swift
//  VimActionTests
//

import Carbon.HIToolbox
import CoreGraphics
import Testing
import VimEngine

@testable import VimAction

// MARK: - Notation constants

private let left = KeyStroke(kVK_LeftArrow)
private let right = KeyStroke(kVK_RightArrow)
private let cmdLeft = KeyStroke(kVK_LeftArrow, [.maskCommand])

private let selLeft = KeyStroke(kVK_LeftArrow, [.maskShift])
private let selRight = KeyStroke(kVK_RightArrow, [.maskShift])
private let selUp = KeyStroke(kVK_UpArrow, [.maskShift])
private let selDown = KeyStroke(kVK_DownArrow, [.maskShift])
private let selOptLeft = KeyStroke(kVK_LeftArrow, [.maskShift, .maskAlternate])
private let selOptRight = KeyStroke(kVK_RightArrow, [.maskShift, .maskAlternate])
private let selCmdLeft = KeyStroke(kVK_LeftArrow, [.maskShift, .maskCommand])
private let selCmdRight = KeyStroke(kVK_RightArrow, [.maskShift, .maskCommand])
private let selCmdUp = KeyStroke(kVK_UpArrow, [.maskShift, .maskCommand])
private let selCmdDown = KeyStroke(kVK_DownArrow, [.maskShift, .maskCommand])

// MARK: - Fixtures

struct VisualMappingFixture: Sendable, CustomTestStringConvertible {
    var vim: String
    var action: VimAction
    /// `nil` means **unsupported** (skip + log). This mapper never produces an empty array.
    var expected: [KeyStroke]?

    init(_ vim: String, _ action: VimAction, _ expected: [KeyStroke]?) {
        self.vim = vim
        self.action = action
        self.expected = expected
    }

    var testDescription: String { vim }
}

/// Session entry, switch and exit. **This table is the contract.**
///
/// The point is that `v` is not a no-post but one `Shift-→` stroke — Vim's charwise Visual is inclusive, so
/// the cursor character is already selected on entry; with no post, `vd` and `vy` become no-ops, and on exit
/// `←` finds no selection to collapse and lets the caret drift (the rationale is in the `VisualKeyMapper.enterCharwise` comment).
///
/// `V`→`v` being `nil` is also intended — line rounding destroys the original endpoint, so there is no inverse.
/// Leaving it as a no-post (`[]`) would claim "handled" while the screen stays rounded
/// (`20260805_keyboard-visual-anchor-reanchor-stateless-fallback.md`).
let visualSessionFixtures: [VisualMappingFixture] = [
    .init("v", .beginSelection(linewise: false), [selRight]),
    .init("V", .beginSelection(linewise: true), [cmdLeft, selDown]),
    .init("v→V", .switchSelectionWise(linewise: true), [selDown, selCmdLeft]),
    .init("V→v", .switchSelectionWise(linewise: false), nil),
    .init("Esc", .clearSelection, [left]),
]

/// The 12 selection extensions — nothing more than motion mapping with Shift added (the adapter does not know the wise).
/// The engine expands counts into repeated actions, so the mapping produces only one repetition.
///
/// The 3-stroke combinations of `w` and `^` put Shift on **all three strokes** — the anchor stays fixed
/// and only the endpoint moves, so the intermediate positions are never observed.
let visualExtendFixtures: [VisualMappingFixture] = [
    .init("h", .extendSelection(.charLeft), [selLeft]),
    .init("l", .extendSelection(.charRight), [selRight]),
    .init("k", .extendSelection(.lineUp), [selUp]),
    .init("j", .extendSelection(.lineDown), [selDown]),
    .init("w", .extendSelection(.wordForward), [selOptRight, selOptRight, selOptLeft]),
    .init("b", .extendSelection(.wordBackward), [selOptLeft]),
    .init("e", .extendSelection(.wordEndForward), [selOptRight]),
    .init("0", .extendSelection(.lineStart), [selCmdLeft]),
    .init("^", .extendSelection(.lineFirstNonBlank), [selCmdLeft, selOptRight, selOptLeft]),
    .init("$", .extendSelection(.lineEnd), [selCmdRight]),
    .init("gg", .extendSelection(.documentStart), [selCmdUp]),
    .init("G", .extendSelection(.documentEnd), [selCmdDown]),
]

let visualMappingFixtures = visualSessionFixtures + visualExtendFixtures

/// The 12 motions Visual actually receives. Differing from `Motion.allCases` (14) is intended —
/// `charRightForAppend` and `lineEndForAppend` are for `a`/`A` only and never reach Visual.
let visualExtendMotions: [Motion] = [
    .charLeft, .charRight, .lineUp, .lineDown,
    .wordForward, .wordBackward, .wordEndForward,
    .lineStart, .lineFirstNonBlank, .lineEnd,
    .documentStart, .documentEnd,
]

// MARK: - Tests

struct VisualKeyMapperTests {
    @Test("Mapping table golden — Visual sessions become keystrokes per the contract", arguments: visualMappingFixtures)
    func mapsVisualAsContracted(_ fixture: VisualMappingFixture) {
        let actual = VisualKeyMapper.keyStrokes(for: fixture.action, family: .textArea)
        #expect(actual == fixture.expected, "\(fixture.vim)")
    }

    /// An invariant shared by all three mappers — an empty array means "silently do nothing", indistinguishable from
    /// unsupported (`nil` → skip + log). Visual is no exception: with nothing to post it must be `nil`.
    @Test("Supported actions never map to an empty sequence", arguments: visualMappingFixtures)
    func supportedActionsNeverMapToEmpty(_ fixture: VisualMappingFixture) {
        guard let expected = fixture.expected else { return }
        #expect(!expected.isEmpty, "\(fixture.vim)")
    }

    /// Every stroke of an extension carries Shift — if even one stroke misses it, the selection collapses on the spot and
    /// only the caret moves, so the following `Cmd-X` cuts the wrong range. This test guards the 3-stroke combinations.
    @Test("Selection extension carries Shift on every stroke", arguments: visualExtendFixtures)
    func extendAlwaysCarriesShift(_ fixture: VisualMappingFixture) {
        guard let expected = fixture.expected else { return }
        #expect(expected.allSatisfy { $0.flags.contains(.maskShift) }, "\(fixture.vim)")
    }

    /// Extension is pure reuse of the motion mapping — keycodes, count and order match the motion, only Shift differs.
    /// This is the core contract of the layering, so it is pinned as a relation instead of duplicating the golden:
    /// **when the motion mapping improves, Visual follows automatically**.
    @Test("Extension is the motion mapping with only Shift added", arguments: visualExtendMotions)
    func extendMirrorsMotionMapping(_ motion: Motion) {
        let motionStrokes = MotionKeyMapper.keyStrokes(for: motion)
        let extended = VisualKeyMapper.keyStrokes(for: .extendSelection(motion), family: .textArea)

        #expect(extended?.map(\.keyCode) == motionStrokes?.map(\.keyCode), "\(motion)")
        #expect(
            extended?.map { $0.flags.subtracting(.maskShift) } == motionStrokes?.map(\.flags),
            "\(motion)")
    }

    /// Whether the extension golden covers all 12 motions Visual actually receives.
    @Test("The extension golden covers all 12 target motions")
    func extendGoldenCoversTargetMotions() {
        let covered = visualExtendFixtures.compactMap { fixture -> Motion? in
            guard case .extendSelection(let motion) = fixture.action else { return nil }
            return motion
        }
        #expect(Set(covered) == Set(visualExtendMotions))
        #expect(covered.count == visualExtendMotions.count, "No duplicate rows")
    }

    /// Actions outside the v1 Visual vocabulary stay unsupported — this checks that the `default:` catch-all is alive.
    @Test("Actions outside the Visual vocabulary are nil")
    func nonVisualActionsAreUnsupported() {
        #expect(VisualKeyMapper.keyStrokes(for: .undo, family: .textArea) == nil)
        #expect(VisualKeyMapper.keyStrokes(for: .move(.charLeft), family: .textArea) == nil)
    }
}

// MARK: - Anchor refinement entry point (M5 PR-C1)

/// The charwise state of a `v` entry at caret 4 (the `d` of document "ab\ncde" — **column 1**, so there is a left side) —
/// the basic form of the session context fixture. A column-0 anchor is a separate case where re-anchoring is blocked, with its own test.
private func charwiseSession(side: VisualAnchorState.Side = .left) -> VisualAnchorState {
    VisualAnchorState(
        anchor: 4, wise: .charwise, side: side, pinnedEnd: side == .left ? 4 : 5,
        processID: 42, originalCaret: nil, focusLineDistance: nil)
}

struct VisualAnchorMappingTests {
    /// **Fallback byte-identical** — with `.none`, both the sequence and its `nil`-ness must match the stateless mapping.
    /// No state, read failure and verification failure (always the case in Slack and VS Code) all take this path.
    @Test("anchor .none is byte-identical to the stateless mapping", arguments: visualMappingFixtures)
    func noneContextMatchesStatelessMapping(_ fixture: VisualMappingFixture) {
        let stateless = VisualKeyMapper.keyStrokes(for: fixture.action, family: .textArea)
        let refined = VisualKeyMapper.keyStrokes(
            for: fixture.action, family: .textArea, profile: .empty, anchor: .none)

        #expect(refined?.strokes == stateless, "\(fixture.vim)")
        #expect((refined == nil) == (stateless == nil), "\(fixture.vim)")
    }

    // MARK: Establishing

    @Test("v entry establishes the caret as the anchor — side .left, pinnedEnd = caret")
    func charwiseEntryEstablishesCaretAnchor() {
        let entry = focusedText("ab\ncd", caret: 3)

        let result = VisualKeyMapper.keyStrokes(
            for: .beginSelection(linewise: false), family: .textArea, profile: .empty,
            anchor: .establishing(entry, 42))

        #expect(result?.strokes == [selRight])
        #expect(
            result?.anchor
                == .set(
                    VisualAnchorState(
                        anchor: 3, wise: .charwise, side: .left, pinnedEnd: 3, processID: 42,
                        originalCaret: nil, focusLineDistance: nil)))
    }

    /// For `V` the anchor is the line start, and it also keeps the original caret from before the entry sequence destroys it.
    @Test("V entry anchors at the line start and keeps the original caret separately")
    func linewiseEntryEstablishesLineStartAnchor() {
        let entry = focusedText("ab\ncd", caret: 4)  // between c and d of the second line "cd"

        let result = VisualKeyMapper.keyStrokes(
            for: .beginSelection(linewise: true), family: .textArea, profile: .empty,
            anchor: .establishing(entry, 42))

        #expect(result?.strokes == [cmdLeft, selDown])
        #expect(
            result?.anchor
                == .set(
                    VisualAnchorState(
                        anchor: 3, wise: .linewise, side: .left, pinnedEnd: 3, processID: 42,
                        originalCaret: 4, focusLineDistance: 0)))
    }

    /// If the window does not reach the line start, the anchor of `V` cannot be proven — an approximate establishment is "the wrong anchor,
    /// precisely", so nothing is established. The entry sequence goes out as is (stateless fallback).
    @Test("A V entry that cannot prove the line start establishes nothing")
    func linewiseEntryWithoutProvableLineStartDiscards() {
        let truncated = FocusedText(
            selection: NSRange(location: 11, length: 0), characterCount: 20,
            window: "xyz", windowRange: NSRange(location: 10, length: 3))

        let result = VisualKeyMapper.keyStrokes(
            for: .beginSelection(linewise: true), family: .textArea, profile: .empty,
            anchor: .establishing(truncated, 42))

        #expect(result?.strokes == [cmdLeft, selDown])
        #expect(result?.anchor == .discard)
    }

    /// An entry over a live selection cannot prove the caret — the spot of an accepted deviation (the same root as charwise `P`
    /// having no prefix), so it falls back without establishing.
    @Test("An entry with a live selection establishes nothing")
    func entryOnLiveSelectionDiscards() {
        let live = focusedText("ab\ncd", caret: 1, length: 2)

        let result = VisualKeyMapper.keyStrokes(
            for: .beginSelection(linewise: false), family: .textArea, profile: .empty,
            anchor: .establishing(live, 42))

        #expect(result?.strokes == [selRight])
        #expect(result?.anchor == .discard)
    }

    /// An entry whose read failed is `.discard` too — a new session appears on screen, and if the old state remained
    /// the next verification could pass by chance. A new entry never leaves the old session behind.
    @Test("An entry without a read discards the old state")
    func entryWithoutReadDiscards() {
        let result = VisualKeyMapper.keyStrokes(
            for: .beginSelection(linewise: false), family: .textArea, profile: .empty,
            anchor: .none)

        #expect(result?.anchor == .discard)
    }

    // MARK: State contract of the fallback path

    @Test("A fallback extension in a charwise session does not touch the state")
    func charwiseFallbackExtendLeavesStateUnchanged() {
        let result = VisualKeyMapper.keyStrokes(
            for: .extendSelection(.wordForward), family: .textArea, profile: .empty,
            anchor: .session(charwiseSession(), focusedText("ab\ncde", caret: 4, length: 1)))

        #expect(result?.anchor == .unchanged)
    }

    /// After a fallback extension in a linewise session, the focus line distance cannot be claimed as known — only the app knows
    /// where it landed. Keeping the old value would make `V`→`v` reselect with a stale distance, so it is narrowed to unknown.
    @Test("A fallback extension in a linewise session makes the focus line distance unknown")
    func linewiseFallbackExtendUnknowsFocusLineDistance() {
        let state = VisualAnchorState(
            anchor: 3, wise: .linewise, side: .left, pinnedEnd: 3, processID: 42,
            originalCaret: 4, focusLineDistance: 0)

        let result = VisualKeyMapper.keyStrokes(
            for: .extendSelection(.lineDown), family: .textArea, profile: .empty,
            anchor: .session(state, focusedText("ab\ncd", caret: 3, length: 2)))

        var expected = state
        expected.focusLineDistance = nil
        #expect(result?.anchor == .set(expected))
    }

    /// The `v`→`V` fallback rounds only the focus, so the wise and logical anchor drift from the state while the app anchor
    /// stays put and self-verification passes falsely — if refinement (⑥) cannot prove it, discarding is the only
    /// honest choice. If the window does not cover the whole selection the line distance cannot be counted, so this is the fallback.
    @Test("An unproven v→V is fallback + state discard")
    func switchToLinewiseFallbackDiscards() {
        // The window does not reach the selection start (4) — where `newlinesInsideSelection` fails to prove.
        let truncated = FocusedText(
            selection: NSRange(location: 4, length: 1), characterCount: 6,
            window: "e", windowRange: NSRange(location: 5, length: 1))

        let result = VisualKeyMapper.keyStrokes(
            for: .switchSelectionWise(linewise: true), family: .textArea, profile: .empty,
            anchor: .session(charwiseSession(), truncated))

        #expect(result?.strokes == [selDown, selCmdLeft])
        #expect(result?.anchor == .discard)
    }

    @Test("clearSelection discards the state")
    func clearSelectionDiscards() {
        let result = VisualKeyMapper.keyStrokes(
            for: .clearSelection, family: .textArea, profile: .empty, anchor: .none)

        #expect(result?.strokes == [left])
        #expect(result?.anchor == .discard)
    }

    // MARK: `vh` re-anchor (minimal consumer)

    /// `h` on the entry form `[A, A+1)` — the app anchor is the left end, so `Shift-←` cannot take the left side.
    /// One `→` stroke collapses the selection to the right end A+1 (a prefix shortcut equivalent to `←,→` in the entry form,
    /// where a selection exists), and `Shift-←×2` makes `[A−1, A+1)` (side flipped). It is a multi-stroke refinement sequence, so
    /// it is subject to pacing.
    @Test("h in the entry form re-anchors — → then Shift-←×2, side .right")
    func entryShapedCharLeftReanchors() {
        let result = VisualKeyMapper.keyStrokes(
            for: .extendSelection(.charLeft), family: .textArea, profile: .empty,
            anchor: .session(
                charwiseSession(side: .left), focusedText("ab\ncde", caret: 4, length: 1)))

        #expect(result?.strokes == [right, selLeft, selLeft])
        var expected = charwiseSession(side: .left)
        expected.side = .right
        expected.pinnedEnd = 5
        #expect(result?.anchor == .set(expected))
        #expect(result?.paced == true)
    }

    /// If the anchor is at the line start (column 0) it does not re-anchor — Vim's `h` does not cross to the previous line, and
    /// re-anchoring would select the newline, a destructive regression where the following `d` merges lines. The fallback
    /// `Shift-←` only collapses the selection (the current accepted behavior), and the empty-selection check of the next read cleans it up.
    @Test("h in the entry form with a line-start anchor does not re-anchor")
    func entryShapedCharLeftAtLineStartStaysStateless() {
        let atLineStart = VisualAnchorState(
            anchor: 3, wise: .charwise, side: .left, pinnedEnd: 3,
            processID: 42, originalCaret: nil, focusLineDistance: nil)

        let result = VisualKeyMapper.keyStrokes(
            for: .extendSelection(.charLeft), family: .textArea, profile: .empty,
            anchor: .session(atLineStart, focusedText("ab\ncde", caret: 3, length: 1)))

        #expect(result?.strokes == [selLeft])
        #expect(result?.anchor == .unchanged)
    }

    /// `h` on a selection already extended forward (length ≥ 2) is a shrink — the current single `Shift-←` stroke is already right, so
    /// it does not re-anchor.
    @Test("h on a forward-extended selection shrinks — the current single stroke as is")
    func extendedSelectionCharLeftShrinksWithoutReanchor() {
        let result = VisualKeyMapper.keyStrokes(
            for: .extendSelection(.charLeft), family: .textArea, profile: .empty,
            anchor: .session(
                charwiseSession(side: .left), focusedText("ab\ncde", caret: 4, length: 2)))

        #expect(result?.strokes == [selLeft])
        #expect(result?.anchor == .unchanged)
    }

    /// The app focus of the backward form `[F, A+1)` is exactly F — the +1 origin shift exists only in the forward form, so a continued
    /// backward move is a single uncorrected stroke.
    @Test("h in the backward form is a single uncorrected Shift-← stroke")
    func backwardShapedCharLeftIsExact() {
        let result = VisualKeyMapper.keyStrokes(
            for: .extendSelection(.charLeft), family: .textArea, profile: .empty,
            anchor: .session(
                charwiseSession(side: .right), focusedText("ab\ncde", caret: 2, length: 3)))

        #expect(result?.strokes == [selLeft])
        #expect(result?.anchor == .unchanged)
    }
}

// MARK: - Refinement body golden (M5 PR-C1 session 2 — ④~⑦)

private let down = KeyStroke(kVK_DownArrow)
private let up = KeyStroke(kVK_UpArrow)

/// Document `"ab\ncd\nef"` — offsets: a0 b1 \n2 c3 d4 \n5 e6 f7, document end 8. The basic form of the linewise fixture
/// with the second line ("cd") as the anchor line.
private let threeLines = "ab\ncd\nef"

/// A linewise session entered with `V` on the second line (anchor line start 3) — original caret 4 (before `d`), distance 0.
private func linewiseSession(
    side: VisualAnchorState.Side = .left, anchor: Int = 3, pinnedEnd: Int = 3,
    originalCaret: Int? = 4, distance: Int? = 0
) -> VisualAnchorState {
    VisualAnchorState(
        anchor: anchor, wise: .linewise, side: side, pinnedEnd: pinnedEnd,
        processID: 42, originalCaret: originalCaret, focusLineDistance: distance)
}

/// ④ — the full backward move (`vb`) and its forward counterpart (`vl`). Mirror images of the same spot as `vh` (the minimal consumer above).
struct VisualBackwardRefinementTests {
    /// The second `l` of `vhll` — moving forward after the backward form has reached the anchor exactly. `←` collapses to the left end A
    /// and `Shift-→×2` makes `[A, A+2)` (side flipped — the mirror image of the `h` re-anchor).
    @Test("l in the backward form that reached the anchor re-anchors — ← then Shift-→×2, side .left")
    func anchorTouchingCharRightReanchors() {
        let result = VisualKeyMapper.keyStrokes(
            for: .extendSelection(.charRight), family: .textArea, profile: .empty,
            anchor: .session(
                charwiseSession(side: .right), focusedText("ab\ncde", caret: 4, length: 1)))

        #expect(result?.strokes == [left, selRight, selRight])
        var expected = charwiseSession(side: .right)
        expected.side = .left
        expected.pinnedEnd = 4
        #expect(result?.anchor == .set(expected))
        #expect(result?.paced == true)
    }

    /// If the anchor is at the line end (last character) it does not re-anchor — Vim's `l` does not cross the line, and
    /// re-anchoring would select the newline (symmetric to the column-0 block of `h`).
    @Test("l in the backward form with a line-end anchor does not re-anchor")
    func anchorAtLineEndCharRightStaysStateless() {
        let atLineEnd = VisualAnchorState(
            anchor: 5, wise: .charwise, side: .right, pinnedEnd: 6,
            processID: 42, originalCaret: nil, focusLineDistance: nil)

        let result = VisualKeyMapper.keyStrokes(
            for: .extendSelection(.charRight), family: .textArea, profile: .empty,
            anchor: .session(atLineEnd, focusedText("ab\ncde", caret: 5, length: 1)))

        #expect(result?.strokes == [selRight])
        #expect(result?.anchor == .unchanged)
    }

    /// `vb` in the entry form — the same prefix as the `h` re-anchor, only the re-extension is `Shift-Opt-←`.
    @Test("b in the entry form re-anchors — ×1 when in the middle of a word")
    func entryShapedWordBackwardReanchors() {
        let result = VisualKeyMapper.keyStrokes(
            for: .extendSelection(.wordBackward), family: .textArea, profile: .empty,
            anchor: .session(
                charwiseSession(side: .left), focusedText("ab\ncde", caret: 4, length: 1)))

        #expect(result?.strokes == [right, selOptLeft])
        var expected = charwiseSession(side: .left)
        expected.side = .right
        expected.pinnedEnd = 5
        #expect(result?.anchor == .set(expected))
        #expect(result?.paced == true)
    }

    /// When the cursor character is at a word start, Vim's `b` jumps to the start of the **previous** word — one macOS stroke
    /// just returns to the same spot, so it is ×2 (reusing the PR-B word predicate).
    @Test("b in the entry form on a word start is ×2")
    func wordStartEntryShapedWordBackwardDoubles() {
        let atWordStart = VisualAnchorState(
            anchor: 3, wise: .charwise, side: .left, pinnedEnd: 3,
            processID: 42, originalCaret: nil, focusLineDistance: nil)

        let result = VisualKeyMapper.keyStrokes(
            for: .extendSelection(.wordBackward), family: .textArea, profile: .empty,
            anchor: .session(atWordStart, focusedText("ab\ncde", caret: 3, length: 1)))

        #expect(result?.strokes == [right, selOptLeft, selOptLeft])
    }

    /// `b` in the backward form is already exact with a single uncorrected stroke — byte-identical to the fallback, so it delegates.
    @Test("b in the backward form is a single uncorrected Shift-Opt-← stroke")
    func backwardShapedWordBackwardIsExact() {
        let result = VisualKeyMapper.keyStrokes(
            for: .extendSelection(.wordBackward), family: .textArea, profile: .empty,
            anchor: .session(
                charwiseSession(side: .right), focusedText("ab\ncde", caret: 2, length: 3)))

        #expect(result?.strokes == [selOptLeft])
        #expect(result?.anchor == .unchanged)
    }
}

/// ④ — linewise backward moves (`Vk`, `Vgg`) and the forward counterpart (`Vj`), plus tracking the distance ±1.
struct VisualLinewiseRefinementTests {
    /// `Vk` changing direction — `→` collapses to the right end (= after the anchor line end) and `Shift-↑×2`
    /// makes the current line + the line above. A single-stroke prefix equivalent to `←,↓` in the decision table.
    @Test("Vk with d=0 re-anchors — → then Shift-↑×2, side .right")
    func lineUpAtAnchorLineReanchors() {
        let result = VisualKeyMapper.keyStrokes(
            for: .extendSelection(.lineUp), family: .textArea, profile: .empty,
            anchor: .session(linewiseSession(), focusedText(threeLines, caret: 3, length: 3)))

        #expect(result?.strokes == [right, selUp, selUp])
        var expected = linewiseSession()
        expected.side = .right
        expected.pinnedEnd = 6
        expected.focusLineDistance = -1
        #expect(result?.anchor == .set(expected))
        #expect(result?.paced == true)
    }

    /// `Vk` on a last line without a newline — the `→` collapse stops at the document end (column ≠ 0), so `Shift-Cmd-←`
    /// sets the focus to the anchor line start before extending upward. Without this branch the fallback `Shift-↑` would cross
    /// the anchor and select only the line above (proven in dogfooding — most visible with a blank line above).
    @Test("Vk on the last line is a →,Shift-Cmd-← re-anchor")
    func lineUpAtLastLineReanchorsViaLineStart() {
        let lastLine = linewiseSession(anchor: 6, pinnedEnd: 6, originalCaret: 7)

        let result = VisualKeyMapper.keyStrokes(
            for: .extendSelection(.lineUp), family: .textArea, profile: .empty,
            anchor: .session(lastLine, focusedText(threeLines, caret: 6, length: 2)))

        #expect(result?.strokes == [right, selCmdLeft, selUp])
        var expected = lastLine
        expected.side = .right
        expected.pinnedEnd = 8
        expected.focusLineDistance = -1
        #expect(result?.anchor == .set(expected))
        #expect(result?.paced == true)
    }

    /// If the document end cannot be proven (apps that report the boundary inconsistently), the last-line re-anchor does not apply either —
    /// the fallback stays as is and only the distance is narrowed to unknown.
    @Test("Vk on the last line with an unproven document end is the fallback")
    func lineUpAtUnprovenLastLineStaysStateless() {
        let lastLine = linewiseSession(anchor: 6, pinnedEnd: 6, originalCaret: 7)
        // characterCount disagrees with the window — a Chromium-style report where `isAtDocumentEnd` does not hold.
        let mismatched = FocusedText(
            selection: NSRange(location: 6, length: 2), characterCount: 99,
            window: threeLines, windowRange: NSRange(location: 0, length: 8))

        let result = VisualKeyMapper.keyStrokes(
            for: .extendSelection(.lineUp), family: .textArea, profile: .empty,
            anchor: .session(lastLine, mismatched))

        #expect(result?.strokes == [selUp])
        var narrowed = lastLine
        narrowed.focusLineDistance = nil
        #expect(result?.anchor == .set(narrowed))
    }

    /// `Vk` on the first line is a Vim no-op — the proof is absolute (offset 0 = document start), so no-post is
    /// the exact behavior, and the adapter's state probe sorts the mapper's `nil` into `.skipped`.
    @Test("Vk on the first line is a no-post nil")
    func lineUpAtFirstLineIsInvalid() {
        let firstLine = linewiseSession(anchor: 0, pinnedEnd: 0, originalCaret: 1)

        let result = VisualKeyMapper.keyStrokes(
            for: .extendSelection(.lineUp), family: .textArea, profile: .empty,
            anchor: .session(firstLine, focusedText(threeLines, caret: 0, length: 3)))

        #expect(result == nil)
    }

    /// `k` on a selection extended downward is a shrink — the strokes match the fallback, and only the distance is kept at −1
    /// (the fallback narrows it to unknown — that difference is the lifeline of the conditional support for `V`→`v`).
    @Test("Vk on an extended selection shrinks — distance only -1")
    func lineUpOnExtendedSelectionShrinksAndNarrowsDistance() {
        let extended = linewiseSession(distance: 1)

        let result = VisualKeyMapper.keyStrokes(
            for: .extendSelection(.lineUp), family: .textArea, profile: .empty,
            anchor: .session(extended, focusedText(threeLines, caret: 3, length: 5)))

        #expect(result?.strokes == [selUp])
        var expected = extended
        expected.focusLineDistance = 0
        #expect(result?.anchor == .set(expected))
    }

    /// A continued `k` in the backward form is a single uncorrected stroke — the distance is narrowed only when the focus is proven
    /// to be at the line start (column 0) (which doubles as proof that a line above exists).
    @Test("Vk in the backward form is a single uncorrected stroke + distance -1")
    func backwardLineUpIsExactAndTracksDistance() {
        let fourLines = "ab\ncd\nef\ngh"  // a0 b1 \n2 c3 d4 \n5 e6 f7 \n8 g9 h10
        let backward = linewiseSession(
            side: .right, anchor: 6, pinnedEnd: 9, originalCaret: 7, distance: -1)

        let result = VisualKeyMapper.keyStrokes(
            for: .extendSelection(.lineUp), family: .textArea, profile: .empty,
            anchor: .session(backward, focusedText(fourLines, caret: 3, length: 6)))

        #expect(result?.strokes == [selUp])
        var expected = backward
        expected.focusLineDistance = -2
        #expect(result?.anchor == .set(expected))
    }

    /// `Vj` extension — the distance widens by +1 only when the character after the selection end is proven to exist.
    @Test("Vj extension is distance +1 — if the document end is not proven, the fallback narrows it to unknown")
    func lineDownWidensDistanceOnlyWhenProven() {
        let proven = VisualKeyMapper.keyStrokes(
            for: .extendSelection(.lineDown), family: .textArea, profile: .empty,
            anchor: .session(linewiseSession(), focusedText(threeLines, caret: 3, length: 3)))
        #expect(proven?.strokes == [selDown])
        var expected = linewiseSession()
        expected.focusLineDistance = 1
        #expect(proven?.anchor == .set(expected))

        // The selection end is the document end — `Shift-↓` saturates. The proof fails, so the fallback narrows the distance.
        let saturated = VisualKeyMapper.keyStrokes(
            for: .extendSelection(.lineDown), family: .textArea, profile: .empty,
            anchor: .session(
                linewiseSession(distance: 1), focusedText(threeLines, caret: 3, length: 5)))
        #expect(saturated?.strokes == [selDown])
        var narrowed = linewiseSession(distance: 1)
        narrowed.focusLineDistance = nil
        #expect(saturated?.anchor == .set(narrowed))
    }

    /// The second `j` of `Vkjj` — moving forward after the backward form has returned to the anchor line (d = 0). `←` collapses
    /// to the left end (= the anchor line start) and `Shift-↓×2` makes the anchor line + the line below (the mirror image of `Vk`).
    @Test("Vj in the backward form with d=0 re-anchors — ← then Shift-↓×2, side .left")
    func lineDownAtAnchorLineReanchors() {
        let returned = linewiseSession(side: .right, pinnedEnd: 6, distance: 0)

        let result = VisualKeyMapper.keyStrokes(
            for: .extendSelection(.lineDown), family: .textArea, profile: .empty,
            anchor: .session(returned, focusedText(threeLines, caret: 3, length: 3)))

        #expect(result?.strokes == [left, selDown, selDown])
        var expected = returned
        expected.side = .left
        expected.pinnedEnd = 3
        expected.focusLineDistance = 1
        #expect(result?.anchor == .set(expected))
        #expect(result?.paced == true)
    }

    /// `j` in the backward form is a shrink — the anchor line is below, so there is no saturation; only the distance narrows by +1.
    @Test("Vj in the backward form shrinks — distance +1")
    func backwardLineDownShrinks() {
        let backward = linewiseSession(side: .right, pinnedEnd: 6, distance: -1)

        let result = VisualKeyMapper.keyStrokes(
            for: .extendSelection(.lineDown), family: .textArea, profile: .empty,
            anchor: .session(backward, focusedText(threeLines, caret: 0, length: 6)))

        #expect(result?.strokes == [selDown])
        var expected = backward
        expected.focusLineDistance = 0
        #expect(result?.anchor == .set(expected))
    }

    /// `Vgg` in the forward form — `←` (collapse to the anchor line start), `↓` (landing after the anchor line end), then
    /// one `Shift-Cmd-↑` stroke (constant). It holds regardless of distance, so it also works after going through `G` (d unknown).
    @Test("Vgg in the forward form re-anchors — ←,↓ then Shift-Cmd-↑, side .right")
    func documentStartOnForwardReanchors() {
        let unknownDistance = linewiseSession(distance: nil)

        let result = VisualKeyMapper.keyStrokes(
            for: .extendSelection(.documentStart), family: .textArea, profile: .empty,
            anchor: .session(unknownDistance, focusedText(threeLines, caret: 3, length: 5)))

        #expect(result?.strokes == [left, down, selCmdUp])
        var expected = unknownDistance
        expected.side = .right
        expected.pinnedEnd = 6
        expected.focusLineDistance = nil
        #expect(result?.anchor == .set(expected))
        #expect(result?.paced == true)
    }

    /// `Vgg` on a last line without a newline — there is no `↓` landing, so it uses the same prefix as the last-line
    /// re-anchor of `Vk`: leave the anchor at the document end and take everything up to the document start.
    @Test("Vgg with a last-line anchor is a →,Shift-Cmd-← re-anchor")
    func documentStartOnLastLineAnchorReanchorsViaLineStart() {
        let lastLine = linewiseSession(anchor: 6, pinnedEnd: 6, originalCaret: 7)

        let result = VisualKeyMapper.keyStrokes(
            for: .extendSelection(.documentStart), family: .textArea, profile: .empty,
            anchor: .session(lastLine, focusedText(threeLines, caret: 6, length: 2)))

        #expect(result?.strokes == [right, selCmdLeft, selCmdUp])
        var expected = lastLine
        expected.side = .right
        expected.pinnedEnd = 8
        expected.focusLineDistance = nil
        #expect(result?.anchor == .set(expected))
    }

    /// `Vgg` in the backward form — the app anchor is already after the anchor line end, so it is one stroke. How many lines it lands on
    /// is unknown, so only the distance is narrowed to unknown (byte-identical to the fallback, but the state update differs).
    @Test("Vgg in the backward form is one stroke + distance unknown")
    func documentStartOnBackwardIsSingleStroke() {
        let backward = linewiseSession(side: .right, pinnedEnd: 6, distance: -1)

        let result = VisualKeyMapper.keyStrokes(
            for: .extendSelection(.documentStart), family: .textArea, profile: .empty,
            anchor: .session(backward, focusedText(threeLines, caret: 0, length: 6)))

        #expect(result?.strokes == [selCmdUp])
        var expected = backward
        expected.focusLineDistance = nil
        #expect(result?.anchor == .set(expected))
    }
}

/// ⑤ — charwise motions in a `V` session do not change the range in Vim. No-post (`nil`) is the exact
/// behavior, and the desync failure mode is a harmless no-op
/// (`20260805_keyboard-visual-anchor-reanchor-stateless-fallback.md`).
struct VisualLinewiseMotionSkipTests {
    private static let charwiseMotions: [Motion] = [
        .charLeft, .charRight, .wordForward, .wordBackward, .wordEndForward,
        .lineStart, .lineFirstNonBlank, .lineEnd,
    ]

    @Test("The 8 charwise motions in a V session are no-post nil", arguments: Self.charwiseMotions)
    func linewiseSessionSkipsCharwiseMotions(_ motion: Motion) {
        let result = VisualKeyMapper.keyStrokes(
            for: .extendSelection(motion), family: .textArea, profile: .empty,
            anchor: .session(linewiseSession(), focusedText(threeLines, caret: 3, length: 3)))

        #expect(result == nil, "\(motion)")
    }

    /// In the stateless fallback they are posted as before — the skip only applies when there is a verified state.
    @Test("The same motion without state is the previous sequence")
    func statelessFallbackStillPublishes() {
        let result = VisualKeyMapper.keyStrokes(
            for: .extendSelection(.lineEnd), family: .textArea, profile: .empty, anchor: .none)

        #expect(result?.strokes == [selCmdRight])
    }
}

/// ⑥ and ⑦ — wise switching in both directions. `v`→`V` re-anchors and rounds the anchor side to lines too (resolving the fallback's
/// `.discard`), and `V`→`v` reselects with the kept original caret and line distance.
struct VisualSwitchWiseRefinementTests {
    /// `v`→`V` within the same line — `←` (collapse to A), `Cmd-←` (line start), `Shift-↓` (the whole line).
    /// `originalCaret` is not kept — the column approximation of ⑦ only holds for sessions entered with `V`
    /// (in a session that went through charwise, Vim's cursor is at the focus), so keeping it would make ⑦ produce the wrong range
    /// precisely.
    @Test("v→V re-establishes the anchor line — same line, original caret not kept")
    func roundToLinewiseSameLine() {
        let result = VisualKeyMapper.keyStrokes(
            for: .switchSelectionWise(linewise: true), family: .textArea, profile: .empty,
            anchor: .session(charwiseSession(), focusedText("ab\ncde", caret: 4, length: 1)))

        #expect(result?.strokes == [left, cmdLeft, selDown])
        #expect(
            result?.anchor
                == .set(
                    VisualAnchorState(
                        anchor: 3, wise: .linewise, side: .left, pinnedEnd: 3, processID: 42,
                        originalCaret: nil, focusLineDistance: 0)))
        #expect(result?.paced == true)
    }

    /// The forward form across several lines — the line distance (k) is proven by the number of newlines inside the selection, and `Shift-↓`
    /// goes out k+1 times to take everything through the focus line.
    @Test("Multi-line v→V re-extends by the line distance")
    func roundToLinewiseAcrossLines() {
        let spanning = VisualAnchorState(
            anchor: 3, wise: .charwise, side: .left, pinnedEnd: 3,
            processID: 42, originalCaret: nil, focusLineDistance: nil)

        let result = VisualKeyMapper.keyStrokes(
            for: .switchSelectionWise(linewise: true), family: .textArea, profile: .empty,
            anchor: .session(spanning, focusedText(threeLines, caret: 3, length: 4)))

        #expect(result?.strokes == [left, cmdLeft, selDown, selDown])
        #expect(
            result?.anchor
                == .set(
                    VisualAnchorState(
                        anchor: 3, wise: .linewise, side: .left, pinnedEnd: 3, processID: 42,
                        originalCaret: nil, focusLineDistance: 1)))
    }

    /// The backward form — `→` (collapse to A+1), `↓, Cmd-←` (after the anchor line end), then `Shift-↑ ×(k+1)`.
    /// The newline and line start of the anchor line must be proven from the window.
    @Test("v→V in the backward form re-establishes after the anchor line end")
    func roundToLinewiseBackward() {
        let backward = VisualAnchorState(
            anchor: 4, wise: .charwise, side: .right, pinnedEnd: 5,
            processID: 42, originalCaret: nil, focusLineDistance: nil)

        let result = VisualKeyMapper.keyStrokes(
            for: .switchSelectionWise(linewise: true), family: .textArea, profile: .empty,
            anchor: .session(backward, focusedText(threeLines, caret: 1, length: 4)))

        #expect(result?.strokes == [right, down, cmdLeft, selUp, selUp])
        #expect(
            result?.anchor
                == .set(
                    VisualAnchorState(
                        anchor: 3, wise: .linewise, side: .right, pinnedEnd: 6, processID: 42,
                        originalCaret: nil, focusLineDistance: -1)))
    }

    /// ⑦ forward form — `←` (anchor line start), `→ ×column` (to P), `Shift-↓ ×d` (keeps the column), `Shift-→`
    /// (inclusive). Only when both the original caret and the line distance are known.
    @Test("V→v reselects from the original caret — forward form")
    func restoreToCharwiseForward() {
        let result = VisualKeyMapper.keyStrokes(
            for: .switchSelectionWise(linewise: false), family: .textArea, profile: .empty,
            anchor: .session(
                linewiseSession(distance: 1), focusedText(threeLines, caret: 3, length: 5)))

        #expect(result?.strokes == [left, right, selDown, selRight])
        #expect(
            result?.anchor
                == .set(
                    VisualAnchorState(
                        anchor: 4, wise: .charwise, side: .left, pinnedEnd: 4, processID: 42,
                        originalCaret: nil, focusLineDistance: nil)))
        #expect(result?.paced == true)
    }

    /// ⑦ backward form — `→` (after the anchor line end), `↑` (keeps column 0 — the anchor line start), `→ ×(column+1)` (P+1),
    /// `Shift-↑ ×|d|`, `Shift-←` (inclusive correction).
    @Test("V→v reselects from the original caret — backward form")
    func restoreToCharwiseBackward() {
        let backward = linewiseSession(side: .right, pinnedEnd: 6, distance: -1)

        let result = VisualKeyMapper.keyStrokes(
            for: .switchSelectionWise(linewise: false), family: .textArea, profile: .empty,
            anchor: .session(backward, focusedText(threeLines, caret: 0, length: 6)))

        #expect(result?.strokes == [right, up, right, right, selUp, selLeft])
        #expect(
            result?.anchor
                == .set(
                    VisualAnchorState(
                        anchor: 4, wise: .charwise, side: .right, pinnedEnd: 5, processID: 42,
                        originalCaret: nil, focusLineDistance: nil)))
    }

    /// When a condition is not met it stays the current `nil` (honest skip) — an approximate reselection is "the wrong range,
    /// precisely", which is worse than a skip before a destructive operator.
    @Test("Original caret, line distance, cap — if any one is off, V→v is nil")
    func restoreToCharwiseRequiresBothInputs() {
        let text = focusedText(threeLines, caret: 3, length: 3)
        let noCaret = linewiseSession(originalCaret: nil)
        let noDistance = linewiseSession(distance: nil)
        // Column 33 — over the cap (32). A clamp that cuts runaway position prefixes (a tuning value to be settled by measurement).
        let farColumn = linewiseSession(originalCaret: 36)
        // The line distance has the same cap — a pacing group is atomic with no abort inside, so if `v` after hundreds of `j`
        // following `V` were unbounded, it would become an unabortable burst lasting seconds.
        let farDistance = linewiseSession(distance: 33)

        for state in [noCaret, noDistance, farColumn, farDistance] {
            let result = VisualKeyMapper.keyStrokes(
                for: .switchSelectionWise(linewise: false), family: .textArea, profile: .empty,
                anchor: .session(state, text))
            #expect(result == nil)
        }
    }

    /// If the focus line has no character at the target column it does not reselect — Vim's cursor clamps *onto* the last character,
    /// the macOS caret clamps *after* the last character (the newline), so if the inclusive single stroke caught the newline the
    /// following `d` would act on a superset that merges lines.
    @Test("V→v on a short focus line is nil — blocks catching the newline")
    func restoreToCharwiseRequiresColumnOnFocusLine() {
        // "abcdef\nxy\nzzzz" — V (caret 4, column 4) then j: the focus line "xy" has no column 4.
        let shortFocus = VisualAnchorState(
            anchor: 0, wise: .linewise, side: .left, pinnedEnd: 0, processID: 42,
            originalCaret: 4, focusLineDistance: 1)
        let forward = VisualKeyMapper.keyStrokes(
            for: .switchSelectionWise(linewise: false), family: .textArea, profile: .empty,
            anchor: .session(shortFocus, focusedText("abcdef\nxy\nzzzz", caret: 0, length: 10)))
        #expect(forward == nil)

        // The same holds if the entry caret is at the line end (column = line length) — there is no character at that column.
        let atLineEnd = linewiseSession(originalCaret: 5)  // end of the "cd" line (column 2, line length 2)
        let lineEnd = VisualKeyMapper.keyStrokes(
            for: .switchSelectionWise(linewise: false), family: .textArea, profile: .empty,
            anchor: .session(atLineEnd, focusedText(threeLines, caret: 3, length: 3)))
        #expect(lineEnd == nil)

        // Backward form — if the focus line is empty (length 0), no column exists.
        let emptyFocus = VisualAnchorState(
            anchor: 4, wise: .linewise, side: .right, pinnedEnd: 7, processID: 42,
            originalCaret: 5, focusLineDistance: -1)
        let backward = VisualKeyMapper.keyStrokes(
            for: .switchSelectionWise(linewise: false), family: .textArea, profile: .empty,
            anchor: .session(emptyFocus, focusedText("ab\n\ncd\nef", caret: 3, length: 4)))
        #expect(backward == nil)
    }
}
