//
//  KeyboardAdapterTests.swift
//  VimActionTests
//

import Carbon.HIToolbox
import CoreGraphics
import Testing
import VimActionConfig
import VimEngine
@testable import VimAction

/// An adapter with the post function intercepted — no real keys are injected into the test machine.
/// **Creating** a CGEvent needs no TCC permission, so this runs headless.
///
/// The clipboard is **always injected** too — falling through to the production default would make `.paste` tests read the
/// developer's real clipboard and become nondeterministic (same reason as injecting `defaults`).
/// `changeCount` is injected as well — the default is a counter that **never changes**, so "remembering our edit" never
/// fires and only the clipboard heuristic is used. Tests that verify the memory path bump it themselves.
/// The reader around the caret is always injected for the same reason — the production default reads the real AX.
private func makeAdapter(
    clipboard wise: PasteWise? = .charwise,
    changeCount: @escaping @Sendable () -> Int = { 0 },
    qwertyCommandKeys: @escaping @Sendable () -> Bool = { true },
    // The point is that the default is an **empty table** — reading the real value (`KeyTranslator.commandKeyCodes`)
    // would split tests by the developer machine's layout, while an empty table means "every reverse lookup fails",
    // so the non-QWERTY hold-everything-back tests keep the same meaning they had before substitution was introduced.
    commandKeyCodes: @escaping @Sendable () -> [Character: CGKeyCode] = { [:] },
    reader: FocusedTextReader = FocusedTextReader { _ in nil },
    visualAnchor: VisualAnchorTracker = VisualAnchorTracker(),
    viewport: ViewportReader = ViewportReader { _ in nil },
    collecting posted: @escaping @Sendable (CGEvent) -> Void
) -> KeyboardAdapter {
    KeyboardAdapter(
        executor: ActionExecutor(postEvent: posted),
        pasteWise: PasteWiseResolver(readClipboard: { wise }, readChangeCount: changeCount),
        hasQwertyCommandKeys: qwertyCommandKeys, commandKeyCodes: commandKeyCodes,
        reader: reader, visualAnchor: visualAnchor, viewportReader: viewport)
}

private func keyCodes(of events: [CGEvent]) -> [Int64] {
    events.map { $0.getIntegerValueField(.keyboardEventKeycode) }
}

struct KeyboardAdapterTests {
    @Test("1 motion → keyDown+keyUp pair (order, keycode, flags)")
    func moveProducesDownUpPair() {
        nonisolated(unsafe) var posted: [CGEvent] = []
        let adapter = makeAdapter { posted.append($0) }

        adapter.execute([.move(.wordBackward)])

        #expect(posted.map(\.type) == [.keyDown, .keyUp])
        #expect(keyCodes(of: posted) == [Int64(kVK_LeftArrow), Int64(kVK_LeftArrow)])
        // Flags ride on keyUp too — so the modifier state the app sees does not waver within the pair.
        #expect(posted.allSatisfy { $0.flags.contains(.maskAlternate) })
        #expect(posted.allSatisfy { !$0.flags.contains(.maskCommand) })
    }

    @Test("A motion without modifiers carries no modifier keys")
    func plainMotionCarriesNoModifiers() {
        nonisolated(unsafe) var posted: [CGEvent] = []
        let adapter = makeAdapter { posted.append($0) }

        adapter.execute([.move(.charLeft)])

        #expect(keyCodes(of: posted) == [Int64(kVK_LeftArrow), Int64(kVK_LeftArrow)])
        #expect(posted.allSatisfy { $0.flags.isDisjoint(with: [.maskAlternate, .maskCommand, .maskControl, .maskShift]) })
    }

