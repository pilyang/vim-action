//
//  Clipboard.swift
//  VimAction
//

import AppKit
import os

/// System clipboard access — v1 has no registers, so this is the unnamed register.
/// Reads are used by the paste path; writes only by the menu's 'Copy Bundle ID'.
///
/// It is `nonisolated` because of where it is called: it goes into `KeyboardAdapter`'s default
/// arguments and runs on the post serial queue. The project's default isolation is `MainActor`,
/// so left alone it could not be placed in a default-argument expression (evaluated in a
/// nonisolated context) — the same constraint as `EventTapController`'s injected default being
/// `nil`.
///
/// The basis for touching `NSPasteboard` off main is the same kind as `EventTapController`'s
/// `defaults`: the SDK has no `Sendable` or `@MainActor` annotation (header checked), and it is a
/// documented thread-safe type. A read is an IPC round trip that happens **only on `p` input**, so
/// it only delays posting briefly and does not affect the tap callback (the callback's
/// lightweight invariant).
nonisolated enum Clipboard {
    /// The paste unit of the clipboard text. `nil` when there is no text to paste — a clipboard
    /// holding only images or file URLs falls here.
    ///
    /// The check itself is done by the pure function `PasteWise(clipboardText:)`; this only reads.
    static func pasteWise() -> PasteWise? {
        PasteWise(clipboardText: NSPasteboard.general.string(forType: .string))
    }

    /// A counter that increases every time the clipboard changes. It tells only **how many times**
    /// it was written, not who wrote it, so it is used to check "was there a write other than our
    /// edit in between".
    static func changeCount() -> Int {
        NSPasteboard.general.changeCount
    }

    /// Clipboard write — the menu's 'Copy Bundle ID' is the only caller (main thread).
    ///
    /// `changeCount` goes up, so at that moment `PasteWiseResolver`'s wise memory falls outside the
    /// delta-1 rule, is discarded, and the real clipboard contents are followed — correct, since
    /// the clipboard is no longer the result of our edit, and the rule itself is already pinned by
    /// `KeyboardAdapterTests`.
    static func write(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

/// Decides the unit to paste — **an edit we just posted needs no inference.**
///
/// The trailing-newline heuristic is wrong depending on the app: Notion adds no trailing newline
/// even when cutting a whole block, so linewise content is misjudged as charwise, and then `p`
/// splits the middle of a line (confirmed by measurement — the same `yy` ends with a newline in
/// TextEdit and does not in Notion). The opposite direction exists too — when `x` at the end of a
/// line cuts the newline, charwise content ends with a newline and is misjudged as linewise.
/// Edits that write the clipboard (delete and change via `Cmd-X`, yank via `Cmd-C`) are all ours,
/// so we know the content's wise and skip the heuristic
/// (`20260806_paste-wise-resolution.md`). The heuristic is only for external copies.
///
/// **The post serial queue owns this instance exclusively** — `KeyboardAdapter.execute` is called
/// only on that queue, so state access is serialized. `@unchecked Sendable` expresses that fact,
/// which the compiler cannot see, on the same kind of basis as `EventTapController`'s
/// `nonisolated(unsafe) let defaults`.
nonisolated final class PasteWiseResolver: @unchecked Sendable {
    private let readClipboard: @Sendable () -> PasteWise?
    private let readChangeCount: @Sendable () -> Int

    /// The `changeCount` at the moment an edit was posted, and the wise of its content. Target apps
    /// handle cut/copy **asynchronously**, so the value stored here is from **before** the
    /// clipboard is written.
    private var recorded: (beforeWrite: Int, wise: PasteWise)?

    /// The Visual session's current wise — the adapter notes only the values of `beginSelection`
    /// and `switchSelectionWise` that were **posted**. A skipped switch (the `V`→`v` fallback)
    /// leaves the on-screen selection as it was, so not reflecting it here is the content truth.
    /// "begin = reset" (the engine contract) is restored in code by `forgetSelectionWise`
    /// **regardless of the gate** — since notes are gated on being posted, without forgetting
    /// there would remain a hole where a `.selection` edit after a filtered begin (`.nonText`,
    /// `.unresolved`) consumes the previous session's wise.
    private var selectionWise: PasteWise?

    init(
        readClipboard: @escaping @Sendable () -> PasteWise? = { Clipboard.pasteWise() },
        readChangeCount: @escaping @Sendable () -> Int = { Clipboard.changeCount() }
    ) {
        self.readClipboard = readClipboard
        self.readChangeCount = readChangeCount
    }

    /// Records that a clipboard-writing edit (`dd`, `dw`, `cc`, etc.) was posted, along with the
    /// wise of its content.
    func recordEdit(_ wise: PasteWise) {
        recorded = (readChangeCount(), wise)
    }

    /// Notes the wise of a posted Visual entry or switch — the content wise of a `.selection` edit
    /// is decided by the session, not the range.
    func noteSelectionWise(_ wise: PasteWise) {
        selectionWise = wise
    }

    /// Start of a new Visual session — forgets the old session's wise. Called on **every**
    /// `beginSelection` action, regardless of the gate or of being posted: it is forgetting, not
    /// recording, so there is no direction of contamination (at worst, the heuristic fallback), and
    /// even when a filtered begin cannot leave a note, the old value must die so that a later
    /// `.selection` edit is not recorded with the previous session's wise.
    func forgetSelectionWise() {
        selectionWise = nil
    }

    /// Records a `.selection` edit (Visual `d`/`y`/`c`) — uses the noted session wise.
    /// If unknown (an edit that came without a begin), nothing is recorded: there is no basis for
    /// recording, and the heuristic fallback is the conservative direction — the changeCount this
    /// cut raises also invalidates the old memory through the delta-1 rule.
    func recordSelectionEdit() {
        guard let selectionWise else { return }
        recordEdit(selectionWise)
    }

    /// The unit to paste. `nil` when there is no text to paste at all.
    ///
    /// **A pure lookup that does not consume the memory** — which is why it may sit before the
    /// hybrid's designed failure stages (prefix write, read-back verification), ahead of the
    /// mapper call. Moving it after posting would not work: the wise decides both the prefix
    /// insertion point and the delegation group's shape, so the mapper would have to be called
    /// without it.
    func resolve() -> PasteWise? {
        // Whether there is text is always the clipboard's call — posting only the prefix onto an
        // empty clipboard because a memory exists would be a silent malfunction that "only moves
        // the caret without pasting".
        guard let heuristic = readClipboard() else { return nil }
        // Only when it went up by exactly 1 is that write the result of our edit. If it has not
        // gone up yet (async handling not finished, or nothing to cut), the clipboard still holds
        // the **previous** contents, and if it went up by 2 or more, another write slipped in and
        // the memory no longer explains the contents.
        if let recorded {
            let delta = readChangeCount() - recorded.beforeWrite
            if delta == 1 {
                #if DEBUG
                // Observing the source of the decision — the only way during dogfooding to match
                // "memory vs heuristic" and the delta against the screen (the app's pasteboard
                // write count is visible only here).
                Logger.eventTap.debug(
                    "paste wise \(String(describing: recorded.wise), privacy: .public) — memory (delta 1)"
                )
                #endif
                return recorded.wise
            }
            #if DEBUG
            Logger.eventTap.debug(
                "paste wise \(String(describing: heuristic), privacy: .public) — heuristic (memory delta \(delta, privacy: .public))"
            )
            #endif
            return heuristic
        }
        #if DEBUG
        Logger.eventTap.debug(
            "paste wise \(String(describing: heuristic), privacy: .public) — heuristic (no memory)")
        #endif
        return heuristic
    }
}
