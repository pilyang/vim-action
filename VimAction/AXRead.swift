//
//  AXRead.swift
//  VimAction
//

import ApplicationServices

/// The entry point shared by both AX read paths (the dedicated queue of `FocusedElementResolver`
/// and the post queue of the dispatch path). Having a single type is itself the contract — if the
/// timeout differed per path, there would be no way to audit that "one 50ms constant" holds in code.
nonisolated enum AXRead {
    /// AX messaging timeout — **one constant regardless of path**.
    ///
    /// What keeps the tap alive is not this value but **placement**: AX calls never run on the
    /// callback or the main thread (the resolver uses its dedicated queue, dispatch reads the post
    /// queue), so the cap is only a breaker that stops a pathological stall from holding a queue.
    /// The value rests on measurement — cold successes take 19–35ms, warm normal reads at most 16ms
    /// (Notion `selectedRange`), and a failing return is bounded at cap+2ms. An earlier 3ms hard cap
    /// was rejected because it killed even warm normal reads (`20260802_ax-reads-off-main-50ms-timeout.md`).
    static let messagingTimeout: Float = 0.05

    /// The app's currently focused element. The timeout is set on both the app and the element.
    ///
    /// **The rule is to take only a pid**: no `AXUIElement` crosses a queue boundary, so a
    /// non-`Sendable` value never crosses isolation in the first place (the same rule as the
    /// CGEvent contract of `ActionExecutor`). The element is created on the calling queue and used
    /// only within that queue.
    ///
    /// **The write path (`AXWriter`) must also get its element here** — so the timeout above is
    /// inherited as the same constant by both reads and writes, and this function stays the only
    /// place that creates elements.
    static func focusedElement(ofProcess processID: pid_t) -> AXUIElement? {
        let application = applicationElement(ofProcess: processID)
        var value: CFTypeRef?
        guard
            AXUIElementCopyAttributeValue(
                application, kAXFocusedUIElementAttribute as CFString, &value) == .success,
            let value, CFGetTypeID(value) == AXUIElementGetTypeID()
        else {
            return nil
        }
        let element = (value as! AXUIElement)
        AXUIElementSetMessagingTimeout(element, messagingTimeout)
        return element
    }

    /// The application-level element — creation and timeout setup in one place. `focusedElement`
    /// uses it internally, and the auto probe's Electron tree wake (the `AXManualAccessibility`
    /// write) gets its target element here, so the 50ms constant is inherited on that path too.
    static func applicationElement(ofProcess processID: pid_t) -> AXUIElement {
        let application = AXUIElementCreateApplication(processID)
        AXUIElementSetMessagingTimeout(application, messagingTimeout)
        return application
    }

    /// `AXUIElementIsAttributeSettable` — a settability query that does not change the value. Every
    /// error folds into `false` (default-deny — for a probe verdict, "unknown" and "not possible"
    /// are on the same side).
    static func isAttributeSettable(_ element: AXUIElement, _ attribute: String) -> Bool {
        var settable = DarwinBoolean(false)
        guard AXUIElementIsAttributeSettable(element, attribute as CFString, &settable) == .success
        else {
            return false
        }
        return settable.boolValue
    }

    /// Attribute value lookup — every failure is a single `nil`. Callers have no reason to branch on
    /// the error code: each path has exactly one fallback (`.textArea` for the resolver, the
    /// stateless sequence for dispatch reads).
    static func copyValue(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success
        else {
            return nil
        }
        return value
    }
}
