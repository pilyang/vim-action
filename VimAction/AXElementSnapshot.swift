//
//  AXElementSnapshot.swift
//  VimAction
//

import ApplicationServices
import Foundation

/// **Per-action lazy, once-only memo** of the AX write target element — the same shape as
/// `FocusedTextSnapshot` and `ViewportSnapshot`.
///
/// There are two reasons to snapshot the element. (1) Within one action, the read for offset
/// computation and the write must use **the same element handle**; that closes the window in which
/// focus moves in between and a range is written to the wrong element (the other half of
/// `AXWriter.write`'s element contract). (2) **Failure is memoized too** — otherwise, in an app that
/// does not expose a focused element, one action pays the 50ms cap once per query.
///
/// The once-per-action lifetime matches `FocusedTextSnapshot`: the element itself is mostly stable
/// during a burst, but if the failure memo and cap closed on a different unit than the caret read,
/// a state would arise where "the element is remembered as alive, yet every read fails".
///
/// The acquisition seam is injected for the same reason as for the reader and writer — the default is
/// the real implementation, and tests make up elements without real AX (and without TCC).
/// `AXUIElementCreateApplication` makes no IPC, so it is safe fake material for headless runs.
nonisolated final class AXElementSnapshot {
    private let processID: pid_t?
    private let acquire: @Sendable (pid_t) -> AXUIElement?

    /// Double optional — outer `nil` means "not asked yet", inner `nil` means "asked and failed"
    /// (same rule as `FocusedTextSnapshot.cached`).
    private var cached: AXUIElement??

    init(
        processID: pid_t?,
        acquire: @escaping @Sendable (pid_t) -> AXUIElement? = AXRead.focusedElement(ofProcess:)
    ) {
        self.processID = processID
        self.acquire = acquire
    }

    /// Calls AX only on the first query. Without a pid it never calls at all.
    func value() -> AXUIElement? {
        if let cached { return cached }
        guard let processID else {
            cached = .some(nil)
            return nil
        }
        let element = acquire(processID)
        cached = .some(element)
        return element
    }
}

/// **Per-action window around the caret** for the AX write path — same lifetime and memo rules as
/// `FocusedTextSnapshot`, with two differences: (1) it gets the element from `AXElementSnapshot`, so it
/// uses **the same handle as the write**; (2) the window radius is `FocusedTextReader.axWindowRadius` (4096).
///
/// Taking an element rather than a pid is the core contract (`FocusedTextReader.read(_:radius:)` doc):
/// re-acquiring by pid could split the element whose offsets were computed from the element written to.
/// As a bonus, the `focusedElement` round trip stays at one per action.
///
/// **It is also a contract that its consumers never overlap with the keyboard path's
/// `FocusedTextSnapshot` (256)** — an action asking both doubles the round trips. Only the side the
/// execution plan picked is asked.
nonisolated final class AXWindowSnapshot {
    private let element: AXElementSnapshot
    private let read: @Sendable (AXUIElement) -> FocusedText?

    /// Double optional like `FocusedTextSnapshot.cached` — failure is memoized too.
    private var cached: FocusedText??

    init(
        element: AXElementSnapshot,
        read: @escaping @Sendable (AXUIElement) -> FocusedText? = {
            FocusedTextReader.read($0, radius: FocusedTextReader.axWindowRadius)
        }
    ) {
        self.element = element
        self.read = read
    }

    func value() -> FocusedText? {
        if let cached { return cached }
        let value = element.value().flatMap { read($0) }
        cached = .some(value)
        return value
    }
}
