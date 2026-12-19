//
//  CommandKeyMapper.swift
//  VimAction
//

import Carbon.HIToolbox
import CoreGraphics
import VimEngine

/// Paste unit — corresponds to charwise/linewise of a Vim register.
///
/// v1 has no registers; the system clipboard is the unnamed register. For an edit we just posted we know
/// the wise (`PasteWiseResolver`), and **only content copied elsewhere** is inferred with the trailing
/// newline heuristic below (`20260806_paste-wise-resolution.md`).
nonisolated enum PasteWise: Equatable, Sendable {
    case charwise
    case linewise

    /// Clipboard text → wise. `nil` when there is no text to paste.
    ///
    /// Being a pure function separate from the `NSPasteboard` read is the point — the check is verified
    /// here with tables, and pasteboard access is handled by `Clipboard` on the adapter side.
    ///
    /// `isNewline` also catches `\r`, `\u{2028}` and others besides `\n` — intentionally. Whichever line
    /// terminator it ends with, the signal "copied linewise" is the same.
    init?(clipboardText text: String?) {
        guard let text, !text.isEmpty else { return nil }
        self = text.last?.isNewline == true ? .linewise : .charwise
    }
}

/// Actions of the native command delegation family → synthetic keystroke sequences.
/// A pure function like `MotionKeyMapper`, `EditKeyMapper` and `VisualKeyMapper`.
///
/// What the five actions this mapper handles (`o`/`O`, `p`/`P`, `u`, `Ctrl-r`, scroll) have in common is
/// that **they delegate directly to the app's native commands and keys** — unlike a motion's caret move or
/// an edit's "select, then operator", we do not assemble the meaning. So only the positioning prefix
/// reuses the motion mapping, and the end is always a single kind of command key.
///
/// A `nil` return is **unsupported** (skip + log). "Supported ⟹ non-empty sequence" is an invariant shared
/// by all four mappers, so having nothing to post is expressed only as `nil`.
nonisolated enum CommandKeyMapper {
    /// `.openLine` / `.undo` / `.redo` / `.scroll`. Paste needs the clipboard check, so it is split out
    /// into `pasteStrokeGroups(before:count:wise:family:profile:)`.
    ///
    /// Profile motion overrides and disables propagate here too, through the positioning prefix (`move`) —
    /// an action that uses a disabled motion as its prefix becomes `nil` as a whole (an honest skip).
    ///
    /// `viewportLines` is a refinement input consumed only by scroll (the same place as
    /// `EditKeyMapper.keyStrokes(text:)`) — with `nil` the current fallback ladder (profile → code constant)
    /// stays as is, so byte-identity is guaranteed, and since refinement never introduces a new `nil`, the
    /// adapter's two probes stay as they are.
    static func keyStrokes(
        for action: VimAction, family: ElementFamily, profile: ResolvedProfile = .empty,
        viewportLines: Int? = nil
    ) -> [KeyStroke]? {
        switch action {
        case .openLine(let above):
            // The family gate (`.textField` = `Return` submits) lives in the delegated part — the hybrid
            // swaps only the prefix and must pass the same gate.
            guard let delegated = openLineDelegatedStrokes(
                above: above, family: family, profile: profile)
            else { return nil }
            // The prefix is the line start/end motion, and the delegated part emits the newline and `O`'s
            // return — the hybrid swaps only the prefix for an AX caret write.
            guard let prefix = move(above ? .lineStart : .lineEnd, profile) else { return nil }
            return prefix + delegated

        case .undo:
            return profile.undoStrokes ?? [undoKey]

        case .redo:
            return profile.redoStrokes ?? [redoKey]

        case .scroll(let extent, let forward):
            // macOS has **no key primitive that moves the caret by one viewport**. PageUp/PageDown move only
            // the view and leave the caret behind, and since every key in the Vim layer is a motion, the next
            // key snaps the scroll right back (measured). Vim's `Ctrl-d`/`Ctrl-f` are really **cursor moves**,
            // so they are approximated with repeated arrows, and the read viewport refines the line count
            // (`20260730_scroll-arrow-repetition.md`).
            guard let line = move(forward ? .lineDown : .lineUp, profile) else { return nil }
            return repeated(line, lineCount(for: extent, profile, viewportLines))

        default:
            // Not switching exhaustively over `VimAction` is the contract.
            return nil
        }
    }

    /// `p`/`P` — the positioning prefix **only once**, and only `Cmd-V` repeats count times. After a paste
    /// the caret stays at the end of the inserted text, so repeated presses append in sequence.
    ///
    /// Unlike the other mappers, it emits the result **split into atomic groups**. `.paste` is the only
    /// action whose count multiplies within **one** action (`1000p` = 1,000 `Cmd-V` presses), so emitted in
    /// one piece the execution abort latch would have no gap to cut in. The only unsplittable part is
    /// `prefix + first Cmd-V` — if only the prefix were posted before a cut, it would be a silent misbehavior
    /// that "moves the caret without pasting". Each `Cmd-V` after that is independent, so wherever it is cut,
    /// the result is just "pasted fewer times".
    ///
    /// The mapping itself is unchanged — flattened, it is the same sequence as before.
    /// Whether this paste asks for the read around the caret — the predicate the adapter uses to decide
    /// whether to read (the same place as `EditKeyMapper.consultsFocusedText`). Only charwise `p` asks, to
    /// prove the line end; for `P` and linewise the prefix is exact without a read, so AX round trips stay at zero.
    static func pasteConsultsFocusedText(before: Bool, wise: PasteWise) -> Bool {
        !before && wise == .charwise
    }

    static func pasteStrokeGroups(
        before: Bool, count: Int, wise: PasteWise, family: ElementFamily,
        profile: ResolvedProfile = .empty, text: FocusedText? = nil
    ) -> [[KeyStroke]]? {
        guard
            let prefix = prefix(before: before, wise: wise, profile: profile, text: text),
            let groups = pasteDelegatedGroups(
                count: count, appendsLine: false, family: family, profile: profile)
        else { return nil }
        // The prefix goes at the very front of the first group — atomic group (3) (`prefix + first Cmd-V`).
        return [prefix + groups[0]] + groups.dropFirst()
    }

    /// The **delegated part of `p`/`P` minus the positioning prefix** — groups emitting `Cmd-V` count times.
    /// The hybrid (AX caret prefix) and the keyboard path using the same function is the same contract as
    /// `openLineDelegatedStrokes` (the `paste` and `new_line` overrides never diverge between the two paths).
    ///
    /// `appendsLine` is **linewise `p` on the last line (no trailing newline)** — a caret at the document end
    /// alone cannot create the separating newline, so the first group becomes `[Return, Cmd-V]` (an atomic
    /// group). Measured on TextEdit (document `alpha\nbravo`, clipboard `PASTE\n`): a caret at the next
    /// line's start + `Cmd-V` is exact; a caret at the document end + `Cmd-V` corrupts by merging into
    /// `alpha\nbravoPASTE\n`; a caret at the document end + `Return` + `Cmd-V` is positioned exactly and
    /// leaves one trailing newline (accepted). The newline goes through `newLine(profile)` for the same
    /// reason as `o`/`O` — the key that makes a line differs per app.
    ///
    /// **`appendsLine` is `nil` for `.textField` and when `open_line` is disabled** — a single-line field is
    /// always "a last line without a terminator", so linewise `p` always falls onto this path, and there
    /// `Return` usually submits (the same axis and grounds as the `.openLine` gate). When the caller falls
    /// back to delegation it is the current behavior (`P` regression), so there is no new risk.
    ///
    /// count means repeated `Cmd-V`, so undo is per count too. Folding by writing count copies of the text
    /// to the pasteboard and pasting once was rejected — it damages the user's clipboard and races with the
    /// app's asynchronous read.
    static func pasteDelegatedGroups(
        count: Int, appendsLine: Bool, family: ElementFamily, profile: ResolvedProfile = .empty
    ) -> [[KeyStroke]]? {
        // The engine only emits count 1 or more (0 is claimed first by the `0` motion rule). The guard
        // exists anyway because a prefix-only sequence is the silent misbehavior "moves the caret without pasting".
        guard count >= 1 else { return nil }
        let paste = profile.pasteStrokes ?? [pasteKey]
        guard appendsLine else { return [paste] + Array(repeating: paste, count: count - 1) }
        // Newline synthesis passes **the same two gates** as `o`/`O` — single-line fields (`Return` =
        // submit) and the `open_line` disable. Either way the caller falls back to delegation, which is the
        // current `P` regression.
        guard family != .textField, let newLine = newLine(profile) else { return nil }
        return [newLine + paste] + Array(repeating: paste, count: count - 1)
    }

    /// The prefix that moves the caret to the paste point. For `P` (before), the caret position in Vim is
    /// the insertion point itself, so charwise has no prefix. `nil` means the prefix motion is disabled in
    /// the profile — emitting only `Cmd-V` without the prefix would paste in the wrong place, so the whole
    /// paste is dropped.
    private static func prefix(
        before: Bool, wise: PasteWise, profile: ResolvedProfile, text: FocusedText?
    ) -> [KeyStroke]? {
        switch (wise, before) {
        case (.charwise, true):
            return []

        case (.charwise, false):
            // **When the line end is proven there is no prefix** — the Vim cursor cannot go past the line
            // end (it sits on the last character), so "after the cursor" is the current caret position. Emitting
            // `→` would saturate to the next line's start and the paste would cross the line (measured while
            // dogfooding — `xp` at a line end sent the character to the next line). It is the same line-end Vim
            // cursor model as edit refinement, and empty lines and the document end are covered by the same
            // check. A live selection cannot prove the starting point, so it is excluded (the common trigger
            // condition of the refinement table).
            if let text, text.selection.length == 0, text.isAtLineEnd { return [] }
            // The caret is **between** characters and Vim's cursor is **on** one, so "after the cursor character" is one to the right.
            return move(.charRight, profile)

        case (.linewise, true):
            return move(.lineStart, profile)

        case (.linewise, false):
            // To the next line's start. The trailing `Cmd-←` is an idempotent corrector — on inner lines the
            // caret is already at the line start, so it is a no-op, and **on the last line `→` saturates**, so
            // without it `Cmd-V` would append the content to the last line and leave a newline (corrupting
            // existing text). With the corrector the worst case is "`p` regresses to `P`" (one line up,
            // structure intact).
            // Rejected: with `Cmd-→, Return` + `Cmd-V`, the clipboard already ends with a newline, so every
            // linewise paste leaves an empty line and `Return`'s submit risk spreads to `p`. With `↓, Cmd-←`,
            // the behavior of `↓` on the last line differs even more between engines.
            guard let lineEnd = move(.lineEnd, profile),
                let charRight = move(.charRight, profile),
                let lineStart = move(.lineStart, profile)
            else { return nil }
            return lineEnd + charRight + lineStart
        }
    }

    /// The **delegated part of `o`/`O` minus the positioning prefix** — the newline, and for `O` the
    /// "return to the newly created empty line". The hybrid (AX caret prefix) and the keyboard path using
    /// **the same function** is the contract (the same place as `EditKeyMapper.operatorStrokes`): if the
    /// `.textField` gate and the `new_line` override diverged between the two paths, one of them would
    /// silently submit.
    ///
    /// `O` is "newline at line start → `↑`" rather than `↑, Cmd-→, Return` because of **the first line** —
    /// there the leading `↑` is a no-op and it silently regresses to `o` (wrong exactly where `O` is used
    /// most). This order is right on the first line too.
    ///
    /// Accepted: there is no autoindent, so it starts at column 0, and in a soft-wrapped paragraph `O`
    /// cannot make an empty line (`Cmd-←` goes to the visual line start, so `Return` splits the paragraph).
    /// `Ctrl-O` (`insertNewlineIgnoringFieldEditor:`) was deferred because web/Electron do not consult the
    /// key binding dictionary, so coverage is only half — to be revisited after measuring the caret position.
    ///
    /// There are three `nil`s — the `.textField` gate, the `open_line` disable (`newLine`), and a disabled
    /// return motion for `O`. In every case the caller falls back to the delegation path, and the existing
    /// classification honestly counts it as `.unsupported`/`.disabledByProfile`.
    static func openLineDelegatedStrokes(
        above: Bool, family: ElementFamily, profile: ResolvedProfile = .empty
    ) -> [KeyStroke]? {
        // **This is the only place where the family actually changes the sequence.** In a single-line
        // field `Return` usually **submits** instead of making a line (form submission, address bar
        // navigation), which cannot be undone. The engine has already switched to Insert, leaving the
        // mismatch "Insert without a line", but that failure mode ends with one Esc and is harmless.
        guard family != .textField, let newLine = newLine(profile) else { return nil }
        guard above else { return newLine }
        guard let lineUp = move(.lineUp, profile) else { return nil }
        return newLine + lineUp
    }

    /// The key that makes a line — differs per app. In apps like Slack where `Return` sends, `Shift-Return`
    /// is the line break, so a profile swaps only this key (the positioning prefix still goes through motions).
    ///
    /// **`nil` means the user disabled `open_line`.** It must not fail open to the default `Return` — for a
    /// user who chose disable in an app where `Return` sends, newline synthesis would send the message.
    /// For `o`/`O` the adapter's `actions:` gate comes first, but the newline synthesis of linewise `p` on
    /// the last line belongs to the `.paste` action and does not pass that gate, so the defense must be here.
    /// A `.paste` special case in the adapter gate would break the 1:1 mapping of actions ↔ `ConfigAction`.
    private static func newLine(_ profile: ResolvedProfile) -> [KeyStroke]? {
        guard !profile.newLineDisabled else { return nil }
        return profile.newLineStrokes ?? [returnKey]
    }

    /// Number of lines one scroll moves when the viewport could not be read — the last step of the fallback
    /// ladder. In apps where reads fail (Slack, VS Code — focused element not exposed) this approximation is
    /// the everyday path.
    private static let halfPageLines = 15
    private static let fullPageLines = 30

    /// Upper bound for AX-derived line counts. Aligned with the parser's `scrollLineRange` (1...200) upper
    /// bound — whatever the source, the story is one: scroll line counts are 1...200. The lower bound
    /// `max(1, …)` is required for safety: with a 1–2 line viewport `full = n − 2` becomes 0 or negative,
    /// `Array(repeating:count:)` traps on negatives, and 0 breaks the "supported ⟹ non-empty sequence" invariant.
    /// The upper bound is not a real viewport limit but a guard against misreports and runaways — 120, fitted
    /// to the measured maximum (TextEdit portrait fullscreen, 118–120 lines), was rejected because it
    /// under-scrolls on a 4K portrait display (~150 lines).
    private static let viewportLineClamp = 200

    /// Whether this scroll asks for the viewport read — the predicate the adapter uses to decide whether to
    /// read (the same place as `pasteConsultsFocusedText`). **If the profile has an explicit value for that
    /// extent it does not ask** — by priority the AX value would not be used anyway, so the round trip is
    /// skipped entirely (and where the explicit value is the defense for a misreporting app, as in the
    /// bundled Notion profile, the wasted read disappears too).
    static func scrollConsultsViewport(
        extent: VimAction.ScrollExtent, profile: ResolvedProfile
    ) -> Bool {
        (extent == .halfPage ? profile.halfPageLines : profile.fullPageLines) == nil
    }

    /// Priority ladder: **explicit profile value > exact AX value > code constants 15/30.** A value the user
    /// wrote always wins, and AX replaces only the code constants — so the fallback on a read failure (`nil`)
    /// is byte-identical to the current behavior. The formula is Vim's: half = half the viewport, full =
    /// viewport − 2 (`Ctrl-f`'s two lines of overlapping context).
    ///
    /// AX > profile was rejected — in apps where AX misreports the visible area (measured on Notion), the
    /// user would lose the means to fix it. The bundled Notion profile's 12/24 is the real case.
    private static func lineCount(
        for extent: VimAction.ScrollExtent, _ profile: ResolvedProfile, _ viewportLines: Int?
    ) -> Int {
        extent == .halfPage
            ? profile.halfPageLines ?? viewportLines.map { clamped($0 / 2) } ?? halfPageLines
            : profile.fullPageLines ?? viewportLines.map { clamped($0 - 2) } ?? fullPageLines
    }

    private static func clamped(_ lines: Int) -> Int {
        min(max(1, lines), viewportLineClamp)
    }

    /// Motion strokes as they are — used for the positioning prefix. The same reuse as `EditKeyMapper`, so
    /// when the motion mapping improves or a profile overrides it, these sequences follow along.
    private static func move(_ motion: Motion, _ profile: ResolvedProfile) -> [KeyStroke]? {
        MotionKeyMapper.keyStrokes(for: motion, profile: profile)
    }

    private static func repeated(_ strokes: [KeyStroke], _ count: Int) -> [KeyStroke] {
        Array(repeating: strokes, count: count).flatMap { $0 }
    }

    /// `Return` is a fixed, layout-independent keycode, like the arrows.
    private static let returnKey = KeyStroke(kVK_Return)

    /// Command shortcuts emit ANSI keycodes as **logical keycodes**. On non-QWERTY the adapter substitutes
    /// the real keycode right before posting — sent as is, this `Cmd-Z` position is `w` on AZERTY, so `u`
    /// would go out as `Cmd-W` (close window) (`20260806_non-qwerty-command-key-handling.md`).
    private static let pasteKey = KeyStroke(kVK_ANSI_V, [.maskCommand])
    private static let undoKey = KeyStroke(kVK_ANSI_Z, [.maskCommand])
    private static let redoKey = KeyStroke(kVK_ANSI_Z, [.maskShift, .maskCommand])
}
