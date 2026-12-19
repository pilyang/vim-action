//
//  ProfileOverrideMappingTests.swift
//  VimActionTests
//

import Carbon.HIToolbox
import CoreGraphics
import Testing
import VimActionConfig
import VimEngine
@testable import VimAction

/// Do profile overrides and disables propagate through the whole execution path — the core contract
/// of this design is that an override placed at the **single lookup point** of `MotionKeyMapper` is
/// followed automatically by edits (dG), Visual (vG), command prefixes (paste, o/O) and scroll.
///
/// The `.empty` default parameter can hide missing wiring (it still compiles), so propagation is
/// verified explicitly here, per consumer.

/// `ResolvedProfile` is only created by converting an `AppProfile` — the tests take the same path
/// so the conversion is exercised too.
private func makeProfile(
    motions: [Motion: ConfigOverride] = [:],
    actions: [ConfigAction: ConfigOverride] = [:],
    half: Int? = nil, full: Int? = nil
) -> ResolvedProfile {
    ResolvedProfile(
        AppProfile(
            halfPageLines: half, fullPageLines: full, motions: motions,
            actions: actions))
}

/// An override clearly distinct from the built-in mapping (Cmd-↓) — the single End key.
private let endOverride: [Motion: ConfigOverride] = [
    .documentEnd: .strokes([ConfigKeyStroke(.end)])
]
private let endKey = KeyStroke(kVK_End)
/// Slack's newline key — an action key override clearly distinct from the built-in `Return`.
private let shiftReturnConfig = ConfigKeyStroke(.return, [.shift])
private let shiftReturn = KeyStroke(kVK_Return, [.maskShift])
private let cut = KeyStroke(kVK_ANSI_X, [.maskCommand])

struct ProfileOverrideMappingTests {
    // MARK: Motion and selection — the single lookup point

