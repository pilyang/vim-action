//
//  MotionKeyMapper.swift
//  VimAction
//

import Carbon.HIToolbox
import CoreGraphics
import VimEngine

/// One key press to synthesize — a value type holding only `(keyCode, flags)`.
///
/// Not being a `CGEvent` is the point: `CGEvent` is non-`Sendable` and can only be created on the
/// post serial queue, so mapping logic is expressed and tested without events, and the adapter
/// converts on the queue.
nonisolated struct KeyStroke: Equatable, Sendable {
    let keyCode: CGKeyCode
    let flags: CGEventFlags

    init(_ keyCode: Int, _ flags: CGEventFlags = []) {
        self.keyCode = CGKeyCode(keyCode)
        self.flags = flags
    }
}

/// `Motion` → synthetic keystroke sequence. A pure function mapping to the standard caret-movement
/// shortcuts of the macOS text system (arrow key codes are layout-independent fixed values, so there
/// are no layout issues).
///
/// **Returning an array is the contract** — an improvement that runs one motion as a combination of
/// N keystrokes (e.g. `w` as the 3 strokes `Opt-→ Opt-→ Opt-←`) needs only an element swap in this table.
/// Adapters, executor and tests stay as they are.
///
/// The Keyboard strategy uses a caret (between characters) model, so where macOS has no primitive it
/// combines or converges: `wordForward` and `lineFirstNonBlank` are 3-stroke combinations (pass the word
/// end, then return to the start), and the append-only motions converge naturally with `charRight` and
/// `lineEnd`. Exact semantics are the AX adapter's job.
/// Synthetic `Ctrl-←/→` combos are not used — they can trigger macOS system shortcuts (switching Spaces).
nonisolated enum MotionKeyMapper {
    /// The **single lookup point** for profile overrides and disables — every consumer (the editing
    /// selection, the Visual extension, the positioning prefix of the command family) goes through this
    /// function, so an override that fixes `G` carries `dG` and `vG` along, and a disable turns every
    /// vocabulary item that uses the motion into an honest skip.
    /// Overrides propagating into command prefixes (paste positioning, o/O) is intended — an override is
    /// "how to achieve this motion in this app", so composite sequences must use it too to work.
    ///
    /// A `nil` return is a **profile disable** — the same execution meaning as the mappers' shared
    /// unsupported `nil` (skip + log); consumers propagate nil upward with `guard let` and never build a
    /// partial sequence.
    static func keyStrokes(
        for motion: Motion, profile: ResolvedProfile = .empty
    ) -> [KeyStroke]? {
        switch profile.motionOverrides[motion] {
        case .strokes(let strokes):
            return strokes
        case .disabled:
            return nil
        case nil:
            return builtIn(motion)
        }
    }

    /// Built-in mapping table — the default when the profile has no value. It remains a total function.
    private static func builtIn(_ motion: Motion) -> [KeyStroke] {
        switch motion {
        case .charLeft:
            return [KeyStroke(kVK_LeftArrow)]
        case .charRight:
            return [KeyStroke(kVK_RightArrow)]
        case .lineUp:
            return [KeyStroke(kVK_UpArrow)]
        case .lineDown:
            return [KeyStroke(kVK_DownArrow)]
        case .wordForward:
            // macOS has no "next word start", so pass the word end and return to the start.
            // Accepted edge (differs from Vim): with the caret exactly at a word end (right after `e`)
            // it skips a word, and inside the document's last word it backs up to that word's start.
            // Repeated `w` lands on a word start each time, so it chains normally.
            return [
                KeyStroke(kVK_RightArrow, [.maskAlternate]),
                KeyStroke(kVK_RightArrow, [.maskAlternate]),
                KeyStroke(kVK_LeftArrow, [.maskAlternate]),
            ]
        case .wordBackward:
            return [KeyStroke(kVK_LeftArrow, [.maskAlternate])]
        case .wordEndForward:
            return [KeyStroke(kVK_RightArrow, [.maskAlternate])]
        case .lineStart:
            return [KeyStroke(kVK_LeftArrow, [.maskCommand])]
        case .lineFirstNonBlank:
            // macOS has no first-non-blank concept, so line start → first word end → back to its start.
            // The 2-stroke `Cmd-←, Opt-→` lands on the first word's **end**, so it was rejected. Accepted
            // edge: on a whitespace-only line, `Opt-→` crosses the line and lands on the next line's first word start.
            // Accepted edge: the Chromium family (browsers, Electron) treats a tab run as its own word
            // boundary (`Opt-→` stops after the tab and `Opt-←` comes back), so on tab-indented lines it equals `0`.
            // TextKit is exact for tabs, spaces and mixes (measured on NSTextView). Adding an `Opt-→` for tabs
            // breaks space indentation onto the second word — no fixed sequence satisfies both segmentations,
            // and per-app branching is not the mapper's job. The AX path computes `^` directly and is exact.
            return [
                KeyStroke(kVK_LeftArrow, [.maskCommand]),
                KeyStroke(kVK_RightArrow, [.maskAlternate]),
                KeyStroke(kVK_LeftArrow, [.maskAlternate]),
            ]
        case .lineEnd:
            return [KeyStroke(kVK_RightArrow, [.maskCommand])]
        case .documentStart:
            return [KeyStroke(kVK_UpArrow, [.maskCommand])]
        case .documentEnd:
            return [KeyStroke(kVK_DownArrow, [.maskCommand])]
        case .charRightForAppend:
            return [KeyStroke(kVK_RightArrow)]
        case .lineEndForAppend:
            return [KeyStroke(kVK_RightArrow, [.maskCommand])]
        }
    }

    /// Turns the same motion into a **selection extension** — adds Shift to every stroke.
    ///
    /// The anchor stays fixed while only the endpoint moves like a caret, so the 3-stroke combinations of
    /// `w` and `^` hold as they are, with no special case (intermediate positions are not observed). Both
    /// the editing range selection and the Visual selection extension using this function is the core of
    /// the layering — **when the motion mapping improves or a profile overrides or disables, both sides
    /// follow automatically**.
    static func selectionStrokes(
        for motion: Motion, profile: ResolvedProfile = .empty
    ) -> [KeyStroke]? {
        keyStrokes(for: motion, profile: profile)?
            .map { KeyStroke(Int($0.keyCode), $0.flags.union(.maskShift)) }
    }
}