    /// The engine expands the count into repeated actions — the adapter emits that many in order.
    @Test("Repeated motions are all posted in order")
    func repeatedMotionsPostInOrder() {
        nonisolated(unsafe) var posted: [CGEvent] = []
        let adapter = makeAdapter { posted.append($0) }

        adapter.execute([.move(.lineDown), .move(.lineDown), .move(.lineEnd)])

        #expect(posted.count == 6)
        #expect(
            keyCodes(of: posted) == [
                Int64(kVK_DownArrow), Int64(kVK_DownArrow),
                Int64(kVK_DownArrow), Int64(kVK_DownArrow),
                Int64(kVK_RightArrow), Int64(kVK_RightArrow),
            ])
        #expect(posted.suffix(2).allSatisfy { $0.flags.contains(.maskCommand) })
    }

    /// An unsupported action is **not a failure** — it is skipped silently. Reporting it as a failure would make
    /// normal `dd` repetition a false positive that trips the burst auto off.
    @Test("Unsupported actions are skipped without posting")
    func unsupportedActionsAreSkipped() {
        nonisolated(unsafe) var posted: [CGEvent] = []
        let adapter = makeAdapter { posted.append($0) }

        adapter.execute([
            // Even a supported `.edit` takes the same skip path when its range is unsupported in this family.
            .edit(.change, .textObject(.quote(.double, .inner))),
            // `V`→`v` is unsupported because line rounding has no inverse — an honest skip, not a no-post.
            .switchSelectionWise(linewise: false),
        ])

        #expect(posted.isEmpty)
    }

    /// With no text on the clipboard, `p` is "nothing to paste", **not unsupported** —
    /// either way 0 events are posted, but if only the prefix went out the caret would move without a paste.
    @Test("paste with a text-less clipboard posts 0 events")
    func pasteWithoutClipboardTextPostsNothing() {
        nonisolated(unsafe) var posted: [CGEvent] = []
        let adapter = makeAdapter(clipboard: nil) { posted.append($0) }

        adapter.execute([.paste(before: false, count: 1), .paste(before: true, count: 3)])

        #expect(posted.isEmpty)
    }

    @Test("Motions still run when mixed with unsupported actions")
    func supportedMotionsRunAlongsideUnsupported() {
        nonisolated(unsafe) var posted: [CGEvent] = []
        let adapter = makeAdapter { posted.append($0) }

        adapter.execute([
            .edit(.delete, .textObject(.pair(.paren, .around))),
            .move(.charRight),
            .switchSelectionWise(linewise: false),
        ])

        #expect(keyCodes(of: posted) == [Int64(kVK_RightArrow), Int64(kVK_RightArrow)])
    }

    /// `o` wiring — go to the line end, then a newline. The engine has already switched to Insert, so nothing follows.
    @Test("o emits Return after Cmd-→")
    func openLineBelowPostsLineEndThenReturn() {
        nonisolated(unsafe) var posted: [CGEvent] = []
        let adapter = makeAdapter { posted.append($0) }

        adapter.execute([.openLine(above: false)])

        #expect(
            keyCodes(of: posted) == [
                Int64(kVK_RightArrow), Int64(kVK_RightArrow),
                Int64(kVK_Return), Int64(kVK_Return),
            ])
        #expect(posted.prefix(2).allSatisfy { $0.flags == .maskCommand })
        // `Return` is a bare key — with Cmd it would go out as an app-specific shortcut.
        #expect(posted.suffix(2).allSatisfy { $0.flags.isDisjoint(with: [.maskCommand, .maskShift]) })
    }

    /// `O` **does not end with a command key** — the newline pushes the current line down, and `↑` must go up
    /// into the newly created empty line. The design point is that this 3-stroke order is right on the first line too.
    @Test("O emits the 3 strokes Cmd-←, Return, ↑ in order")
    func openLineAbovePostsThreeStrokesEndingWithUp() {
        nonisolated(unsafe) var posted: [CGEvent] = []
        let adapter = makeAdapter { posted.append($0) }

        adapter.execute([.openLine(above: true)])

        #expect(
            keyCodes(of: posted) == [
                Int64(kVK_LeftArrow), Int64(kVK_LeftArrow),
                Int64(kVK_Return), Int64(kVK_Return),
                Int64(kVK_UpArrow), Int64(kVK_UpArrow),
            ])
        #expect(posted.suffix(2).allSatisfy { $0.flags.isDisjoint(with: [.maskCommand, .maskShift]) })
    }

    @Test("u is Cmd-Z, Ctrl-r is Shift-Cmd-Z")
    func undoRedoPostCommandZ() {
        nonisolated(unsafe) var posted: [CGEvent] = []
        let adapter = makeAdapter { posted.append($0) }

        adapter.execute([.undo, .redo])

        #expect(keyCodes(of: posted).allSatisfy { $0 == Int64(kVK_ANSI_Z) })
        #expect(posted.prefix(2).allSatisfy { $0.flags == .maskCommand })
        #expect(posted.suffix(2).allSatisfy { $0.flags == [.maskShift, .maskCommand] })
    }

    /// Scrolling is repeated arrows — page keys only move the view, which snaps back on the next motion.
    /// It must carry **no modifiers at all**: a leaked Shift turns scrolling into selection, and a leaked Cmd
    /// jumps to the document end.
    @Test("Scrolling is repeated arrows and full is twice half")
    func scrollPostsArrowRepetition() {
        nonisolated(unsafe) var posted: [CGEvent] = []
        let adapter = makeAdapter { posted.append($0) }

        adapter.execute([.scroll(.halfPage, forward: true)])
        let half = keyCodes(of: posted)
        posted = []
        adapter.execute([.scroll(.fullPage, forward: false)])
        let full = keyCodes(of: posted)

        // keyDown/keyUp pairs, so the event count is twice the stroke count.
        #expect(half == Array(repeating: Int64(kVK_DownArrow), count: 15 * 2))
        #expect(full == Array(repeating: Int64(kVK_UpArrow), count: 30 * 2))
        #expect(posted.allSatisfy { $0.flags.isDisjoint(with: [.maskCommand, .maskShift]) })
    }

    /// When our own `dd` writes the clipboard, the following `p` **does not use the trailing-newline heuristic** —
    /// this stops linewise content being misjudged as charwise in apps like Notion that add no trailing newline.
    @Test("p after a preceding dd pastes linewise even if the clipboard looks charwise")
    func lineEditIsRememberedAsLinewise() {
        nonisolated(unsafe) var posted: [CGEvent] = []
        nonisolated(unsafe) var count = 7
        // The clipboard looks charwise (Notion added no trailing newline).
        let adapter = makeAdapter(clipboard: .charwise, changeCount: { count }) {
            posted.append($0)
        }

        adapter.execute([.edit(.delete, .line(count: 1))])
        posted = []
        count += 1  // The target app handled the cut and wrote the clipboard.
        adapter.execute([.paste(before: false, count: 1)])

        // linewise `p` prefix = `Cmd-→, →, Cmd-←` followed by `Cmd-V`.
        #expect(
            keyCodes(of: posted) == [
                Int64(kVK_RightArrow), Int64(kVK_RightArrow),
                Int64(kVK_RightArrow), Int64(kVK_RightArrow),
                Int64(kVK_LeftArrow), Int64(kVK_LeftArrow),
                Int64(kVK_ANSI_V), Int64(kVK_ANSI_V),
            ])
    }

    /// When the memory cannot explain the content, it falls back to the heuristic — if **something else**
    /// overwrote the clipboard after our edit (incremented 2+ times), the content is no longer ours.
    @Test("An external copy after our edit falls back to the heuristic")
    func externalCopyAfterOurEditFallsBackToHeuristic() {
        nonisolated(unsafe) var posted: [CGEvent] = []
        nonisolated(unsafe) var count = 7
        let adapter = makeAdapter(clipboard: .charwise, changeCount: { count }) {
            posted.append($0)
        }

        adapter.execute([.edit(.delete, .line(count: 1))])
        posted = []
        count += 2  // Our cut + an external copy.
        adapter.execute([.paste(before: false, count: 1)])

        // charwise `p` = `→` followed by `Cmd-V`.
        #expect(
            keyCodes(of: posted) == [
                Int64(kVK_RightArrow), Int64(kVK_RightArrow),
                Int64(kVK_ANSI_V), Int64(kVK_ANSI_V),
            ])
    }

    /// `cc` selects only to the line end and leaves no newline — the content really is charwise,
    /// so it must not be remembered as linewise.
    @Test("change is not remembered as linewise even with a line range")
    func changeIsNotRememberedAsLinewise() {
        nonisolated(unsafe) var posted: [CGEvent] = []
        nonisolated(unsafe) var count = 7
        let adapter = makeAdapter(clipboard: .charwise, changeCount: { count }) {
            posted.append($0)
        }

        adapter.execute([.edit(.change, .line(count: 1))])
        posted = []
        count += 1
        adapter.execute([.paste(before: false, count: 1)])

        #expect(
            keyCodes(of: posted) == [
                Int64(kVK_RightArrow), Int64(kVK_RightArrow),
                Int64(kVK_ANSI_V), Int64(kVK_ANSI_V),
            ])
    }

    /// Charwise edits are remembered too — when `x` at line end cuts the newline, the content ends with a newline,
    /// the heuristic misjudges it as linewise, and `p` wrongly pastes it line by line.
    @Test("p after a preceding dw pastes charwise even if the clipboard looks linewise")
    func charwiseEditIsRememberedAsCharwise() {
        nonisolated(unsafe) var posted: [CGEvent] = []
        nonisolated(unsafe) var count = 7
        // The clipboard looks linewise (the cut content ended with a newline).
        let adapter = makeAdapter(clipboard: .linewise, changeCount: { count }) {
            posted.append($0)
        }

        adapter.execute([.edit(.delete, .motion(.wordForward, count: 1))])
        posted = []
        count += 1  // The target app handled the cut and wrote the clipboard.
        adapter.execute([.paste(before: false, count: 1)])

        // charwise `p` = `→` followed by `Cmd-V`.
        #expect(
            keyCodes(of: posted) == [
                Int64(kVK_RightArrow), Int64(kVK_RightArrow),
                Int64(kVK_ANSI_V), Int64(kVK_ANSI_V),
            ])
    }

    /// The content of `cc` really is charwise (line kept, no newline) — that fact is remembered directly instead of
    /// being left to the heuristic. One step beyond "not remembered as linewise" above.
    @Test("p after a preceding cc pastes charwise even if the clipboard looks linewise")
    func changeIsRememberedAsCharwise() {
        nonisolated(unsafe) var posted: [CGEvent] = []
        nonisolated(unsafe) var count = 7
        let adapter = makeAdapter(clipboard: .linewise, changeCount: { count }) {
            posted.append($0)
        }

        adapter.execute([.edit(.change, .line(count: 1))])
        posted = []
        count += 1
        adapter.execute([.paste(before: false, count: 1)])

        #expect(
            keyCodes(of: posted) == [
                Int64(kVK_RightArrow), Int64(kVK_RightArrow),
                Int64(kVK_ANSI_V), Int64(kVK_ANSI_V),
            ])
    }

    /// `d` in a Visual linewise session leaves linewise content — Notion adds no trailing newline, so
    /// the heuristic misjudges it as charwise (the same misjudgment class as `ddp`).
    @Test("p after d in a V session pastes linewise even if the clipboard looks charwise")
    func linewiseSelectionEditIsRememberedAsLinewise() {
        nonisolated(unsafe) var posted: [CGEvent] = []
        nonisolated(unsafe) var count = 7
        let adapter = makeAdapter(clipboard: .charwise, changeCount: { count }) {
            posted.append($0)
        }

        adapter.execute([.beginSelection(linewise: true)])
        adapter.execute([.edit(.delete, .selection)])
        posted = []
        count += 1
        adapter.execute([.paste(before: false, count: 1)])

        // linewise `p` prefix = `Cmd-→, →, Cmd-←` followed by `Cmd-V`.
        #expect(
            keyCodes(of: posted) == [
                Int64(kVK_RightArrow), Int64(kVK_RightArrow),
                Int64(kVK_RightArrow), Int64(kVK_RightArrow),
                Int64(kVK_LeftArrow), Int64(kVK_LeftArrow),
                Int64(kVK_ANSI_V), Int64(kVK_ANSI_V),
            ])
    }

    /// Visual charwise session — when the selection ends on a newline, the heuristic misjudges it as linewise.
    @Test("p after y in a v session pastes charwise even if the clipboard looks linewise")
    func charwiseSelectionEditIsRememberedAsCharwise() {
        nonisolated(unsafe) var posted: [CGEvent] = []
        nonisolated(unsafe) var count = 7
        let adapter = makeAdapter(clipboard: .linewise, changeCount: { count }) {
            posted.append($0)
        }

        adapter.execute([.beginSelection(linewise: false)])
        adapter.execute([.edit(.yank, .selection), .clearSelection])
        posted = []
        count += 1
        adapter.execute([.paste(before: false, count: 1)])

        #expect(
            keyCodes(of: posted) == [
                Int64(kVK_RightArrow), Int64(kVK_RightArrow),
                Int64(kVK_ANSI_V), Int64(kVK_ANSI_V),
            ])
    }

    /// The session wise follows switches whose post is settled — the `v`→`V` fallback sequence is posted,
    /// so the content of later `.selection` edits is linewise.
    @Test("selection edits after a v→V switch are remembered as linewise")
    func postedWiseSwitchUpdatesRememberedWise() {
        nonisolated(unsafe) var posted: [CGEvent] = []
        nonisolated(unsafe) var count = 7
        let adapter = makeAdapter(clipboard: .charwise, changeCount: { count }) {
            posted.append($0)
        }

        adapter.execute([.beginSelection(linewise: false)])
        adapter.execute([.switchSelectionWise(linewise: true)])
        adapter.execute([.edit(.delete, .selection)])
        posted = []
        count += 1
        adapter.execute([.paste(before: false, count: 1)])

        #expect(
            keyCodes(of: posted) == [
                Int64(kVK_RightArrow), Int64(kVK_RightArrow),
                Int64(kVK_RightArrow), Int64(kVK_RightArrow),
                Int64(kVK_LeftArrow), Int64(kVK_LeftArrow),
                Int64(kVK_ANSI_V), Int64(kVK_ANSI_V),
            ])
    }

    /// The `V`→`v` fallback is a mapper `nil` (honest skip), so the on-screen selection stays linewise —
    /// a switch that was not posted must not change the wise either, so the memory matches the content.
    @Test("A skipped V→v switch does not change the remembered wise")
    func skippedWiseSwitchKeepsRememberedWise() {
        nonisolated(unsafe) var posted: [CGEvent] = []
        nonisolated(unsafe) var count = 7
        let adapter = makeAdapter(clipboard: .charwise, changeCount: { count }) {
            posted.append($0)
        }

        adapter.execute([.beginSelection(linewise: true)])
        adapter.execute([.switchSelectionWise(linewise: false)])  // stateless fallback = skip
        adapter.execute([.edit(.delete, .selection)])
        posted = []
        count += 1
        adapter.execute([.paste(before: false, count: 1)])

        // The on-screen selection was still linewise, so linewise is the truth of the content.
        #expect(
            keyCodes(of: posted) == [
                Int64(kVK_RightArrow), Int64(kVK_RightArrow),
                Int64(kVK_RightArrow), Int64(kVK_RightArrow),
                Int64(kVK_LeftArrow), Int64(kVK_LeftArrow),
                Int64(kVK_ANSI_V), Int64(kVK_ANSI_V),
            ])
    }

    /// A filtered begin (`.nonText`, `.unresolved`) cannot leave a note, but **it must still forget the old
    /// session's wise** — otherwise a later `.selection` edit is recorded with the previous session's wise, turning
    /// a spot the heuristic would have gotten right into a wrong one (the `v` scenario in the cold window after an app switch).
    @Test("A filtered begin forgets the previous session's wise — selection edits stay with the heuristic")
    func filteredBeginForgetsPreviousSessionWise() {
        nonisolated(unsafe) var posted: [CGEvent] = []
        nonisolated(unsafe) var count = 7
        let adapter = makeAdapter(clipboard: .charwise, changeCount: { count }) {
            posted.append($0)
        }

        // Previous session: d in a V session notes linewise.
        adapter.execute([.beginSelection(linewise: true)])
        adapter.execute([.edit(.delete, .selection)])
        count += 1
        // New session: v in the cold window after an app switch (.unresolved) — filtered by the gate, so no note.
        adapter.execute([.beginSelection(linewise: false)], family: .unresolved)
        // d cuts the on-screen charwise selection — the stale linewise must not be recorded here.
        adapter.execute([.edit(.delete, .selection)])
        posted = []
        count += 1
        adapter.execute([.paste(before: false, count: 1)])

        // No memory, so it follows the heuristic (no trailing newline = charwise).
        #expect(
            keyCodes(of: posted) == [
                Int64(kVK_RightArrow), Int64(kVK_RightArrow),
                Int64(kVK_ANSI_V), Int64(kVK_ANSI_V),
            ])
    }

    /// A `.selection` edit that does not know the session wise leaves no memory — an edit arriving without a begin
    /// staying with the heuristic is the conservative direction (there is no basis to record).
    @Test("A selection edit arriving without a begin leaves no memory")
    func selectionEditWithoutSessionWiseLeavesNoMemory() {
        nonisolated(unsafe) var posted: [CGEvent] = []
        nonisolated(unsafe) var count = 7
        let adapter = makeAdapter(clipboard: .linewise, changeCount: { count }) {
            posted.append($0)
        }

        adapter.execute([.edit(.delete, .selection)])
        posted = []
        count += 1
        adapter.execute([.paste(before: false, count: 1)])

        // No memory, so it follows the heuristic (clipboard trailing newline = linewise).
        #expect(
            keyCodes(of: posted) == [
                Int64(kVK_RightArrow), Int64(kVK_RightArrow),
                Int64(kVK_RightArrow), Int64(kVK_RightArrow),
                Int64(kVK_LeftArrow), Int64(kVK_LeftArrow),
                Int64(kVK_ANSI_V), Int64(kVK_ANSI_V),
            ])
    }

    /// At line end Vim's cursor is **on** the last character, so "after the cursor" is the current caret position —
    /// emitting `→` would saturate to the next line start and the paste would cross the line (measured while
    /// dogfooding: `xp` at line end sent the character to the next line). The same line-end cursor model as edit refinement (edge 1).
    @Test("charwise p with a proven line end emits only Cmd-V, without the → prefix")
    func charwisePasteAtProvenLineEndDropsPrefix() {
        nonisolated(unsafe) var posted: [CGEvent] = []
        // Document "ab\ncd", caret 2 = end of the first line (after b, before the newline).
        let adapter = makeAdapter(
            clipboard: .charwise,
            reader: FocusedTextReader { _ in focusedText("ab\ncd", caret: 2) }
        ) { posted.append($0) }

        adapter.execute([.paste(before: false, count: 1)], processID: 1)

        #expect(keyCodes(of: posted) == [Int64(kVK_ANSI_V), Int64(kVK_ANSI_V)])
    }

    /// Mid-line it stays as today even when proven — the line-end branch is the only refinement.
    @Test("charwise p mid-line keeps the → prefix")
    func charwisePasteMidLineKeepsPrefix() {
        nonisolated(unsafe) var posted: [CGEvent] = []
        let adapter = makeAdapter(
            clipboard: .charwise,
            reader: FocusedTextReader { _ in focusedText("ab\ncd", caret: 1) }
        ) { posted.append($0) }

        adapter.execute([.paste(before: false, count: 1)], processID: 1)

        #expect(
            keyCodes(of: posted) == [
                Int64(kVK_RightArrow), Int64(kVK_RightArrow),
                Int64(kVK_ANSI_V), Int64(kVK_ANSI_V),
            ])
    }

    /// charwise `3p` — the position prefix goes out **only once** and only `Cmd-V` repeats. If the prefix repeated,
    /// the second paste would land one position further each time.
    @Test("charwise 3p is 1 → stroke followed by 3 Cmd-V strokes")
    func charwisePasteRepeatsOnlyTheCommandKey() {
        nonisolated(unsafe) var posted: [CGEvent] = []
        let adapter = makeAdapter(clipboard: .charwise) { posted.append($0) }

        adapter.execute([.paste(before: false, count: 3)])

        #expect(
            keyCodes(of: posted) == [
                Int64(kVK_RightArrow), Int64(kVK_RightArrow),
                Int64(kVK_ANSI_V), Int64(kVK_ANSI_V),
                Int64(kVK_ANSI_V), Int64(kVK_ANSI_V),
                Int64(kVK_ANSI_V), Int64(kVK_ANSI_V),
            ])
        // If Shift leaked into the `→` prefix it would become a selection, and the following `Cmd-V` would overwrite it.
        #expect(posted.prefix(2).allSatisfy { $0.flags.isEmpty })
        #expect(posted.dropFirst(2).allSatisfy { $0.flags == .maskCommand })
    }

    /// linewise `p` — move to the next line start in 3 strokes, then paste. The trailing `Cmd-←` is an idempotent
    /// corrector for the `→` saturation on the last line.
    @Test("linewise p is Cmd-→, →, Cmd-← followed by Cmd-V")
    func linewisePasteNormalizesToNextLineStart() {
        nonisolated(unsafe) var posted: [CGEvent] = []
        let adapter = makeAdapter(clipboard: .linewise) { posted.append($0) }

        adapter.execute([.paste(before: false, count: 1)])

        #expect(
            keyCodes(of: posted) == [
                Int64(kVK_RightArrow), Int64(kVK_RightArrow),
                Int64(kVK_RightArrow), Int64(kVK_RightArrow),
                Int64(kVK_LeftArrow), Int64(kVK_LeftArrow),
                Int64(kVK_ANSI_V), Int64(kVK_ANSI_V),
            ])
        #expect(posted.prefix(2).allSatisfy { $0.flags == .maskCommand })
        #expect(posted.dropFirst(2).prefix(2).allSatisfy { $0.flags.isEmpty })
        #expect(posted.suffix(4).allSatisfy { $0.flags == .maskCommand })
    }

    /// linewise `P` pastes right at the line start — the clipboard ends with a newline, so the current line is pushed down.
    @Test("linewise P is Cmd-← followed by Cmd-V")
    func linewisePasteBeforePostsLineStartThenPaste() {
        nonisolated(unsafe) var posted: [CGEvent] = []
        let adapter = makeAdapter(clipboard: .linewise) { posted.append($0) }

        adapter.execute([.paste(before: true, count: 1)])

        #expect(
            keyCodes(of: posted) == [
                Int64(kVK_LeftArrow), Int64(kVK_LeftArrow),
                Int64(kVK_ANSI_V), Int64(kVK_ANSI_V),
            ])
        #expect(posted.allSatisfy { $0.flags == .maskCommand })
        #expect(posted.allSatisfy { SyntheticEventMarker.isMarked($0) })
    }

    /// Edit wiring — the sequence the mapper emits goes out as pairs in the same order. `dd` is 3 strokes: move to
    /// the line start → extend the selection down → cut.
    @Test("Edit actions are posted per the mapper sequence")
    func editProducesMappedSequence() {
        nonisolated(unsafe) var posted: [CGEvent] = []
        let adapter = makeAdapter { posted.append($0) }

        adapter.execute([.edit(.delete, .line(count: 1))])

        #expect(
            keyCodes(of: posted) == [
                Int64(kVK_LeftArrow), Int64(kVK_LeftArrow),
                Int64(kVK_DownArrow), Int64(kVK_DownArrow),
                Int64(kVK_ANSI_X), Int64(kVK_ANSI_X),
            ])
        #expect(posted.map(\.type) == [.keyDown, .keyUp, .keyDown, .keyUp, .keyDown, .keyUp])
        // Shift rides only on the selection extension — leaked into the prefix or the operator key, the range would be off.
        #expect(posted.prefix(2).allSatisfy { !$0.flags.contains(.maskShift) })
        #expect(posted.dropFirst(2).prefix(2).allSatisfy { $0.flags.contains(.maskShift) })
        #expect(posted.suffix(2).allSatisfy { $0.flags == .maskCommand })
    }

    /// Even a supported `.edit` must post nothing at all when its range is unsupported — if only half went out,
    /// it would stop after just making a selection.
    @Test("An edit with an unsupported range posts 0 events")
    func unsupportedEditRangePostsNothing() {
        nonisolated(unsafe) var posted: [CGEvent] = []
        let adapter = makeAdapter { posted.append($0) }

        adapter.execute([.edit(.delete, .textObject(.pair(.paren, .around)))])

        #expect(posted.isEmpty)
    }

    @Test("Events emitted by an edit carry the synthetic marker too")
    func editedEventsAreMarked() {
        nonisolated(unsafe) var posted: [CGEvent] = []
        let adapter = makeAdapter { posted.append($0) }

        adapter.execute([.edit(.yank, .motion(.wordForward, count: 1))])

        #expect(!posted.isEmpty)
        #expect(posted.allSatisfy { SyntheticEventMarker.isMarked($0) })
    }

    @Test("An empty action sequence posts nothing")
    func emptyActionsPostNothing() {
        nonisolated(unsafe) var posted: [CGEvent] = []
        let adapter = makeAdapter { posted.append($0) }

        adapter.execute([])

        #expect(posted.isEmpty)
    }

    /// Multi-stroke motion — each stroke comes out as a keyDown+keyUp pair in mapping order.
    /// If pairs are broken or the order is mixed, the combination lands somewhere else.
    @Test("A multi-stroke motion posts per-stroke pairs in order")
    func multiStrokeMotionPostsPairsInOrder() {
        nonisolated(unsafe) var posted: [CGEvent] = []
        let adapter = makeAdapter { posted.append($0) }

        adapter.execute([.move(.wordForward)])

        #expect(posted.map(\.type) == [.keyDown, .keyUp, .keyDown, .keyUp, .keyDown, .keyUp])
        #expect(
            keyCodes(of: posted) == [
                Int64(kVK_RightArrow), Int64(kVK_RightArrow),
                Int64(kVK_RightArrow), Int64(kVK_RightArrow),
                Int64(kVK_LeftArrow), Int64(kVK_LeftArrow),
            ])
        #expect(posted.allSatisfy { $0.flags.contains(.maskAlternate) })
    }

    /// Visual `y` regression guard — the engine emits `.edit(.yank, .selection)` and `clearSelection` as **two
    /// actions**. The collapse is owned by `clearSelection`, so `←` must go out **exactly once**.
    /// If both emitted it, the caret would move one more position past the range start.
    @Test("Visual y emits ← only once after Cmd-C")
    func visualYankThenClearPostsCopyThenSingleLeft() {
        nonisolated(unsafe) var posted: [CGEvent] = []
        let adapter = makeAdapter { posted.append($0) }

        adapter.execute([.edit(.yank, .selection), .clearSelection])

        #expect(
            keyCodes(of: posted) == [
                Int64(kVK_ANSI_C), Int64(kVK_ANSI_C),
                Int64(kVK_LeftArrow), Int64(kVK_LeftArrow),
            ])
        #expect(posted.prefix(2).allSatisfy { $0.flags == .maskCommand })
        // The collapse `←` is a bare key — with a modifier it would go somewhere other than the range start.
        #expect(posted.suffix(2).allSatisfy { $0.flags.isDisjoint(with: .maskCommand) })
    }

    /// Entering `v` is not a no-post — Vim's charwise Visual is inclusive, so the cursor character must already be
    /// taken; only then does `←` find a selection to collapse on exit, leaving the caret in place.
    @Test("Entering v selects the cursor character with 1 Shift-→ stroke")
    func charwiseEntrySelectsOneCharacter() {
        nonisolated(unsafe) var posted: [CGEvent] = []
        let adapter = makeAdapter { posted.append($0) }

        adapter.execute([.beginSelection(linewise: false)])

        #expect(keyCodes(of: posted) == [Int64(kVK_RightArrow), Int64(kVK_RightArrow)])
        #expect(posted.allSatisfy { $0.flags.contains(.maskShift) })
    }

    /// Visual session wiring — after entering `V`, the `j` extension follows the mapper sequence.
    @Test("A Visual session is posted per the mapper sequence")
    func visualSessionProducesMappedSequence() {
        nonisolated(unsafe) var posted: [CGEvent] = []
        let adapter = makeAdapter { posted.append($0) }

        adapter.execute([.beginSelection(linewise: true), .extendSelection(.lineDown)])

        #expect(
            keyCodes(of: posted) == [
                Int64(kVK_LeftArrow), Int64(kVK_LeftArrow),
                Int64(kVK_DownArrow), Int64(kVK_DownArrow),
                Int64(kVK_DownArrow), Int64(kVK_DownArrow),
            ])
        // Only the `Cmd-←` of the entry is not a selection — the rest is all selection extension, so it carries Shift.
        #expect(posted.prefix(2).allSatisfy { $0.flags == .maskCommand })
        #expect(posted.dropFirst(2).allSatisfy { $0.flags.contains(.maskShift) })
        #expect(posted.allSatisfy { SyntheticEventMarker.isMarked($0) })
    }

    /// Marker invariant — every event the adapter emits goes through `ActionExecutor`, so it is marked.
    /// An unmarked synthetic event would be reinterpreted by the tap, causing an infinite loop.
    @Test("Every posted event carries the synthetic marker")
    func everyPostedEventIsMarked() {
        nonisolated(unsafe) var posted: [CGEvent] = []
        let adapter = makeAdapter { posted.append($0) }

        adapter.execute([.move(.documentEnd), .move(.charLeft)])

        #expect(posted.count == 4)
        #expect(posted.allSatisfy { SyntheticEventMarker.isMarked($0) })
    }
}

