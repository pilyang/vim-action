//
//  ViewportReader.swift
//  VimAction
//

import ApplicationServices
import Foundation

/// Reads the focused element's **number of lines shown in the viewport** — the input that refines
/// the scroll approximation (15/30).
///
/// A primitive separate from `FocusedTextReader`: that one is the text of a caret ±256 window, this one
/// is the difference of `AXLineForIndex` line numbers at both ends of `AXVisibleCharacterRange`. Returning
/// **a single line count (`Int`)** rather than text is the contract — the conversion is closed inside the
/// reader, and the consumer (the mapper) does not know how it is read. The "line" of `AXLineForIndex` is a
/// **displayed line** (visual line), which is in fact the right unit: scrolling repeats the `↓`/`↑` arrows,
/// and arrows walk visual lines too — counting newlines in soft-wrapped paragraphs was measured to undercount
/// 6× (20 logical lines in a 120-visual-line window). Decision 20260803's rejection of `AXLineForIndex` is
/// about places that need logical lines (linewise editing), so there is no conflict.
/// Counting newlines needed a separate length cap, because in apps that misreport visible as the document
/// size, `AXStringForRange(visible)` brought size-proportional reads back in through the back door. A fallback
/// chain dropping to newline counting when the line-number difference fails was rejected, because no app was
/// observed in probing where "only the line-number difference fails" (both work or neither does).
///
/// It is an injection seam for the same reason as `FocusedTextReader` — reading real AX would make golden
/// tests depend on device permissions and the focus state of the developer's machine.
nonisolated struct ViewportReader: Sendable {
    private let readViewportLines: @Sendable (pid_t) -> Int?

    init(read: @escaping @Sendable (pid_t) -> Int? = ViewportReader.readViaAccessibility) {
        self.readViewportLines = read
    }

    /// Every failure is a single `nil` — the same contract as the production implementation below.
    func read(processID: pid_t) -> Int? { readViewportLines(processID) }

    /// Production implementation. A failure at any step is `nil` (attribute unsupported, parameterized
    /// attribute unsupported, timeout), not split by error code — the consumer has only one thing to do:
    /// give up on refinement and take the current fallback ladder (profile → code constant 15/30).
    ///
    /// **The whole document being visible counts as a failed viewport proof** (`visible.length >= characterCount` → `nil`).
    /// Notion was measured misreporting visible as the whole document (198 lines — cannot be one screen),
    /// and a line-count clamp alone fails in the "overscroll" direction, which is risky. Short documents that
    /// really are fully visible fall back too, but there the arrows saturate at the document end and scroll
    /// precision is meaningless anyway — it errs on the missing side, which is safe.
    @Sendable
    static func readViaAccessibility(processID: pid_t) -> Int? {
        guard let element = AXRead.focusedElement(ofProcess: processID),
            let raw = copyRange(element, kAXVisibleCharacterRangeAttribute),
            let characterCount = AXRead.copyValue(element, kAXNumberOfCharactersAttribute) as? Int,
            let visible = provenViewport(raw, characterCount: characterCount),
            let firstLine = lineForIndex(element, visible.location),
            let lastLine = lineForIndex(element, visible.location + visible.length - 1),
            firstLine <= lastLine
        else {
            return nil
        }
        return lastLine - firstLine + 1
    }

    /// Whether the visible range read **is proven to be a viewport** — the whole document visible
    /// (`length >= characterCount`) and reports that do not fit the document are all `nil` (the same side
    /// as a read failure). It is pulled out as a pure function for the same reason as
    /// `FocusedTextReader.window(around:)` — the Notion misreport guard is table-tested, and the AX call
    /// itself is left to the real device.
    static func provenViewport(_ visible: NSRange, characterCount: Int) -> NSRange? {
        guard visible.location >= 0, visible.length > 0,
            visible.length < characterCount,
            visible.location + visible.length <= characterCount
        else {
            return nil
        }
        return visible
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

    /// `AXLineForIndex` is a **parameterized attribute**, so it needs the dedicated API (same as `AXStringForRange`).
    private static func lineForIndex(_ element: AXUIElement, _ index: Int) -> Int? {
        var value: CFTypeRef?
        guard
            AXUIElementCopyParameterizedAttributeValue(
                element, kAXLineForIndexParameterizedAttribute as CFString, index as CFNumber,
                &value) == .success
        else {
            return nil
        }
        return value as? Int
    }
}

/// The viewport line count **for the duration of one** `execute` — read on the first ask, remembered after.
///
/// Same shape as `FocusedTextSnapshot` but **a different lifetime: once per execute, not per action.**
/// The reason for that one's contract ("fresh per action") is that an earlier action moves the caret, so
/// only the value right before execution is accurate; but the viewport **height** does not change during a
/// burst — scrolling moves the view, not the window size. Re-reading per action gains no accuracy and only
/// multiplies cost (the engine expands count scrolls by duplicating actions, so worst case 33 × 50 ms timeout).
nonisolated final class ViewportSnapshot {
    private let processID: pid_t?
    private let reader: ViewportReader
    /// The double optional separates memoized from read failure — the outer `nil` is "not read yet",
    /// the inner `nil` is "read and failed". **Failures are remembered too** (same reason as
    /// `FocusedTextSnapshot` — so a timing-out app does not pay the cap once per ask).
    private var cached: Int??

    init(processID: pid_t?, reader: ViewportReader) {
        self.processID = processID
        self.reader = reader
    }

    /// Read failure, timeout and no pid are all the same `nil` — the consumer has only one fallback,
    /// so there is no reason to tell them apart.
    func value() -> Int? {
        if let cached { return cached }
        let value = processID.flatMap { reader.read(processID: $0) }
        cached = .some(value)
        return value
    }
}
