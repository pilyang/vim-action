//
//  AXWriter.swift
//  VimAction
//

import ApplicationServices
import Foundation

/// **The single channel for AX attribute writes.** The only place that calls
/// `AXUIElementSetAttributeValue`.
///
/// The output channel invariant is one per primitive — synthetic event posting is
/// `ActionExecutor`, AX attribute writes are here, `NSPasteboard` writes are
/// `PasteWiseResolver`/`Clipboard`. Auditability comes not from "one type" but from **"one owner
/// per primitive"**: the CGEvent audit confirms that `post(tap:)` has zero callers outside
/// `ActionExecutor`, and the AX write audit confirms that `SetAttributeValue` has zero callers
/// outside this type.
///
/// **The reason it is not in `ActionExecutor` is the marker.** That type exists to enforce marking
/// right before posting, but an AX write never comes back to the tap, so the concepts of a marker
/// and an infinite loop do not exist for it. Putting a marker-less write into the marker type
/// would make "going through this type stamps a marker" false and invite the misreading that the
/// marker is involved in AX writes too.
///
/// Isolation is the same as the two read seams (`FocusedTextReader`, `ViewportReader`) — writes
/// happen only on the post serial queue, so this value crosses to the queue. The closure's
/// non-`Sendable` parameters (`AXUIElement`, `CFTypeRef`) are passed **within the same
/// isolation**, so it is not a crossing (same shape as `ActionExecutor`'s
/// `@Sendable (CGEvent) -> Void`).
///
/// It is an injection seam for the same reason as the read side — writing to real AX would make
/// tests depend on real-device permissions and the developer machine's focus state, and above all
/// **it would edit the developer's real documents**.
nonisolated struct AXWriter: Sendable {
    private let setAttributeValue: @Sendable (AXUIElement, String, CFTypeRef) -> AXError

    init(
        write: @escaping @Sendable (AXUIElement, String, CFTypeRef) -> AXError = AXWriter
            .writeViaAccessibility
    ) {
        self.setAttributeValue = write
    }

    /// **`AXError` goes out raw — classifying it is not this type's responsibility.**
    ///
    /// The read seams fold every failure into a single `nil` because the consumer has only one
    /// fallback (give up refinement and go to the stateless sequence). For writes the consumer's
    /// behavior branches — an unsupported skip and a failure report are different paths, and that
    /// check is a default-deny whitelist verified as a table by the adapter's pure function
    /// (`20260813_ax-write-failure-whitelist-no-fallback-axes.md`). Classifying, logging or
    /// reporting here would hide that table inside the channel where it cannot be tested.
    ///
    /// **The element is taken as an `AXUIElement`, not a pid.** Because the read (offset
    /// computation) and the write must use the same element handle, the window for writing a
    /// computed range into the wrong element when focus moved in between is closed structurally.
    /// Not putting an element-acquisition API on this type is the other half of that contract —
    /// the element always comes from `AXRead.focusedElement`, and through that link the 50ms
    /// single messaging timeout is inherited by the write path too.
    func write(_ element: AXUIElement, _ attribute: String, _ value: CFTypeRef) -> AXError {
        setAttributeValue(element, attribute, value)
    }

    /// Writes a range (a caret when the length is 0) to `AXSelectedTextRange` — **the only
    /// convenience method**.
    ///
    /// The AX adapter's only means of execution is a range/caret write, so this is the only
    /// wrapper needed now (the text write `AXSelectedText` is not adopted — the rich clipboard and
    /// the app's undo stack registration are preserved only when the app is the one filling the
    /// clipboard). Wrappers for other attribute writes are added when they become needed.
    ///
    /// Taking an `NSRange` mirrors the read seam — its `copyRange` narrows `CFRange` to `NSRange`
    /// on the way out, so the write widens it back on the way in. All values the consumer (the
    /// offset layer) handles are `NSRange` (`FocusedText.selection`, `windowRange`), so the
    /// conversion stays closed inside the channel.
    ///
    /// An `AXValueCreate` failure folds into `.failure`. It is practically impossible for a valid
    /// `CFRange`, but the result is optional so the branch is needed, and even though no AX call
    /// went out it counts as "tried to execute and it broke", so a code subject to real reporting
    /// is the honest mapping.
    func writeSelectedTextRange(_ element: AXUIElement, _ range: NSRange) -> AXError {
        var cfRange = CFRange(location: range.location, length: range.length)
        guard let value = AXValueCreate(.cfRange, &cfRange) else { return .failure }
        return write(element, kAXSelectedTextRangeAttribute, value)
    }

    /// Production implementation. The messaging timeout is not set here — the element arrives
    /// with it already set, having come through `AXRead.focusedElement` (that is why element
    /// acquisition is not on this type).
    @Sendable
    static func writeViaAccessibility(
        _ element: AXUIElement, _ attribute: String, _ value: CFTypeRef
    ) -> AXError {
        AXUIElementSetAttributeValue(element, attribute as CFString, value)
    }
}