/// Does the execution abort latch actually cut off posting in the adapter?
///
/// The collector seam (`ActionExecutor(postEvent:)`) plays two roles — it counts what went out and
/// **raises the abort signal at the same time**. That is how the real situation "aborted after posting started"
/// is reproduced headless (on a real machine, the kill switch or a new key takes that role).
struct KeyboardAdapterAbortTests {
    /// The next key arrived between dispatch and execution — not a single event may go out.
    @Test("An execution already pushed out posts nothing")
    func supersededRunPostsNothing() {
        nonisolated(unsafe) var posted: [CGEvent] = []
        let adapter = makeAdapter { posted.append($0) }

        adapter.execute(Array(repeating: .move(.charLeft), count: 20), isCurrent: { false })

        #expect(posted.isEmpty)
    }

    /// The core contract of a burst — once the abort signal is raised, **the remainder is not posted**. The first chunk
    /// has already gone out, so it is not 0, but it must fall far short of the full amount (50 strokes = 100 events).
    @Test("After an abort the remaining chunks are not posted")
    func abortDiscardsRemainingChunks() {
        nonisolated(unsafe) var posted: [CGEvent] = []
        let adapter = makeAdapter { posted.append($0) }

        // As soon as even one event goes out, treat it as pushed out.
        adapter.execute(
            Array(repeating: .move(.charLeft), count: 50), isCurrent: { posted.isEmpty })

        #expect(!posted.isEmpty, "the first chunk goes out without delay")
        #expect(posted.count < 100, "the remainder was discarded")
    }

