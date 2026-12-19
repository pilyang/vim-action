//
//  FocusedTextReader.swift
//  VimAction
//

import ApplicationServices
import Foundation

/// **Snapshot around the caret** read by the dispatch path — the input that refines the stateless sequences.
///
/// It does not hold the whole document (`AXValue`): what is needed is only the text around the caret and
/// the document length, and a full read costs in proportion to document size (measured: 1M-character
/// TextEdit 3.5–5.3ms vs. a window read ~0.2ms regardless of size — `20260802_ax-reads-off-main-50ms-timeout.md`).
nonisolated struct FocusedText: Equatable, Sendable {
    /// `AXSelectedTextRange`. Length 0 is a caret, otherwise a selection range.
    var selection: NSRange
    /// `AXNumberOfCharacters` — for checking saturation at the document end (last line `dgg`, last word `dw`).
    var characterCount: Int
    /// Text of the window around the caret (`AXStringForRange`).
    var window: String
    /// Absolute range of `window` in the document. **Absolute ↔ relative offset conversion needs it** —
    /// consumers get the caret position within the window as `selection.location - windowRange.location`.
    var windowRange: NSRange
}

/// Reader for the area around the focused element's caret — called **only on the post serial queue**.
///
/// It is an injection seam for the same reason as `ActionExecutor(postEvent:)` and
/// `PasteWiseResolver(readClipboard:)`: reading real AX would make golden tests depend on real-machine
/// permissions and the developer machine's focus state.
nonisolated struct FocusedTextReader: Sendable {
    /// Number of characters read on each side of the caret. Consumers need word and line boundaries, so
    /// this radius is enough, and the measured cost of a window read is independent of size (~0.2ms), so a
    /// generous margin is free.
    static let windowRadius = 256

    /// **Radius for the AX write path only.** It differs from the keyboard path's 256 because the
    /// consumers differ: refinement only asks predicates within a few characters of the caret, so 256 is
    /// plenty, while the AX offset layer must fit the whole logical line (a soft-wrapped paragraph = a
    /// Notion block) in the window to prove `dd`, `0` and `$`.
    ///
    /// Of the three reasons enlarging was rejected on the keyboard path, two (atomic group blow-up, stale
    /// reads destroying in proportion to the offset) vanish on AX, and the measured cost is independent of
    /// window size — warm p50 for 8192 units was TextEdit 0.37ms and Notion 0.26ms, effectively the same as
    /// the current 512 window (session 1 measurement). Being a fixed constant, it does not conflict with the
    /// "no reads proportional to document size" invariant
    /// (`20260810_ax-offset-semantics-caret-model-vim-exact.md`).
    static let axWindowRadius = 4096

    private let readFocusedText: @Sendable (pid_t) -> FocusedText?

    init(
        read: @escaping @Sendable (pid_t) -> FocusedText? = { readViaAccessibility(processID: $0) }
    ) {
        self.readFocusedText = read
    }

    /// Every failure is a single `nil` — the same contract as the production implementation below.
    func read(processID: pid_t) -> FocusedText? { readFocusedText(processID) }

    /// Production implementation. **Failure at any step is `nil`, not split by error code** — whether it
    /// is `attrUnsupported` (a non-text element), `noValue` (focused element not exposed, as in Slack and
    /// VS Code) or `cannotComplete` (timeout), the consumer has only one thing to do: give up refinement
    /// and run the current stateless sequence. It is neither a skip nor a `reportExecutionFailure` case —
    /// the read is an input to refinement, not execution.
    @Sendable
    static func readViaAccessibility(processID: pid_t) -> FocusedText? {
        guard let element = AXRead.focusedElement(ofProcess: processID) else { return nil }
        return read(element, radius: windowRadius)
    }

    /// The body for when the element is already at hand — the above minus the acquisition step.
    ///
    /// **The AX write path enters here.** The read that computed the offsets and the following write must
    /// use **the same element handle** for `AXWriter`'s element-receiving contract (that type's doc) to
    /// hold — if the reader re-acquired the element by pid, focus moving in between would open a window
    /// in which a range computed on one element is written to another, and that is exactly why the
    /// element acquisition API is not on `AXWriter`.
    static func read(_ element: AXUIElement, radius: Int) -> FocusedText? {
        guard let selection = copyRange(element, kAXSelectedTextRangeAttribute),
            let characterCount = AXRead.copyValue(element, kAXNumberOfCharactersAttribute) as? Int,
            let windowRange = window(
                around: selection, characterCount: characterCount, radius: radius)
        else {
            return nil
        }
        guard let window = copyString(element, forRange: windowRange) else { return nil }
        return FocusedText(
            selection: selection, characterCount: characterCount, window: window,
            windowRange: windowRange)
    }

    /// **Lightweight re-read of the selection range only** — for the editing hybrid's read-back verification.
    ///
    /// It reads neither the window (`AXStringForRange`) nor `AXNumberOfCharacters`: verification asks only
    /// "did the written range land?", so one round trip suffices, and that round trip repeats every polling interval.
    ///
    /// **Making neither a snapshot nor a memo is the whole contract** — `AXWindowSnapshot`'s once-per-action
    /// memo holds the value from **before** the write, so reusing it would turn verification into decoration
    /// that checks itself (`20260809_ax-writes-position-delegates-commands.md`).
    static func readSelection(_ element: AXUIElement) -> NSRange? {
        copyRange(element, kAXSelectedTextRangeAttribute)
    }

    /// The range `radius` on each side of the caret (or selection), clamped to the document bounds.
    /// If the range does not fit the document (negative location, selection outside the document) it is
    /// `nil` — on the same side as a read failure.
    static func window(
        around selection: NSRange, characterCount: Int, radius: Int = FocusedTextReader.windowRadius
    ) -> NSRange? {
        guard selection.location >= 0, selection.length >= 0, characterCount >= 0 else {
            return nil
        }
        let start = max(0, selection.location - radius)
        let end = min(characterCount, selection.location + selection.length + radius)
        guard start <= end else { return nil }
        return NSRange(location: start, length: end - start)
    }

    private static func copyRange(_ element: AXUIElement, _ attribute: String) -> NSRange? {
        guard let value = AXRead.copyValue(element, attribute),
            CFGetTypeID(value) == AXValueGetTypeID()
        else {
            return nil
        }
        var range = CFRange()
        guard AXValueGetValue((value as! AXValue), .cfRange, &range) else { return nil }
        return NSRange(location: range.location, length: range.length)
    }

    /// `AXStringForRange` is a **parameterized attribute**, so it uses the dedicated API.
    ///
    /// Returning `""` right away for an empty range (empty document, empty search field) without calling AX
    /// is not an error branch — it skips a round trip whose answer is already known; without it an empty
    /// document would be miscounted as a read failure and the fallback would fire where no refinement is needed.
    private static func copyString(_ element: AXUIElement, forRange range: NSRange) -> String? {
        guard range.length > 0 else { return "" }
        var cfRange = CFRange(location: range.location, length: range.length)
        guard let parameter = AXValueCreate(.cfRange, &cfRange) else { return nil }
        var value: CFTypeRef?
        guard
            AXUIElementCopyParameterizedAttributeValue(
                element, kAXStringForRangeParameterizedAttribute as CFString, parameter, &value)
                == .success
        else {
            return nil
        }
        return value as? String
    }
}