    @Test("A motion override replaces the built-in mapping")
    func overrideReplacesBuiltInMapping() {
        #expect(
            MotionKeyMapper.keyStrokes(for: .documentEnd, profile: makeProfile(motions: endOverride))
                == [endKey])
        #expect(
            MotionKeyMapper.keyStrokes(for: .documentEnd)
                == [KeyStroke(kVK_DownArrow, [.maskCommand])], "without a profile the built-in mapping stands")
    }

    @Test("Selection extension adds Shift to an override sequence too")
    func selectionAddsShiftToOverride() {
        #expect(
            MotionKeyMapper.selectionStrokes(
                for: .documentEnd, profile: makeProfile(motions: endOverride))
                == [KeyStroke(kVK_End, [.maskShift])])
    }

    @Test("A disabled motion looks up as nil — the honest skip path")
    func disabledMotionReturnsNil() {
        let profile = makeProfile(motions: [.documentEnd: .disabled])
        #expect(MotionKeyMapper.keyStrokes(for: .documentEnd, profile: profile) == nil)
        #expect(MotionKeyMapper.selectionStrokes(for: .documentEnd, profile: profile) == nil)
    }

    // MARK: Edit and Visual — automatic propagation

    @Test("An edit composite (dG) follows the override")
    func editCompositeFollowsOverride() {
        let strokes = EditKeyMapper.keyStrokes(
            for: .delete, range: .linewiseMotion(.documentEnd, count: 1), family: .textArea,
            profile: makeProfile(motions: endOverride))
        // dG = line start + overridden documentEnd selection + Cmd-X
        #expect(
            strokes == [
                KeyStroke(kVK_LeftArrow, [.maskCommand]), KeyStroke(kVK_End, [.maskShift]), cut,
            ])
    }

    @Test("An edit using a disabled motion is nil as a whole — no partial sequence")
    func editWithDisabledMotionSkipsEntirely() {
        let profile = makeProfile(motions: [.documentEnd: .disabled])
        #expect(
            EditKeyMapper.keyStrokes(
                for: .delete, range: .linewiseMotion(.documentEnd, count: 1), family: .textArea,
                profile: profile) == nil)
    }

    /// yank's collapse (`←`) is a motion too — a `char_left` disable folds the whole yank.
    @Test("A char_left disable folds even yank's collapse")
    func disabledCharLeftFoldsYank() {
        let profile = makeProfile(motions: [.charLeft: .disabled])
        #expect(
            EditKeyMapper.keyStrokes(
                for: .yank, range: .motion(.wordForward, count: 1), family: .textArea,
                profile: profile) == nil)
    }

    @Test("Visual extension (vG) follows the override")
    func visualExtendFollowsOverride() {
        #expect(
            VisualKeyMapper.keyStrokes(
                for: .extendSelection(.documentEnd), family: .textArea,
                profile: makeProfile(motions: endOverride))
                == [KeyStroke(kVK_End, [.maskShift])])
        #expect(
            VisualKeyMapper.keyStrokes(
                for: .extendSelection(.documentEnd), family: .textArea,
                profile: makeProfile(motions: [.documentEnd: .disabled])) == nil)
    }

    // MARK: Command family — prefix propagation + scroll line counts

    @Test("scroll line count override — the default 15/30 remain code constants")
    func scrollLineCountOverride() {
        let overridden = CommandKeyMapper.keyStrokes(
            for: .scroll(.halfPage, forward: true), family: .textArea,
            profile: makeProfile(half: 5))
        #expect(overridden?.count == 5)
        #expect(overridden?.allSatisfy { $0 == KeyStroke(kVK_DownArrow) } == true)

        let defaultHalf = CommandKeyMapper.keyStrokes(
            for: .scroll(.halfPage, forward: true), family: .textArea)
        #expect(defaultHalf?.count == 15, "without an override, the code constant 15")

        let fullOverridden = CommandKeyMapper.keyStrokes(
            for: .scroll(.fullPage, forward: false), family: .textArea,
            profile: makeProfile(full: 7))
        #expect(fullOverridden?.count == 7)
    }

    @Test("scroll's repeated motion follows overrides and disables too")
    func scrollFollowsMotionOverride() {
        let profile = makeProfile(motions: [.lineDown: .disabled])
        #expect(
            CommandKeyMapper.keyStrokes(
                for: .scroll(.halfPage, forward: true), family: .textArea, profile: profile)
                == nil)
        #expect(
            CommandKeyMapper.keyStrokes(
                for: .scroll(.halfPage, forward: true), family: .textArea, profile: profile,
                viewportLines: 40) == nil, "viewport refinement cannot revive a disable either")
    }

    /// The first rung of the priority ladder (M5 PR-C2 ②) — **explicit profile value > AX viewport
    /// > code constant.** A value the user wrote always wins, even when a read value comes along.
    @Test("An explicit scroll profile value beats the read viewport value")
    func profileScrollBeatsViewport() {
        let strokes = CommandKeyMapper.keyStrokes(
            for: .scroll(.halfPage, forward: true), family: .textArea,
            profile: makeProfile(half: 5), viewportLines: 40)
        #expect(strokes?.count == 5)
    }

    /// The predicate is a code-side optimization of the ladder — an explicit extent would beat the AX value
    /// anyway, so the adapter skips the round trip altogether. **Independent per extent**: with only half
    /// explicit, full is still queried.
    @Test("scrollConsultsViewport — only explicit extents skip the query")
    func scrollConsultPredicateIsPerExtent() {
        #expect(CommandKeyMapper.scrollConsultsViewport(extent: .halfPage, profile: .empty))
        #expect(CommandKeyMapper.scrollConsultsViewport(extent: .fullPage, profile: .empty))

        let halfOnly = makeProfile(half: 12)
        #expect(!CommandKeyMapper.scrollConsultsViewport(extent: .halfPage, profile: halfOnly))
        #expect(CommandKeyMapper.scrollConsultsViewport(extent: .fullPage, profile: halfOnly))

        let both = makeProfile(half: 12, full: 24)
        #expect(!CommandKeyMapper.scrollConsultsViewport(extent: .fullPage, profile: both))
    }

    @Test("openLine (o)'s positioning prefix follows the override")
    func openLineFollowsOverride() {
        let strokes = CommandKeyMapper.keyStrokes(
            for: .openLine(above: false), family: .textArea,
            profile: makeProfile(motions: [.lineEnd: .strokes([ConfigKeyStroke(.end)])]))
        #expect(strokes == [endKey, KeyStroke(kVK_Return)])

        #expect(
            CommandKeyMapper.keyStrokes(
                for: .openLine(above: false), family: .textArea,
                profile: makeProfile(motions: [.lineEnd: .disabled])) == nil)
    }

    // MARK: Override of the action's own key — the motion prefix stays

    @Test("Only openLine's newline key is swapped — the motion still owns the o/O prefix")
    func openLineNewLineKeyOverride() {
        let profile = makeProfile(actions: [.openLine: .strokes([shiftReturnConfig])])

        #expect(
            CommandKeyMapper.keyStrokes(
                for: .openLine(above: false), family: .textArea, profile: profile)
                == [KeyStroke(kVK_RightArrow, [.maskCommand]), shiftReturn])
        // Keeping `O` from collapsing into `o` is why only its own key is replaced.
        #expect(
            CommandKeyMapper.keyStrokes(
                for: .openLine(above: true), family: .textArea, profile: profile)
                == [
                    KeyStroke(kVK_LeftArrow, [.maskCommand]), shiftReturn,
                    KeyStroke(kVK_UpArrow),
                ])
    }

    @Test("An action key override composes with a motion override")
    func actionKeyAndMotionOverrideCompose() {
        let profile = makeProfile(
            motions: [.lineEnd: .strokes([ConfigKeyStroke(.end)])],
            actions: [.openLine: .strokes([shiftReturnConfig])])

        #expect(
            CommandKeyMapper.keyStrokes(
                for: .openLine(above: false), family: .textArea, profile: profile)
                == [endKey, shiftReturn])
    }

    @Test("undo, redo and paste override their own keys too")
    func commandKeyOverrides() {
        let undo = makeProfile(actions: [.undo: .strokes([ConfigKeyStroke(.home)])])
        #expect(
            CommandKeyMapper.keyStrokes(for: .undo, family: .textArea, profile: undo)
                == [KeyStroke(kVK_Home)])

        let redo = makeProfile(actions: [.redo: .strokes([ConfigKeyStroke(.end)])])
        #expect(
            CommandKeyMapper.keyStrokes(for: .redo, family: .textArea, profile: redo)
                == [endKey])

        // Paste is a group repeated count times, so the override rides on each group.
        let paste = makeProfile(actions: [.paste: .strokes([shiftReturnConfig])])
        #expect(
            CommandKeyMapper.pasteStrokeGroups(
                before: true, count: 2, wise: .charwise, family: .textArea, profile: paste)
                == [[shiftReturn], [shiftReturn]])
    }

    @Test("If paste's prefix motion is disabled, the whole paste folds")
    func pastePrefixDisableFoldsPaste() {
        let profile = makeProfile(motions: [.charRight: .disabled])
        #expect(
            CommandKeyMapper.pasteStrokeGroups(
                before: false, count: 2, wise: .charwise, family: .textArea, profile: profile)
                == nil)
        #expect(
            CommandKeyMapper.pasteStrokeGroups(
                before: false, count: 2, wise: .charwise, family: .textArea) != nil,
            "without a profile it works as before")
    }
}