    /// Atomic group constraint A — never cut between the `[.edit(.yank, .selection), .clearSelection]` that Visual `y`
    /// emits. If cut, **a live selection carries over into Normal**, and `x` (`Shift-→, Cmd-X`) in that
    /// state cuts out the whole selection.
    ///
    /// Pads with motions so the chunk boundary lands exactly in the middle of the pair, then aborts at the first event.
    @Test("No abort between yank(selection) and clearSelection")
    func selectionYankAndClearAreNeverSplit() {
        nonisolated(unsafe) var posted: [CGEvent] = []
        let adapter = makeAdapter { posted.append($0) }

        let actions: [VimAction] =
            Array(repeating: .move(.charLeft), count: 7)
            + [.edit(.yank, .selection), .clearSelection]

        adapter.execute(actions, isCurrent: { posted.isEmpty })

        // All 9 strokes = 18 events. Had the pair been split, it would have been cut at `Cmd-C`, giving 16.
        #expect(posted.count == 18)
        #expect(keyCodes(of: posted).suffix(2) == [Int64(kVK_LeftArrow), Int64(kVK_LeftArrow)])
        #expect(posted.suffix(2).allSatisfy { $0.flags.isDisjoint(with: .maskCommand) })
    }

    /// The control group for the test above — in a batch without the lock it really is cut at the same point.
    /// (Without it, "the pair was not split" could not be told from "there was nothing to cut in the first place".)
    @Test("Between actions without the lock, it is cut at the same point")
    func unlockedBoundaryDoesSplit() {
        nonisolated(unsafe) var posted: [CGEvent] = []
        let adapter = makeAdapter { posted.append($0) }

        adapter.execute(
            Array(repeating: .move(.charLeft), count: 9), isCurrent: { posted.isEmpty })

        #expect(posted.count < 18)
    }

    /// Atomic group constraint B — `.paste` multiplies its count inside **1** action, so the action itself must
    /// be split to be cut. But `prefix + first Cmd-V` is one unit: if only the prefix went out before the cut,
    /// it would be a silent misbehavior that moves only the caret without pasting.
    @Test("paste is cut internally, but the prefix and the first Cmd-V go out together")
    func pasteSplitsInsideButKeepsPrefixWithFirstPaste() {
        nonisolated(unsafe) var posted: [CGEvent] = []
        let adapter = makeAdapter { posted.append($0) }

        adapter.execute([.paste(before: false, count: 20)], isCurrent: { posted.isEmpty })

        let codes = keyCodes(of: posted)
        #expect(codes.prefix(4) == [
            Int64(kVK_RightArrow), Int64(kVK_RightArrow),  // charwise prefix
            Int64(kVK_ANSI_V), Int64(kVK_ANSI_V),  // first paste — same chunk
        ])
        let pastes = codes.filter { $0 == Int64(kVK_ANSI_V) }.count / 2
        #expect(pastes >= 1, "the prefix never goes out without a paste")
        #expect(pastes < 20, "the remaining Cmd-V strokes were discarded")
    }

    /// An abort decides only **whether** to post, never the content — without an abort, exactly the same sequence
    /// comes out as before chunking (chunks neither shuffle the order nor drop events).
    @Test("Without an abort everything goes out in order, regardless of chunking")
    func uninterruptedRunPostsEverythingInOrder() {
        nonisolated(unsafe) var posted: [CGEvent] = []
        let adapter = makeAdapter { posted.append($0) }

        adapter.execute(Array(repeating: .move(.charLeft), count: 20))

        #expect(posted.count == 40)
        #expect(keyCodes(of: posted).allSatisfy { $0 == Int64(kVK_LeftArrow) })
        #expect(posted.allSatisfy { SyntheticEventMarker.isMarked($0) })
    }

    /// The contract on where to recheck — **right before posting** (after pacing). If the check came before the sleep,
    /// one more chunk would go out even after invalidation; on a real machine this was proven as a one-chunk-wide order
    /// reversal where those arrows interleaved with the new user key. Letting only the entry check pass and being pushed
    /// out at the first flush's recheck, the old batch must post 16 events and the current one 0.
    @Test("Pushed out right before posting, that chunk does not go out either")
    func chunkInvalidatedRightBeforePostIsDiscarded() {
        nonisolated(unsafe) var posted: [CGEvent] = []
        let adapter = makeAdapter { posted.append($0) }

        nonisolated(unsafe) var checks = 0
        adapter.execute(
            Array(repeating: .move(.charLeft), count: 20),
            isCurrent: {
                checks += 1
                return checks == 1
            })

        #expect(posted.isEmpty)
    }
}

/// Edit group pacing — **only single-chunk (≤8 strokes) edit groups** are posted with spacing between strokes.
///
/// The meaning of the operator (`Cmd-X`/`Cmd-C`) depends on the landing of the preceding selection stroke, and Notion
/// handled the operator before the selection landed in a zero-gap burst, making "`Cmd-C` without a selection = copy
/// the whole block" (measured while dogfooding `y$` — `20260831_stroke-pacing-scope.md`).
struct KeyboardAdapterEditPacingTests {
    /// The boundary reuses the chunk width (8) — count bursts (`500x` = a single 501-stroke group) stay outside pacing,
    /// per the "keep count burst timing as is" constraint.
    @Test(
        "The edit group pacing boundary is the chunk width",
        arguments: [(2, true), (3, true), (8, true), (9, false), (501, false)])
    func editGroupPacedBoundary(_ strokeCount: Int, _ paced: Bool) {
        #expect(KeyboardAdapter.editGroupPaced(strokeCount: strokeCount) == paced)
    }

    /// Wiring check — if only the check were true and posting took the general path, it would be dead code. The
    /// inter-stroke sleep of pacing is a **guaranteed lower bound**, so a lower-bound assertion on elapsed time is stable
    /// (a slow machine just takes longer). `y$` = `[Shift-Cmd-→, Cmd-C, ←]` 3 strokes → 2 gaps ≥ 10ms.
    @Test("The y$ edit group is posted with pacing")
    func lineEndYankPostsPaced() {
        nonisolated(unsafe) var posted: [CGEvent] = []
        let adapter = makeAdapter { posted.append($0) }

        let elapsed = ContinuousClock().measure {
            adapter.execute([.edit(.yank, .motion(.lineEnd, count: 1))])
        }

        #expect(
            keyCodes(of: posted) == [
                Int64(kVK_RightArrow), Int64(kVK_RightArrow),
                Int64(kVK_ANSI_C), Int64(kVK_ANSI_C),
                Int64(kVK_LeftArrow), Int64(kVK_LeftArrow),
            ])
        #expect(elapsed >= .milliseconds(10))
    }
}

/// Element family gate — what the adapter filters out based on the family the resolver reported.
///
/// Filtering is not sequence diversification: `.textField` blocks only `o`/`O`, and `.nonText` blocks only edits,
/// Visual and command delegation — **motions and scrolling are still posted**. Blocking everything, after the engine
/// has already swallowed the key, would make the skip a total no-op rather than a return to native behavior,
/// killing Finder list navigation and Chrome page scrolling.
struct KeyboardAdapterElementFamilyTests {
    /// The two actions that survive on non-text. Arrows flow harmlessly even outside text.
    @Test(
        "Motions and scrolling are posted on non-text too",
        arguments: [VimAction.move(.lineDown), .scroll(.halfPage, forward: true)] as [VimAction])
    func nonTextStillPostsArrowOnlyActions(_ action: VimAction) {
        nonisolated(unsafe) var posted: [CGEvent] = []
        let adapter = makeAdapter { posted.append($0) }

        adapter.execute([action], family: .nonText)

        #expect(!posted.isEmpty, "\(action)")
        #expect(posted.allSatisfy { $0.flags.isEmpty }, "only arrows, so no modifier keys ride along")
    }

    /// In Finder `p` pastes files and `u` undoes file operations — the motivation for filtering.
    /// `.edit` emits `Cmd-X` (= move files) on a live selection, so it is in the same class.
    @Test(
        "On non-text, edits, Visual and command delegation post not a single event",
        arguments: [
            VimAction.edit(.delete, .line(count: 1)),
            .edit(.yank, .selection),
            .beginSelection(linewise: false),
            .extendSelection(.wordForward),
            .clearSelection,
            .openLine(above: false),
            .paste(before: false, count: 1),
            .undo,
            .redo,
        ] as [VimAction])
    func nonTextFiltersEditingAndCommands(_ action: VimAction) {
        nonisolated(unsafe) var posted: [CGEvent] = []
        let adapter = makeAdapter { posted.append($0) }

        adapter.execute([action], family: .nonText)

        #expect(posted.isEmpty, "\(action)")
    }

    /// The only thing filtered in a TextField is `o`/`O` — `Return` is usually submit, which cannot be undone.
    @Test(
        "Only o and O are filtered in a TextField",
        arguments: [VimAction.openLine(above: false), .openLine(above: true)] as [VimAction])
    func textFieldFiltersOpenLine(_ action: VimAction) {
        nonisolated(unsafe) var posted: [CGEvent] = []
        let adapter = makeAdapter { posted.append($0) }

        adapter.execute([action], family: .textField)

        #expect(posted.isEmpty, "\(action)")
    }

    /// **Intended convergence** — pins at the adapter layer too the decision not to build TextField-only edit
    /// sequences. The mapper-layer pin is
    /// in `EditKeyMapperTests`.
    @Test(
        "The rest of the TextField vocabulary emits the same events as TextArea",
        arguments: [
            VimAction.edit(.delete, .line(count: 1)),
            .edit(.change, .motion(.wordForward, count: 1)),
            .beginSelection(linewise: true),
            .paste(before: false, count: 1),
            .undo,
        ] as [VimAction])
    func textFieldMatchesTextAreaElsewhere(_ action: VimAction) {
        nonisolated(unsafe) var fromTextArea: [CGEvent] = []
        nonisolated(unsafe) var fromTextField: [CGEvent] = []
        makeAdapter { fromTextArea.append($0) }.execute([action], family: .textArea)
        makeAdapter { fromTextField.append($0) }.execute([action], family: .textField)

        #expect(!fromTextArea.isEmpty, "\(action)")
        #expect(keyCodes(of: fromTextField) == keyCodes(of: fromTextArea), "\(action)")
    }

    /// The **unsettled window** right after an app switch sides with `.nonText` — emitting risky vocabulary while the
    /// element is still unknown goes wrong in the measured direction (`u` right after TextEdit→Finder reached Finder as
    /// `Cmd-Z`, `20260801_element-family-resolution.md`).
    @Test(
        "In the unsettled window, edits, Visual and command delegation post not a single event",
        arguments: [
            VimAction.edit(.delete, .line(count: 1)),
            .edit(.yank, .selection),
            .beginSelection(linewise: false),
            .extendSelection(.wordForward),
            .clearSelection,
            .openLine(above: false),
            .paste(before: false, count: 1),
            .undo,
            .redo,
        ] as [VimAction])
    func unresolvedFiltersEditingAndCommands(_ action: VimAction) {
        nonisolated(unsafe) var posted: [CGEvent] = []
        let adapter = makeAdapter { posted.append($0) }

        adapter.execute([action], family: .unresolved)

        #expect(posted.isEmpty, "\(action)")
    }

    /// The unsettled window **does not block motions and scrolling too**. The window opens about every 20ms right after an
    /// app switch, so blocking arrows here would drop the first movement on every app switch — a perceptible breakage.
    @Test(
        "Motions and scrolling are posted in the unsettled window too",
        arguments: [VimAction.move(.lineDown), .scroll(.halfPage, forward: true)] as [VimAction])
    func unresolvedStillPostsArrowOnlyActions(_ action: VimAction) {
        nonisolated(unsafe) var fromUnresolved: [CGEvent] = []
        nonisolated(unsafe) var fromTextArea: [CGEvent] = []
        makeAdapter { fromUnresolved.append($0) }.execute([action], family: .unresolved)
        makeAdapter { fromTextArea.append($0) }.execute([action], family: .textArea)

        #expect(!fromUnresolved.isEmpty, "\(action)")
        #expect(keyCodes(of: fromUnresolved) == keyCodes(of: fromTextArea), "\(action)")
    }

