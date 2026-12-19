//
//  ModeIndicatorGeometryReader.swift
//  VimAction
//

import ApplicationServices
import CoreGraphics

/// AX reads of the anchors the mode indicator attaches to. **Called only on the controller's dedicated
/// geometry queue** — the invariant that AX is never called from main or the tap callback has no
/// exception on this path either.
///
/// Taking only a `pid` is the rule: no `AXUIElement` crosses the queue boundary, so no non-`Sendable`
/// value ever crosses isolation, and elements are created on this queue and used only here (the same
/// contract as `FocusedElementResolver.readFamily`). Only rects are returned.
///
/// No new timeout is set — both the element and the application element come from `AXRead`, so the
/// single 50ms constant is inherited as is.
///
/// **Cost**: the element rect (focused element lookup, position, size), plus the window (window lookup,
/// position, size) when the element is not usable or the window border asked. The caret is read only
/// with `includesCaret`, at most five times (selection range, two bounds variants, marker range, marker
/// bounds), so one flash in a cold app is at most eleven AX round trips — the window is read only once,
/// so this worst case is the same with the window border style too; what that style adds is the three
/// window round trips on the **normal path** where the element is usable.
nonisolated enum ModeIndicatorGeometryReader {
    /// Reads the focused element rect, the focused window rect (if needed) and the caret rect (for a
    /// flash) in one go (AX coordinate space).
    ///
    /// Whichever rung fails, only that rung becomes `nil` and the rest stay intact — stepping down the
    /// ladder is the pure layer's job (`ModeIndicatorLayout.anchor`), so here it "holds only what was read".
    ///
    /// `includesCaret` is true **only when the request has a flash** — only the flash uses the caret (the
    /// persistent badge does not follow the caret), and badge relocation on anchor and ladder events stays
    /// at today's cost with no caret round trips. The controller passes it explicitly — as global state,
    /// the code would not show which read asked for the caret.
    ///
    /// `includesWindow` is true **only when the window border style's persistent display is on** — that
    /// style wraps the window rect itself rather than a ladder rung, so the window must be read even when
    /// the element is usable. The controller passes it explicitly for the same reason as the caret.
    static func read(processID: pid_t, includesCaret: Bool, includesWindow: Bool)
        -> ModeIndicatorLayout.Anchors
    {
        let focused = AXRead.focusedElement(ofProcess: processID)
        let element = focused.flatMap(rect(of:))
        // Must come after the element rect — the caret validity check looks at the element rect.
        let caret = includesCaret ? focused.flatMap { caretRect(of: $0, within: element) } : nil
        // The window is read once, and only when the window border asked or the element is not usable.
        // If the element answered, the ladder picks the element anyway, so skipping the window gives the
        // same result and saves all three AX round trips (window lookup, position, size) in a cold app —
        // a usable element is the normal path for every app in the measurement table. So a `nil` `window`
        // can mean "not needed", not only "read failed".
        let elementIsUsable = element.map(ModeIndicatorLayout.isUsable) ?? false
        let window =
            includesWindow || !elementIsUsable ? focusedWindowRect(processID: processID) : nil
        return ModeIndicatorLayout.Anchors(element: element, window: window, caret: caret)
    }

    private static func focusedWindowRect(processID: pid_t) -> CGRect? {
        let application = AXRead.applicationElement(ofProcess: processID)
        guard let value = AXRead.copyValue(application, kAXFocusedWindowAttribute as String),
            CFGetTypeID(value) == AXUIElementGetTypeID()
        else {
            return nil
        }
        return rect(of: value as! AXUIElement)
    }

    /// Caret rect — tries the steps below in order and stops at **the first usable one**
    /// (`20260906_mode-indicator-anchor-ladder.md`). Usability is decided by the pure layer's
    /// `isUsableCaret` — only the same rule as the ladder avoids the mismatch of the ladder discarding
    /// what the reader handed over.
    ///
    /// 1. `AXBoundsForRange (loc, 1)` at the location `loc` of `AXSelectedTextRange`.
    /// 2. Failing that, `(loc-1, 1)` — the document end. **Zero-length ranges are not used**: AppKit
    ///    returns the rect one line up.
    /// 3. The text marker path — the only answer for Electron contenteditable (the Slack composer), so it is last.
    ///
    /// It does not ask in advance whether this is the document end (`AXNumberOfCharacters`) — "try, then
    /// back off" costs one round trip less. Chromium browsers (Chrome, Arc) return empty values for all
    /// three, so it is quietly `nil` and the ladder steps down to the element rung (`AXEnhancedUserInterface`
    /// is not set — same decision document).
    private static func caretRect(of element: AXUIElement, within elementRect: CGRect?) -> CGRect? {
        func usable(_ rect: CGRect?) -> CGRect? {
            guard let rect, ModeIndicatorLayout.isUsableCaret(rect, element: elementRect) else {
                return nil
            }
            return rect
        }
        if let selection = copyRange(element, kAXSelectedTextRangeAttribute as String) {
            if let rect = usable(boundsForRange(element, location: selection.location, length: 1)) {
                return rect
            }
            if selection.location > 0,
                let rect = usable(
                    boundsForRange(element, location: selection.location - 1, length: 1))
            {
                return rect
            }
        }
        return usable(boundsForTextMarkerRange(element))
    }

    /// `AXBoundsForRange` is a **parameterized attribute** (same shape as `FocusedTextReader`'s
    /// `AXStringForRange`).
    private static func boundsForRange(_ element: AXUIElement, location: Int, length: Int)
        -> CGRect?
    {
        var range = CFRange(location: location, length: length)
        guard let parameter = AXValueCreate(.cfRange, &range) else { return nil }
        return copyRect(
            parameterizedValue(
                element, kAXBoundsForRangeParameterizedAttribute as String, parameter))
    }

    /// The text marker path. The marker range is an **opaque CFType**, so it is passed as the parameter
    /// as is, with no type check or conversion — all we know is "hand this app back the value it gave".
    private static func boundsForTextMarkerRange(_ element: AXUIElement) -> CGRect? {
        guard let marker = AXRead.copyValue(element, "AXSelectedTextMarkerRange") else {
            return nil
        }
        return copyRect(parameterizedValue(element, "AXBoundsForTextMarkerRange", marker))
    }

    private static func parameterizedValue(
        _ element: AXUIElement, _ attribute: String, _ parameter: CFTypeRef
    ) -> AXValue? {
        var value: CFTypeRef?
        guard
            AXUIElementCopyParameterizedAttributeValue(
                element, attribute as CFString, parameter, &value) == .success
        else {
            return nil
        }
        return axValue(value)
    }

    /// `AXPosition` + `AXSize` → rect. If either is missing there is no rect.
    private static func rect(of element: AXUIElement) -> CGRect? {
        guard let origin = copyPoint(element, kAXPositionAttribute as String),
            let size = copySize(element, kAXSizeAttribute as String)
        else {
            return nil
        }
        return CGRect(origin: origin, size: size)
    }

    /// `AXValue` unwrapping — same shape as the three existing places in the repo (`AXTrustProber`'s
    /// `.cgSize`, the `.cfRange` of `FocusedTextReader` and `ViewportReader`). Every failure folds into a
    /// single `nil`: the consumer's only fallback is "skip this rung", so splitting by error code would
    /// serve nothing (same rule as `AXRead.copyValue`). They are not merged into a generic because
    /// `AXValueGetValue` warns when given a pointer to an arbitrary `T` — four copies, but three lines each.
    private static func copyPoint(_ element: AXUIElement, _ attribute: String) -> CGPoint? {
        guard let value = axValue(AXRead.copyValue(element, attribute)) else { return nil }
        var point = CGPoint.zero
        guard AXValueGetValue(value, .cgPoint, &point) else { return nil }
        return point
    }

    private static func copySize(_ element: AXUIElement, _ attribute: String) -> CGSize? {
        guard let value = axValue(AXRead.copyValue(element, attribute)) else { return nil }
        var size = CGSize.zero
        guard AXValueGetValue(value, .cgSize, &size) else { return nil }
        return size
    }

    private static func copyRange(_ element: AXUIElement, _ attribute: String) -> CFRange? {
        guard let value = axValue(AXRead.copyValue(element, attribute)) else { return nil }
        var range = CFRange()
        guard AXValueGetValue(value, .cfRange, &range) else { return nil }
        return range
    }

    private static func copyRect(_ value: AXValue?) -> CGRect? {
        guard let value else { return nil }
        var rect = CGRect.zero
        guard AXValueGetValue(value, .cgRect, &rect) else { return nil }
        return rect
    }

    /// Checks that an attribute value or parameterized attribute value is an `AXValue`, then casts — a
    /// forced cast without the type check crashes on an app that returns the wrong type.
    private static func axValue(_ value: CFTypeRef?) -> AXValue? {
        guard let value, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        return (value as! AXValue)
    }
}