/// Adapter level — does a disable end as an **honest skip** with zero posts (the no-partial-post contract).
struct ProfileDisableAdapterTests {
    private func makeAdapter(
        changeCount: @escaping @Sendable () -> Int = { 0 },
        collecting posted: @escaping @Sendable (CGEvent) -> Void
    ) -> KeyboardAdapter {
        KeyboardAdapter(
            executor: ActionExecutor(postEvent: posted),
            pasteWise: PasteWiseResolver(readClipboard: { .charwise }, readChangeCount: changeCount),
            hasQwertyCommandKeys: { true })
    }

    @Test("An actions disable (scroll) posts not a single event")
    func disabledActionPostsNothing() {
        nonisolated(unsafe) var posted: [CGEvent] = []
        let adapter = makeAdapter { posted.append($0) }

        adapter.execute(
            [.scroll(.halfPage, forward: true)],
            profile: makeProfile(actions: [.scroll: .disabled]))
        #expect(posted.isEmpty)

        adapter.execute([.scroll(.halfPage, forward: true)])
        #expect(posted.count == 15 * 2, "without a profile it runs as before (keyDown + keyUp pairs)")
    }

    @Test("An edit using a disabled motion posts not a single event — no partial sequence")
    func disabledMotionInEditPostsNothing() {
        nonisolated(unsafe) var posted: [CGEvent] = []
        let adapter = makeAdapter { posted.append($0) }

        adapter.execute(
            [.edit(.delete, .linewiseMotion(.documentEnd, count: 1))],
            profile: makeProfile(motions: [.documentEnd: .disabled]))

        #expect(posted.isEmpty)
    }

    /// Pins the same contract as the two gates (`nonTextEditDoesNotRecordPasteWise`, non-QWERTY) on the
    /// profile axis — if a skipped edit left a record, a `p` after one external copy would be misjudged
    /// as linewise and paste at the start of the next line.
    @Test("A linewise edit skipped by a profile disable leaves no paste-wise record")
    func disabledEditDoesNotRecordPasteWise() {
        nonisolated(unsafe) var changeCountReads = 0
        nonisolated(unsafe) var posted: [CGEvent] = []
        let adapter = makeAdapter(
            changeCount: {
                changeCountReads += 1
                return 0
            }, collecting: { posted.append($0) })

        adapter.execute(
            [.edit(.delete, .line(count: 1))],
            profile: makeProfile(motions: [.lineStart: .disabled]))
        #expect(posted.isEmpty)
        #expect(changeCountReads == 0, "an edit whose skip is settled leaves no record")

        // Control: the same action without a profile does leave a record (confirms the observation works).
        adapter.execute([.edit(.delete, .line(count: 1))])
        #expect(changeCountReads == 1)
    }
}