    /// **The contract that the gate comes before side effects.** If the gate came after, an edit that was never
    /// posted would be remembered by `recordEdit`, polluting the wise of the next `p`.
    /// Observed through the fact that `recordEdit` reads the injected `changeCount`.
    @Test("A non-text edit leaves no paste-wise memory")
    func nonTextEditDoesNotRecordPasteWise() {
        nonisolated(unsafe) var changeCountReads = 0
        nonisolated(unsafe) var posted: [CGEvent] = []
        let adapter = makeAdapter(
            changeCount: {
                changeCountReads += 1
                return 0
            }, collecting: { posted.append($0) })

        adapter.execute([.edit(.delete, .line(count: 1))], family: .nonText)
        #expect(changeCountReads == 0, "the gate comes before the memory")

        // Control group: the same action does leave a memory in a TextArea (confirms the observation means works).
        adapter.execute([.edit(.delete, .line(count: 1))], family: .textArea)
        #expect(changeCountReads == 1)
    }
}

/// force-text family — a `keyboard_family: force_text` profile substitutes `.textArea` for the effective family of
/// keyboard execution (bypassing element detection — the user's instruction "do not trust this app's role report",
/// architecture `keyboard-adapter.md`). This is the keyboard-only axis of the contract that the filtering gate, the mapper
/// call and the hybrid delegated part all see the same substituted value — the AX side
/// (`usesAXWrite` keeps the original family) is pinned by `KeyboardAdapterForceTextAXTests`.
struct KeyboardAdapterForceTextTests {
    private let forceText = ResolvedProfile(AppProfile(keyboardFamily: .forceText))

    /// The filtering gate sees the substituted value — even with a non-text or unsettled report, edits go out as the
    /// TextArea sequence (the user's instruction overrides the `.unresolved` window too — taken literally).
    @Test(
        "force-text: edits are posted even for the non-text and unsettled families",
        arguments: [ElementFamily.nonText, .unresolved])
    func forceTextPostsEditsOnNonText(_ family: ElementFamily) {
        nonisolated(unsafe) var fromForceText: [CGEvent] = []
        nonisolated(unsafe) var fromTextArea: [CGEvent] = []
        makeAdapter { fromForceText.append($0) }
            .execute([.edit(.delete, .line(count: 1))], family: family, profile: forceText)
        makeAdapter { fromTextArea.append($0) }
            .execute([.edit(.delete, .line(count: 1))], family: .textArea)

        #expect(!fromForceText.isEmpty)
        #expect(keyCodes(of: fromForceText) == keyCodes(of: fromTextArea), "always the TextArea sequence")
    }

    /// The substitution also bypasses the openLine filtering of `.textField` (`Return` = submit) — force-text does not
    /// trust that role report at all.
    @Test("force-text: o is posted even with a TextField report")
    func forceTextPostsOpenLineOnTextField() {
        nonisolated(unsafe) var fromForceText: [CGEvent] = []
        nonisolated(unsafe) var fromTextArea: [CGEvent] = []
        makeAdapter { fromForceText.append($0) }
            .execute([.openLine(above: false)], family: .textField, profile: forceText)
        makeAdapter { fromTextArea.append($0) }
            .execute([.openLine(above: false)], family: .textArea)

        #expect(!fromForceText.isEmpty)
        #expect(keyCodes(of: fromForceText) == keyCodes(of: fromTextArea))
    }

    /// An explicit `key_mapping` (same as the default) stays as is — substitution fires only for `force_text`.
    @Test("The default key_mapping keeps the non-text filtering")
    func keyMappingKeepsFilterGate() {
        nonisolated(unsafe) var posted: [CGEvent] = []
        let profile = ResolvedProfile(AppProfile(keyboardFamily: .keyMapping))
        makeAdapter { posted.append($0) }
            .execute([.edit(.delete, .line(count: 1))], family: .nonText, profile: profile)

        #expect(posted.isEmpty)
    }
}

/// Non-QWERTY layout gate — actions that synthesize ANSI character keycodes (`Cmd-Z/X/C/V`) are held back,
/// and actions that use only arrows and Return pass (the `20260801` layout guard decision).
struct KeyboardAdapterLayoutGateTests {
    @Test("Non-QWERTY: edit, paste, undo and redo are not posted")
    func nonQwertyBlocksLetterCommandActions() {
        nonisolated(unsafe) var posted: [CGEvent] = []
        let adapter = makeAdapter(qwertyCommandKeys: { false }, collecting: { posted.append($0) })

        adapter.execute([
            .edit(.delete, .line(count: 1)),
            .edit(.yank, .selection),
            .paste(before: false, count: 1),
            .undo,
            .redo,
        ])

        #expect(posted.isEmpty)
    }

    @Test("Non-QWERTY: motions, scrolling, openLine and selection are posted as is")
    func nonQwertyKeepsLayoutIndependentActions() {
        nonisolated(unsafe) var posted: [CGEvent] = []
        let adapter = makeAdapter(qwertyCommandKeys: { false }, collecting: { posted.append($0) })

        adapter.execute([
            .move(.lineDown),
            .scroll(.halfPage, forward: true),
            .openLine(above: false),
            .beginSelection(linewise: false),
            .clearSelection,
        ])

        #expect(!posted.isEmpty)
        // Only arrows, Return and Cmd-arrows — not a single ANSI character keycode goes out.
        let letterCodes: Set<Int64> = [
            Int64(kVK_ANSI_Z), Int64(kVK_ANSI_X), Int64(kVK_ANSI_C), Int64(kVK_ANSI_V),
        ]
        #expect(keyCodes(of: posted).allSatisfy { !letterCodes.contains($0) })
    }

    /// The gate comes before side effects — pins the same contract as the filtering gate's
    /// `nonTextEditDoesNotRecordPasteWise`, on the layout axis.
    @Test("A non-QWERTY edit leaves no paste-wise memory")
    func nonQwertyEditDoesNotRecordPasteWise() {
        nonisolated(unsafe) var changeCountReads = 0
        let adapter = makeAdapter(
            changeCount: {
                changeCountReads += 1
                return 0
            },
            qwertyCommandKeys: { false },
            collecting: { _ in })

        adapter.execute([.edit(.delete, .line(count: 1))])

        #expect(changeCountReads == 0, "the gate comes before the memory")
    }

    @Test("Back on QWERTY the same actions are posted again (re-checked per action)")
    func layoutIsReconsultedPerExecution() {
        nonisolated(unsafe) var posted: [CGEvent] = []
        nonisolated(unsafe) var qwerty = false
        let adapter = makeAdapter(
            qwertyCommandKeys: { qwerty }, collecting: { posted.append($0) })

        adapter.execute([.undo])
        #expect(posted.isEmpty)

        qwerty = true
        adapter.execute([.undo])
        #expect(keyCodes(of: posted) == [Int64(kVK_ANSI_Z), Int64(kVK_ANSI_Z)])
    }

    // MARK: Reverse lookup substitution (`20260806_non-qwerty-command-key-handling.md`)

    /// Measured AZERTY table — only z moves to the W position (13); x/c/v are the same as QWERTY.
    private static let azertyCodes: [Character: CGKeyCode] = [
        "z": 13, "x": 7, "c": 8, "v": 9,
    ]

    /// Measured Dvorak table — all 4 keys rearranged.
    private static let dvorakCodes: [Character: CGKeyCode] = [
        "z": 44, "x": 11, "c": 34, "v": 47,
    ]

    @Test("Non-QWERTY + reverse lookup succeeds: undo and redo are posted with substituted keycodes (flags preserved)")
    func reverseLookupRewritesUndoRedo() {
        nonisolated(unsafe) var posted: [CGEvent] = []
        let adapter = makeAdapter(
            qwertyCommandKeys: { false }, commandKeyCodes: { Self.azertyCodes },
            collecting: { posted.append($0) })

        adapter.execute([.undo])
        #expect(keyCodes(of: posted) == [13, 13])
        #expect(posted.allSatisfy { $0.flags.contains(.maskCommand) })
        #expect(posted.allSatisfy { !$0.flags.contains(.maskShift) })

        // redo adds Shift to the same z keycode — why there is no separate shifted reverse lookup.
        posted.removeAll()
        adapter.execute([.redo])
        #expect(keyCodes(of: posted) == [13, 13])
        #expect(posted.allSatisfy { $0.flags.contains(.maskCommand) })
        #expect(posted.allSatisfy { $0.flags.contains(.maskShift) })
    }

    @Test("Non-QWERTY + reverse lookup succeeds: only the command keys of edit and paste are substituted, arrows stay")
    func reverseLookupRewritesEditAndPasteCommandKeysOnly() {
        nonisolated(unsafe) var posted: [CGEvent] = []
        let adapter = makeAdapter(
            qwertyCommandKeys: { false }, commandKeyCodes: { Self.dvorakCodes },
            collecting: { posted.append($0) })

        // delete = `Shift-→, Cmd-X` — the arrow (124) is untouched and only X (7) becomes 11.
        adapter.execute([.edit(.delete, .motion(.charRight, count: 1))])
        #expect(keyCodes(of: posted) == [Int64(kVK_RightArrow), Int64(kVK_RightArrow), 11, 11])

        // yank(.selection) = 1 `Cmd-C` stroke — C (8) becomes 34.
        posted.removeAll()
        adapter.execute([.edit(.yank, .selection)])
        #expect(keyCodes(of: posted) == [34, 34])

        // charwise p = `→` prefix + `Cmd-V` — V (9) becomes 47.
        posted.removeAll()
        adapter.execute([.paste(before: false, count: 1)])
        #expect(keyCodes(of: posted) == [Int64(kVK_RightArrow), Int64(kVK_RightArrow), 47, 47])
    }

    @Test("Partial reverse lookup: only actions needing a missing character are held back (per-action check)")
    func partialLookupBlocksOnlyActionsNeedingMissingCharacter() {
        nonisolated(unsafe) var posted: [CGEvent] = []
        // A table that found only z — undo/redo survive, and delete, which needs x, is held back.
        let adapter = makeAdapter(
            qwertyCommandKeys: { false }, commandKeyCodes: { ["z": 13] },
            collecting: { posted.append($0) })

        adapter.execute([.edit(.delete, .line(count: 1))])
        #expect(posted.isEmpty)

        adapter.execute([.undo])
        #expect(keyCodes(of: posted) == [13, 13])
    }

    @Test("An edit held back by a partial reverse lookup leaves no paste-wise memory")
    func partialLookupBlockedEditDoesNotRecordPasteWise() {
        nonisolated(unsafe) var changeCountReads = 0
        let adapter = makeAdapter(
            changeCount: {
                changeCountReads += 1
                return 0
            },
            qwertyCommandKeys: { false }, commandKeyCodes: { ["z": 13] },
            collecting: { _ in })

        adapter.execute([.edit(.delete, .line(count: 1))])

        #expect(changeCountReads == 0, "the gate comes before the memory")
    }

    @Test("On QWERTY substitution is skipped entirely (current bytes identical even with a different table)")
    func qwertySkipsRewriteEntirely() {
        nonisolated(unsafe) var posted: [CGEvent] = []
        // Even with Dvorak values in the table, it is not read on QWERTY — skipping it proves the bytes are identical to today.
        let adapter = makeAdapter(
            qwertyCommandKeys: { true }, commandKeyCodes: { Self.dvorakCodes },
            collecting: { posted.append($0) })

        adapter.execute([.undo, .edit(.yank, .selection)])

        #expect(
            keyCodes(of: posted) == [
                Int64(kVK_ANSI_Z), Int64(kVK_ANSI_Z), Int64(kVK_ANSI_C), Int64(kVK_ANSI_C),
            ])
    }
}