/// Text around the caret **for the duration of one action** — read on the first query and remembered after.
///
/// **Creating a new one per action is the contract.** Its timing requirement is the opposite of the
/// family and profile snapshots: for those, only the value at key-input time is consistent, but the
/// selection range is moved by earlier actions in the same burst, so **only the value right before
/// execution is accurate**. So the read is lazy at the point of consumption, not a pre-read in the
/// callback, and is folded to once per action (one read is 7ms in Notion).
nonisolated final class FocusedTextSnapshot {
    /// The pid to read. It is exposed for the Visual anchor's self-verification — the structure
    /// **guarantees the read pid and the verifying pid are the same value** (carried separately, the two could diverge).
    let processID: pid_t?
    private let reader: FocusedTextReader
    /// The double optional separates memoized-or-not from read failure — outer `nil` is "not read yet",
    /// inner `nil` is "read and failed". **Remembering failure too is the point**: asking several times
    /// within one action never repeats a failed AX round trip (a Notion timeout is 50ms every time).
    private var cached: FocusedText??

    init(processID: pid_t?, reader: FocusedTextReader) {
        self.processID = processID
        self.reader = reader
    }

    /// Read failure, timeout and no pid are all the same `nil` — the consumer has only one fallback, so
    /// there is no reason to tell them apart.
    func value() -> FocusedText? {
        if let cached { return cached }
        let value = processID.flatMap { reader.read(processID: $0) }
        cached = .some(value)
        return value
    }
}