/// Pins the safety premise of substitution right before posting — the logical ANSI command keycodes (6/7/8/9 = Z/X/C/V)
/// appear only in the command strokes of actions that synthesize character command keys (`.edit`, `.paste`, `.undo`, `.redo`).
/// This sweeps every other mapper output (all motion vocabulary, Visual sessions, openLine, scrolling) for the absence of
/// these keycodes — if it breaks, substitution would change strokes that are not command keys, so a new vocabulary that
/// synthesizes character keys must extend this test and the gate (`requiredCommandCharacters`) together. The profile
/// stroke vocabulary (`ConfigKey`) has no character keys at the type level.
struct LogicalCommandKeyCodeExclusivityTests {
    private static let commandKeyCodes: Set<CGKeyCode> = [
        CGKeyCode(kVK_ANSI_Z), CGKeyCode(kVK_ANSI_X),
        CGKeyCode(kVK_ANSI_C), CGKeyCode(kVK_ANSI_V),
    ]

    @Test("No command keycodes in any motion mapper vocabulary")
    func motionSequencesCarryNoCommandKeyCodes() {
        for motion in Motion.allCases {
            let strokes = MotionKeyMapper.keyStrokes(for: motion) ?? []
            #expect(
                strokes.allSatisfy { !Self.commandKeyCodes.contains($0.keyCode) },
                "\(motion)")
        }
    }

    @Test("No command keycodes in any Visual session mapper vocabulary")
    func visualSequencesCarryNoCommandKeyCodes() {
        var actions: [VimAction] = [
            .beginSelection(linewise: false), .beginSelection(linewise: true),
            .switchSelectionWise(linewise: false), .switchSelectionWise(linewise: true),
            .clearSelection,
        ]
        actions += Motion.allCases.map { .extendSelection($0) }
        for action in actions {
            let strokes = VisualKeyMapper.keyStrokes(for: action, family: .textArea) ?? []
            #expect(
                strokes.allSatisfy { !Self.commandKeyCodes.contains($0.keyCode) },
                "\(action)")
        }
    }

    @Test("No command keycodes in openLine and scroll sequences")
    func delegationSequencesCarryNoCommandKeyCodes() {
        let actions: [VimAction] = [
            .openLine(above: false), .openLine(above: true),
            .scroll(.halfPage, forward: true), .scroll(.halfPage, forward: false),
            .scroll(.fullPage, forward: true), .scroll(.fullPage, forward: false),
        ]
        for action in actions {
            let strokes = CommandKeyMapper.keyStrokes(for: action, family: .textArea) ?? []
            #expect(
                strokes.allSatisfy { !Self.commandKeyCodes.contains($0.keyCode) },
                "\(action)")
        }
    }
}

/// The reader seam around the caret — its consumers are three places: the `.edit` branch of `mapping` (**range predicate** —
/// asks only for ranges listed in the table), the Visual session branch (**session predicate** — establishment and
/// self-verification ask), and the `.paste` branch (line-end proof for charwise `p`). Scrolling is not here — it reads
/// a separate primitive (`ViewportReader`, `KeyboardAdapterViewportTests`).
/// Three things are pinned here: who reads (and how many times), whether execution happens even when the read fails
/// (the fallback contract), and whether posting stops when the read proves zero-width saturation.
///
/// The read count is pinned because of cost — one read takes 7ms on Notion and multiplies by the number of actions.
/// If AX calls quietly start where refinement gains nothing, that much turns straight into latency.
struct KeyboardAdapterFocusedTextTests {
    /// Sweeps representative vocabulary — filtering, the layout gate and side-effect paths are different actions,
    /// so consumption attached to any one of them is caught.
    ///
    /// **There must be a `.motion` range edit** — without it the fallback contract test below would pass vacuously,
    /// going through none of the new consumption paths.
    private static let vocabulary: [VimAction] = [
        .move(.wordForward),
        .edit(.delete, .motion(.charRight, count: 1)),
        .edit(.delete, .line(count: 1)),
        .edit(.delete, .linewiseMotion(.lineUp, count: 1)),
        .edit(.delete, .linewiseMotion(.documentStart, count: 1)),
        .edit(.delete, .textObject(.word(.inner))),
        .beginSelection(linewise: false),
        .edit(.yank, .selection),
        .clearSelection,
        .openLine(above: false),
        .paste(before: false, count: 1),
        .undo,
        .scroll(.halfPage, forward: true),
    ]

    /// A read with the caret at the end (offset 5) of the document `"ab\ncd"` — line end, so it is where `x` picks up the newline.
    private static let atDocumentEnd = FocusedText(
        selection: NSRange(location: 5, length: 0), characterCount: 5,
        window: "ab\ncd", windowRange: NSRange(location: 0, length: 5))

    /// The first line (offset 1) of the same document — where `dk` has no line to go up to.
    private static let onFirstLine = FocusedText(
        selection: NSRange(location: 1, length: 0), characterCount: 5,
        window: "ab\ncd", windowRange: NSRange(location: 0, length: 5))

    /// The stateless sequence of `x` without refinement — `Shift-→` then `Cmd-X` (2 events per stroke, keyDown+keyUp).
    private static let charDeleteKeyCodes = [
        Int64(kVK_RightArrow), Int64(kVK_RightArrow), Int64(kVK_ANSI_X), Int64(kVK_ANSI_X),
    ]

    @Test("Only ranges listed in the table and Visual sessions read — the rest of the vocabulary makes 0 round trips")
    func onlyTabulatedRangeEditsConsultTheReader() {
        nonisolated(unsafe) var reads = 0
        let reader = FocusedTextReader { _ in
            reads += 1
            return nil
        }

        makeAdapter(reader: reader, collecting: { _ in }).execute(Self.vocabulary, processID: 42)

        #expect(
            reads == 6,
            """
            Edits are the four `x`, `dk`, `dgg`, `diw` (range predicate), Visual is the one `v` entry (session predicate — \
            the establishment read is a round trip even when it fails), and paste is the one charwise `p` (line-end proof). \
            `dd` and `dj` do not ask, `clearSelection` only discards so it does not read, and with a stateless \
            session an extension would not have read either. Scrolling reads the viewport reader, not this \
            reader — it does not count toward the 6 here.
            """)
    }

    /// The snapshot is built **fresh per action** — an earlier action in the same burst moves the caret, so inheriting
    /// the earlier action's read would check against a stale offset. (The memo **within** one action is pinned by
    /// `FocusedTextSnapshotTests`.)
    @Test("Each action reads afresh — it does not inherit the earlier action's value")
    func theSnapshotIsRebuiltPerAction() {
        nonisolated(unsafe) var reads = 0
        let reader = FocusedTextReader { _ in
            reads += 1
            return nil
        }

        makeAdapter(reader: reader, collecting: { _ in })
            .execute(
                [
                    .edit(.delete, .motion(.charRight, count: 1)),
                    .edit(.delete, .motion(.charRight, count: 1)),
                ], processID: 42)

        #expect(reads == 2)
    }

    /// With no app to read (pid `nil`), the reader is not called at all — it takes the same fallback as a failure.
    @Test("Without a pid the reader is not called")
    func missingProcessIDSkipsTheRead() {
        nonisolated(unsafe) var reads = 0
        let reader = FocusedTextReader { _ in
            reads += 1
            return nil
        }

        makeAdapter(reader: reader, collecting: { _ in }).execute(Self.vocabulary)

        #expect(reads == 0)
    }

    /// **The core of invalid refinement** — when the read proves a combination that is a no-op in Vim, the whole action
    /// is skipped. `dk` on the first line is that spot: the current sequence extends downward with `↑` saturated at the
    /// document start, **deleting the line below** (accepted edge 2 — the one that looked most like a bug).
    @Test("`dk` on the first line is not posted — invalid as in Vim")
    func suppressesTheEditWhenTheReadProvesItInvalid() {
        nonisolated(unsafe) var suppressed: [CGEvent] = []
        nonisolated(unsafe) var changeCountReads = 0
        makeAdapter(
            changeCount: {
                changeCountReads += 1
                return 0
            },
            reader: FocusedTextReader { _ in Self.onFirstLine },
            collecting: { suppressed.append($0) }
        ).execute([.edit(.delete, .linewiseMotion(.lineUp, count: 1))], processID: 42)

        #expect(suppressed.isEmpty, "the selection strokes do not go out either — the whole action is skipped")
        // A linewise edit that was not posted leaves no paste-wise memory either — otherwise the next `p` would be
        // misjudged as linewise (the same rule as the profile disable skip).
        #expect(changeCountReads == 0)

        // Without a read the same action is today's stateless sequence — and the memory remains.
        nonisolated(unsafe) var fallback: [CGEvent] = []
        makeAdapter(
            changeCount: {
                changeCountReads += 1
                return 0
            }, reader: FocusedTextReader { _ in nil }, collecting: { fallback.append($0) }
        ).execute([.edit(.delete, .linewiseMotion(.lineUp, count: 1))], processID: 42)

        #expect(!fallback.isEmpty)
        #expect(changeCountReads == 1)
    }

    /// **The core of reassembly** — `x` at line end deletes the last character as in Vim instead of picking up the
    /// newline (accepted edge 1). The document end is the special case of line end, so it is the same spot — this
    /// reassembly overrides session 1's "`x` at document end is a no-op" suppression.
    @Test("`x` at line end deletes the one character to the left — direction reassembly")
    func reassemblesTheSelectionAtTheLineEnd() {
        nonisolated(unsafe) var posted: [CGEvent] = []
        makeAdapter(
            reader: FocusedTextReader { _ in Self.atDocumentEnd }, collecting: { posted.append($0) }
        ).execute([.edit(.delete, .motion(.charRight, count: 1))], processID: 42)

        #expect(
            keyCodes(of: posted) == [
                Int64(kVK_LeftArrow), Int64(kVK_LeftArrow), Int64(kVK_ANSI_X), Int64(kVK_ANSI_X),
            ])
        // It is not just the direction that changes — it must be a **selection**. Without Shift only the caret moves,
        // and the following `Cmd-X` hits an empty selection (the refinement would instead create edge 5).
        #expect(posted.prefix(2).allSatisfy { $0.flags.contains(.maskShift) })

        // Without a read it is today's stateless sequence (`Shift-→`, `Cmd-X`).
        nonisolated(unsafe) var fallback: [CGEvent] = []
        makeAdapter(reader: FocusedTextReader { _ in nil }, collecting: { fallback.append($0) })
            .execute([.edit(.delete, .motion(.charRight, count: 1))], processID: 42)

        #expect(keyCodes(of: fallback) == Self.charDeleteKeyCodes)
    }

    /// On the last line, the leading `↓` of `dgg` saturates to the line end and drops the last line (accepted edge 4).
    /// The refinement changes only the prefix, to the "from the line end upward" that `cgg` already uses.
    @Test("`dgg` on the last line selects upward from the line end")
    func reassemblesTheDocumentStartPrefixOnTheLastLine() {
        nonisolated(unsafe) var posted: [CGEvent] = []
        makeAdapter(
            reader: FocusedTextReader { _ in Self.atDocumentEnd }, collecting: { posted.append($0) }
        ).execute([.edit(.delete, .linewiseMotion(.documentStart, count: 1))], processID: 42)

        #expect(
            keyCodes(of: posted) == [
                Int64(kVK_RightArrow), Int64(kVK_RightArrow),  // Cmd-→ (line end)
                Int64(kVK_UpArrow), Int64(kVK_UpArrow),  // Shift-Cmd-↑ (select up to the document start)
                Int64(kVK_ANSI_X), Int64(kVK_ANSI_X),
            ])
        #expect(posted.prefix(2).allSatisfy { !$0.flags.contains(.maskShift) }, "the prefix is a movement")
        #expect(posted.dropFirst(2).prefix(2).allSatisfy { $0.flags.contains(.maskShift) })
    }

    /// In the middle of the document nothing is suppressed — suppression happens only where it is proven.
    @Test("`x` in the middle of the document goes out as is")
    func doesNotSuppressAwayFromTheBoundary() {
        let midDocument = FocusedText(
            selection: NSRange(location: 1, length: 0), characterCount: 5,
            window: "ab\ncd", windowRange: NSRange(location: 0, length: 5))

        nonisolated(unsafe) var posted: [CGEvent] = []
        makeAdapter(
            reader: FocusedTextReader { _ in midDocument }, collecting: { posted.append($0) }
        ).execute([.edit(.delete, .motion(.charRight, count: 1))], processID: 42)

        #expect(keyCodes(of: posted) == Self.charDeleteKeyCodes)
    }

    /// **Fallback contract**: whether the read fails or succeeds, only the refinement differs and execution happens — if
    /// the sequence changed on the failure path, it would be the worst regression, "read failure = no-op" (Slack and
    /// VS Code do not expose the focused element, so that path is constant there).
    ///
    /// The sample is **the middle of the document**, so no vocabulary is refined. It is also a tripwire:
    /// the window (19 characters) falls short of `characterCount` (40), so a shoddy check like "no newline on the right
    /// means line end" turns red here by swallowing `x`, not even `d$`. A newline is placed in the window so that
    /// `dk`'s "lines above" is actually counted for the same reason — if it could not be counted, this vocabulary would
    /// not go through the refinement path and the check would be vacuous.
    @Test("The same stateless sequence goes out whether the read fails or succeeds")
    func sequencesAreIdenticalRegardlessOfReadOutcome() {
        let sample = FocusedText(
            selection: NSRange(location: 6, length: 0), characterCount: 40,
            window: "the\nquick brown fox", windowRange: NSRange(location: 0, length: 19))

        nonisolated(unsafe) var succeeded: [CGEvent] = []
        makeAdapter(reader: FocusedTextReader { _ in sample }, collecting: { succeeded.append($0) })
            .execute(Self.vocabulary, processID: 42)

        nonisolated(unsafe) var failed: [CGEvent] = []
        makeAdapter(reader: FocusedTextReader { _ in nil }, collecting: { failed.append($0) })
            .execute(Self.vocabulary, processID: 42)

        // No app to read at all (pid nil) is on the same side — it cannot be told from a failure.
        nonisolated(unsafe) var noProcess: [CGEvent] = []
        makeAdapter(reader: FocusedTextReader { _ in sample }, collecting: { noProcess.append($0) })
            .execute(Self.vocabulary)

        #expect(!succeeded.isEmpty)
        #expect(keyCodes(of: succeeded) == keyCodes(of: failed))
        #expect(keyCodes(of: succeeded) == keyCodes(of: noProcess))
        #expect(succeeded.map(\.flags) == failed.map(\.flags))
    }
}

/// The viewport reader seam (M5 PR-C2 ②) — its consumer is **one place**, the `.scroll` branch of `mapping`.
/// Three things are pinned here too: who reads (only scrolling — and only when the profile has no explicit value for
/// that extent), how many times (**once per execute** — viewport height does not change during a burst, so its lifetime
/// differs from the per-action contract of `FocusedTextSnapshot`), and the failure fallback (byte-identical 15/30 —
/// it gives up only the refinement and still posts).
struct KeyboardAdapterViewportTests {
    private static func profile(half: Int? = nil, full: Int? = nil) -> ResolvedProfile {
        ResolvedProfile(AppProfile(halfPageLines: half, fullPageLines: full))
    }

    @Test("Ctrl-d with viewport 40 — 20 ↓ strokes, no modifiers")
    func halfPageUsesViewportLines() {
        nonisolated(unsafe) var posted: [CGEvent] = []
        makeAdapter(viewport: ViewportReader { _ in 40 }, collecting: { posted.append($0) })
            .execute([.scroll(.halfPage, forward: true)], processID: 42)

        #expect(posted.count == 20 * 2, "20 strokes × keyDown+keyUp")
        #expect(keyCodes(of: posted).allSatisfy { $0 == Int64(kVK_DownArrow) })
        #expect(
            posted.allSatisfy {
                $0.flags.isDisjoint(with: [.maskAlternate, .maskCommand, .maskControl, .maskShift])
            })
    }

    /// The first rung of the priority ladder — an explicit profile value does not **beat** AX, it skips the read
    /// altogether (the `scrollConsultsViewport` predicate). Independent per extent: with only half explicit, full still reads.
    @Test("An explicit profile extent does not read the viewport — independent per extent")
    func explicitProfileExtentSkipsTheRead() {
        nonisolated(unsafe) var reads = 0
        nonisolated(unsafe) var posted: [CGEvent] = []
        let adapter = makeAdapter(
            viewport: ViewportReader { _ in
                reads += 1
                return 40
            }, collecting: { posted.append($0) })

        adapter.execute(
            [.scroll(.halfPage, forward: true)], profile: Self.profile(half: 5), processID: 42)
        #expect(reads == 0, "half explicit — read skipped")
        #expect(posted.count == 5 * 2, "the explicit value 5 wins")

        posted.removeAll()
        adapter.execute(
            [.scroll(.fullPage, forward: true)], profile: Self.profile(half: 5), processID: 42)
        #expect(reads == 1, "full not explicit — reads")
        #expect(posted.count == 38 * 2, "full = viewport 40 − 2")
    }

    @Test("Without a pid the reader is not called and the constant fallback is posted")
    func missingProcessIDSkipsTheRead() {
        nonisolated(unsafe) var reads = 0
        nonisolated(unsafe) var posted: [CGEvent] = []
        makeAdapter(
            viewport: ViewportReader { _ in
                reads += 1
                return 40
            }, collecting: { posted.append($0) }
        ).execute([.scroll(.halfPage, forward: true)])

        #expect(reads == 0)
        #expect(posted.count == 15 * 2, "fallback = code constant 15")
    }

    /// The byte-identical contract of the stateless fallback — a read failure must not kill scrolling.
    @Test("A read failure posts byte-identical to the 15/30 constants")
    func failedReadFallsBackToConstants() {
        nonisolated(unsafe) var failed: [CGEvent] = []
        makeAdapter(viewport: ViewportReader { _ in nil }, collecting: { failed.append($0) })
            .execute(
                [.scroll(.halfPage, forward: true), .scroll(.fullPage, forward: false)],
                processID: 42)

        nonisolated(unsafe) var noRead: [CGEvent] = []
        makeAdapter(collecting: { noRead.append($0) })
            .execute([.scroll(.halfPage, forward: true), .scroll(.fullPage, forward: false)])

        #expect(failed.count == (15 + 30) * 2)
        #expect(keyCodes(of: failed) == keyCodes(of: noRead))
        #expect(failed.map(\.flags) == noRead.map(\.flags))
    }

    /// The engine duplicates `3Ctrl-f` into 3 actions — reading per action would only multiply cost with zero accuracy
    /// gain (worst case on a timeout app 33×50ms), so the viewport snapshot is once per execute.
    @Test("The viewport is read once per execute — not multiplied by the number of actions")
    func viewportIsReadOncePerExecute() {
        nonisolated(unsafe) var reads = 0
        nonisolated(unsafe) var posted: [CGEvent] = []
        makeAdapter(
            viewport: ViewportReader { _ in
                reads += 1
                return 40
            }, collecting: { posted.append($0) }
        ).execute(
            [.scroll(.halfPage, forward: true), .scroll(.halfPage, forward: true)], processID: 42)

        #expect(reads == 1)
        #expect(posted.count == 20 * 2 * 2, "both actions are refined with the same read")
    }

    /// Separate primitive contract — if scrolling started touching the reader around the caret (`FocusedTextReader`),
    /// the `reads == 6` round-trip pin would quietly collapse.
    @Test("Scrolling does not call the reader around the caret")
    func scrollDoesNotTouchTheFocusedTextReader() {
        nonisolated(unsafe) var focusedReads = 0
        nonisolated(unsafe) var viewportReads = 0
        makeAdapter(
            reader: FocusedTextReader { _ in
                focusedReads += 1
                return nil
            },
            viewport: ViewportReader { _ in
                viewportReads += 1
                return 40
            }, collecting: { _ in }
        ).execute([.scroll(.fullPage, forward: true)], processID: 42)

        #expect(focusedReads == 0)
        #expect(viewportReads == 1)
    }
}

/// End-to-end wiring of the Visual anchor state (M5 PR-C1) — pins that establishment, self-verification, `vh` re-anchoring
/// and discarding actually mesh on the `execute` path. The pure logic golden is in
/// `VisualAnchorMappingTests`; the focus here is the session predicate (who reads when) and the state lifetime.
struct KeyboardAdapterVisualAnchorTests {
    /// A caret at offset 4 of the document `"ab\ncde"` (before `d` — **column 1**, so `h` is valid) —
    /// the read right before entering `v`. Blocking re-anchoring for a column-0 anchor is owned by the mapper golden.
    private static let caretAtFour = FocusedText(
        selection: NSRange(location: 4, length: 0), characterCount: 6,
        window: "ab\ncde", windowRange: NSRange(location: 0, length: 6))

    /// The entry-form selection `[4, 5)` made by the `Shift-→` of the `v` entry — the read of an action during the session.
    private static let entrySelection = FocusedText(
        selection: NSRange(location: 4, length: 1), characterCount: 6,
        window: "ab\ncde", windowRange: NSRange(location: 0, length: 6))

    /// A reader that returns prepared values in call order — once they run out, it repeats the last value.
    /// (It expresses the chain across `execute` calls with one reader; which read it is, is itself the assertion.)
    private static func sequencedReader(
        _ responses: [FocusedText?], reads: @escaping @Sendable () -> Void = {}
    ) -> FocusedTextReader {
        nonisolated(unsafe) var call = 0
        return FocusedTextReader { _ in
            reads()
            defer { call += 1 }
            return call < responses.count ? responses[call] : responses.last ?? nil
        }
    }

    @Test("vh — after the entry is established, the re-anchor sequence is posted")
    func entryThenCharLeftReanchors() {
        nonisolated(unsafe) var posted: [CGEvent] = []
        let tracker = VisualAnchorTracker()
        makeAdapter(
            reader: Self.sequencedReader([Self.caretAtFour, Self.entrySelection]),
            visualAnchor: tracker, collecting: { posted.append($0) }
        ).execute(
            [.beginSelection(linewise: false), .extendSelection(.charLeft)], processID: 42)

        #expect(
            keyCodes(of: posted) == [
                Int64(kVK_RightArrow), Int64(kVK_RightArrow),  // Shift-→ (entry)
                Int64(kVK_RightArrow), Int64(kVK_RightArrow),  // → (collapse to the right end A+1)
                Int64(kVK_LeftArrow), Int64(kVK_LeftArrow),  // Shift-←
                Int64(kVK_LeftArrow), Int64(kVK_LeftArrow),  // Shift-←
            ])
        #expect(posted.prefix(2).allSatisfy { $0.flags.contains(.maskShift) })
        // The re-anchor prefix `→` is a **collapse** — with Shift it would extend instead of collapse.
        #expect(
            posted.dropFirst(2).prefix(2).allSatisfy { !$0.flags.contains(.maskShift) },
            "the → prefix has no Shift")
        #expect(posted.suffix(4).allSatisfy { $0.flags.contains(.maskShift) }, "the re-extension is a selection")
        // The state remains with its side flipped — the next backward uncorrected single stroke stands on this.
        #expect(tracker.current?.side == .right)
        #expect(tracker.current?.pinnedEnd == 5)
    }

    /// A count is repeated actions — only the first `h` re-anchors (3 strokes), the rest are backward form at 1 stroke each.
    /// It is the same even if the reader keeps returning the entry-form `[3, 4)` (a stale read): after re-anchoring the
    /// check looks only at the anchor-side end (right, 4), so a stale focus side does not throw it off.
    @Test("3h — 1 re-anchor then uncorrected single strokes, same with a stale read")
    func repeatedCharLeftReanchorsOnce() {
        nonisolated(unsafe) var posted: [CGEvent] = []
        makeAdapter(
            reader: Self.sequencedReader([Self.caretAtFour, Self.entrySelection]),
            collecting: { posted.append($0) }
        ).execute(
            [
                .beginSelection(linewise: false),
                .extendSelection(.charLeft), .extendSelection(.charLeft),
                .extendSelection(.charLeft),
            ], processID: 42)

        // 1 entry stroke + 3 re-anchor strokes + 1 backward + 1 backward = 6 strokes (12 events).
        #expect(posted.count == 12)
        #expect(
            keyCodes(of: posted.suffix(4)) == [
                Int64(kVK_LeftArrow), Int64(kVK_LeftArrow),
                Int64(kVK_LeftArrow), Int64(kVK_LeftArrow),
            ])
        #expect(posted.suffix(4).allSatisfy { $0.flags.contains(.maskShift) })
    }

    /// A read whose anchor-side end is off = the screen differs from the state (mouse, app lag) — from that action on
    /// it is the stateless fallback and the state is discarded. **Actions after the discard do not read at all** —
    /// confirming the session predicate that without state there is nothing to verify.
    @Test("Verification failure — demotion to fallback + discard, then 0 reads")
    func validationFailureFallsBackAndDiscards() {
        let drifted = FocusedText(
            selection: NSRange(location: 1, length: 2), characterCount: 6,
            window: "ab\ncde", windowRange: NSRange(location: 0, length: 6))

        nonisolated(unsafe) var posted: [CGEvent] = []
        nonisolated(unsafe) var reads = 0
        makeAdapter(
            reader: Self.sequencedReader([Self.caretAtFour, drifted], reads: { reads += 1 }),
            collecting: { posted.append($0) }
        ).execute(
            [
                .beginSelection(linewise: false),
                .extendSelection(.charLeft), .extendSelection(.charLeft),
            ], processID: 42)

        // 1 entry Shift-→ stroke + 1 fallback Shift-← stroke + (no state) 1 fallback Shift-← stroke.
        #expect(
            keyCodes(of: posted) == [
                Int64(kVK_RightArrow), Int64(kVK_RightArrow),
                Int64(kVK_LeftArrow), Int64(kVK_LeftArrow),
                Int64(kVK_LeftArrow), Int64(kVK_LeftArrow),
            ])
        #expect(posted.allSatisfy { $0.flags.contains(.maskShift) })
        #expect(reads == 2, "1 entry establishment + 1 verification of the first extension — no reads after the discard")
    }

    @Test("pid mismatch — demotion to fallback + discard")
    func processIDMismatchFallsBackAndDiscards() {
        nonisolated(unsafe) var posted: [CGEvent] = []
        let tracker = VisualAnchorTracker()
        let adapter = makeAdapter(
            reader: Self.sequencedReader([Self.caretAtFour, Self.entrySelection]),
            visualAnchor: tracker, collecting: { posted.append($0) })

        adapter.execute([.beginSelection(linewise: false)], processID: 42)
        #expect(tracker.current != nil)

        // A read from another app arriving with the same session state — the user visited another app — discard + fallback.
        adapter.execute([.extendSelection(.charLeft)], processID: 43)

        #expect(keyCodes(of: posted.suffix(2)) == [Int64(kVK_LeftArrow), Int64(kVK_LeftArrow)])
        #expect(posted.suffix(2).allSatisfy { $0.flags.contains(.maskShift) })
        #expect(tracker.current == nil)
    }

    @Test("clearSelection — state discarded, later extensions fall back without reading")
    func clearSelectionDiscardsState() {
        nonisolated(unsafe) var posted: [CGEvent] = []
        nonisolated(unsafe) var reads = 0
        let tracker = VisualAnchorTracker()
        let adapter = makeAdapter(
            reader: Self.sequencedReader([Self.caretAtFour], reads: { reads += 1 }),
            visualAnchor: tracker, collecting: { posted.append($0) })

        adapter.execute([.beginSelection(linewise: false), .clearSelection], processID: 42)
        #expect(tracker.current == nil, "if exiting left session state behind, the next session would stand on a stale anchor")
        #expect(reads == 1, "clearSelection does not read — discarding needs no evidence")

        adapter.execute([.extendSelection(.charLeft)], processID: 42)
        #expect(keyCodes(of: posted.suffix(2)) == [Int64(kVK_LeftArrow), Int64(kVK_LeftArrow)])
        #expect(reads == 1, "without state, extensions do not read either")
    }

    /// The `v`→`V` fallback rounds only the focus, so state and screen diverge — the app anchor stays the same, so
    /// self-verification cannot catch it; discarding at post time is the contract. A switch whose refinement (⑥) could
    /// not stand because the read failed takes this fallback path.
    @Test("v→V fallback — posting as today, state discarded")
    func switchWiseFallbackDiscardsState() {
        nonisolated(unsafe) var posted: [CGEvent] = []
        let tracker = VisualAnchorTracker()
        makeAdapter(
            reader: Self.sequencedReader([Self.caretAtFour, nil]),
            visualAnchor: tracker, collecting: { posted.append($0) }
        ).execute(
            [.beginSelection(linewise: false), .switchSelectionWise(linewise: true)],
            processID: 42)

        // After the entry Shift-→, the fallback switch `Shift-↓, Shift-Cmd-←` as is.
        #expect(
            keyCodes(of: posted) == [
                Int64(kVK_RightArrow), Int64(kVK_RightArrow),
                Int64(kVK_DownArrow), Int64(kVK_DownArrow),
                Int64(kVK_LeftArrow), Int64(kVK_LeftArrow),
            ])
        #expect(tracker.current == nil)
    }

    @Test("Without a pid Visual does not read either — the sequence stays stateless")
    func missingProcessIDStaysStateless() {
        nonisolated(unsafe) var posted: [CGEvent] = []
        nonisolated(unsafe) var reads = 0
        makeAdapter(
            reader: Self.sequencedReader([Self.caretAtFour], reads: { reads += 1 }),
            collecting: { posted.append($0) }
        ).execute([.beginSelection(linewise: false), .extendSelection(.charLeft)])

        #expect(reads == 0)
        #expect(
            keyCodes(of: posted) == [
                Int64(kVK_RightArrow), Int64(kVK_RightArrow),
                Int64(kVK_LeftArrow), Int64(kVK_LeftArrow),
            ])
    }

    /// The state update happens **before** posting (when the mapping is settled), so if an abort drops the events, the
    /// re-anchored state remains over a screen that was not re-anchored — the entry-form selection `[A, A+1)` happens to
    /// match the new `pinnedEnd` (A+1), the one spot where self-verification passes falsely, so the drop path must
    /// discard the state.
    @Test("When an abort drops the events, the state is dropped with them")
    func abortedExecutionDiscardsState() {
        nonisolated(unsafe) var posted: [CGEvent] = []
        nonisolated(unsafe) var calls = 0
        let tracker = VisualAnchorTracker()
        makeAdapter(
            reader: Self.sequencedReader([Self.caretAtFour, Self.entrySelection]),
            visualAnchor: tracker, collecting: { posted.append($0) }
        ).execute(
            [.beginSelection(linewise: false), .extendSelection(.charLeft)], processID: 42,
            isCurrent: {
                // Let only the first check (entry guard) pass and cut at the check right before posting — this creates a
                // state where mapping and the state update are done but not a single event has gone out.
                calls += 1
                return calls == 1
            })

        #expect(posted.isEmpty)
        #expect(tracker.current == nil, "if an unposted re-anchor stayed in the state, the next h would erase the selection")
    }

    /// ⑤ end-to-end — a charwise motion in a `V` session is a no-post `.skipped`: not a single event goes out,
    /// and the state remains as is (screen unchanged = everything, distance included, stays valid).
    @Test("h in a V session is a no-post skip — the state is kept")
    func linewiseSessionCharwiseMotionSkipsWithoutPublishing() {
        // Caret 4 right before entering `V` → anchor line start 3. After entry, the selection is [3, 6).
        let linewiseSelection = FocusedText(
            selection: NSRange(location: 3, length: 3), characterCount: 6,
            window: "ab\ncde", windowRange: NSRange(location: 0, length: 6))

        nonisolated(unsafe) var posted: [CGEvent] = []
        let tracker = VisualAnchorTracker()
        makeAdapter(
            reader: Self.sequencedReader([Self.caretAtFour, linewiseSelection]),
            visualAnchor: tracker, collecting: { posted.append($0) }
        ).execute(
            [.beginSelection(linewise: true), .extendSelection(.charLeft)], processID: 42)

        // Only the 2 entry strokes `Cmd-←, Shift-↓` — `h` leaves the range unchanged in Vim, so no-post is the exact behavior.
        #expect(posted.count == 4)
        #expect(tracker.current?.wise == .linewise)
        #expect(tracker.current?.focusLineDistance == 0, "a no-post does not touch the state either")
    }

    /// ⑥ end-to-end — the `v`→`V` refinement posts a re-anchor and re-establishes the state as linewise.
    /// Unlike the fallback's `.discard` (test above), the session continues.
    @Test("v→V refinement — re-anchor posted + state re-established")
    func switchWiseRefinementReanchorsAndReestablishes() {
        nonisolated(unsafe) var posted: [CGEvent] = []
        let tracker = VisualAnchorTracker()
        makeAdapter(
            reader: Self.sequencedReader([Self.caretAtFour, Self.entrySelection]),
            visualAnchor: tracker, collecting: { posted.append($0) }
        ).execute(
            [.beginSelection(linewise: false), .switchSelectionWise(linewise: true)],
            processID: 42)

        // After the entry Shift-→, the re-anchor `←, Cmd-←, Shift-↓` — it takes the whole anchor line too.
        #expect(
            keyCodes(of: posted) == [
                Int64(kVK_RightArrow), Int64(kVK_RightArrow),
                Int64(kVK_LeftArrow), Int64(kVK_LeftArrow),
                Int64(kVK_LeftArrow), Int64(kVK_LeftArrow),
                Int64(kVK_DownArrow), Int64(kVK_DownArrow),
            ])
        #expect(tracker.current?.wise == .linewise)
        #expect(tracker.current?.pinnedEnd == 3)
        // The original caret is not kept — ⑦'s column approximation holds only in a session entered with `V`, so
        // `V`→`v` in a switched session stays an honest skip.
        #expect(tracker.current?.originalCaret == nil)
    }

    /// A read failure is not a discard — but the stateless extension is posted and moves the focus, so the
    /// linewise focus line distance alone must be narrowed to unknown. If the known value remained, the conditional
    /// `V`→`v` support (next session) would reselect wrongly with a stale distance.
    @Test("A linewise extension during a read failure narrows the line distance to unknown")
    func readFailureDuringLinewiseExtendUnknowsDistance() {
        let tracker = VisualAnchorTracker()
        makeAdapter(
            reader: Self.sequencedReader([Self.caretAtFour, nil]),
            visualAnchor: tracker, collecting: { _ in }
        ).execute(
            [.beginSelection(linewise: true), .extendSelection(.lineDown)], processID: 42)

        #expect(tracker.current != nil, "a read failure is not a discard trigger")
        #expect(tracker.current?.focusLineDistance == nil)
        #expect(tracker.current?.anchor == 3, "the anchor (line start) is unchanged — only the distance was narrowed")
    }
}
