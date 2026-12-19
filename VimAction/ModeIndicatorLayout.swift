//
//  ModeIndicatorLayout.swift
//  VimAction
//

import CoreGraphics

/// Placement computation for the mode indicator overlay — a **pure layer**. It calls neither
/// AppKit nor AX and exchanges only `CGRect`/`CGSize`; the caller passes the screen configuration
/// as an array of frames.
///
/// It is separated for testability: the ladder, placement, clamping and coordinate conversion are
/// table-verification targets that do not depend on the real device's display configuration or AX
/// responses, but reading `NSScreen` directly would tie tests to the display arrangement of the
/// machine running them (pure functions of the same kind as `MenuBarIndicator.resolve` and
/// `AXTrustVerdict.extentIsVisible`).
nonisolated enum ModeIndicatorLayout {
    /// Gap when a caret-rung pill appears below the caret (spike value).
    private static let caretGap: CGFloat = 4
    /// Gap when an element-rung badge appears outside above the element.
    private static let elementGap: CGFloat = 4
    /// Inset when a window-rung badge attaches inside the window's top-right (right, top).
    private static let windowInset = (horizontal: CGFloat(12), vertical: CGFloat(6))
    /// Stroke width of the border (window, screen). The panel reads this value when drawing too —
    /// the label inset derives from the stroke width, so if the two values lived separately the
    /// label would overlap the stroke.
    static let borderStrokeWidth: CGFloat = 4
    /// Distance of the border's corner label from the border's inner corner (stroke width +
    /// margin).
    private static let borderLabelInset: CGFloat = borderStrokeWidth + 8

    /// One screen (all AppKit coordinates). **The axis for choosing and the axis for placing
    /// differ**: `frame` decides which display an anchor belongs to, and `visibleFrame` is the
    /// range where the pill can actually be placed.
    ///
    /// The two axes are split because of the menu bar strip. When an app whose text view is the
    /// whole window (TextEdit) is maximized, the "outside above the element" rule sends the pill to
    /// the very top of the screen, that is, **behind the menu bar and the notch** — so the placing
    /// range must be `visibleFrame`. Conversely, if containment were also checked with
    /// `visibleFrame`, an anchor inside the menu bar strip would not find its own display and would
    /// fall back to the main screen, making the pill jump by a whole screen. The caller fills it by
    /// reading `NSScreen` on main.
    struct Screen: Sendable, Equatable {
        var frame: CGRect
        var visibleFrame: CGRect

        init(frame: CGRect, visibleFrame: CGRect) {
            self.frame = frame
            self.visibleFrame = visibleFrame
        }
    }

    /// What the geometry reader reads — rects in the **AX coordinate system** (top-left origin, y
    /// growing downward). `caret` is read only for requests with a flash — anchor events that only
    /// re-place the badge come with `nil`. `window` is read when the element is not usable, and for
    /// window-border-style requests.
    struct Anchors: Sendable, Equatable {
        var element: CGRect?
        var window: CGRect?
        var caret: CGRect?

        init(element: CGRect? = nil, window: CGRect? = nil, caret: CGRect? = nil) {
            self.element = element
            self.window = window
            self.caret = caret
        }
    }

    /// One rung chosen by the ladder. The placement rule differs per rung, so the result must keep
    /// **which rung** it is, not just the rect.
    enum Anchor: Equatable {
        case caret(CGRect)
        case element(CGRect)
        case window(CGRect)

        var rect: CGRect {
            switch self {
            case .caret(let rect), .element(let rect), .window(let rect): rect
            }
        }
    }

    /// The first rung of the ladder — **depends on which pill is asking.** The flash uses
    /// `caretFirst` (caret → element → window), the persistent badge `elementFirst` (element →
    /// window).
    ///
    /// The badge not following the caret is a decision: following it would mean re-reading AX on
    /// every key (and on every unobserved mouse scroll), and without re-reading the badge stays in
    /// the wrong place. A flash that disappears after 1 second has no such drift, so it can use the
    /// caret (`20260906_mode-indicator-anchor-ladder.md`). The cases are named after the first rung
    /// rather than the pill (flash/badge) so the case names do not collide with
    /// `ModeIndicatorStyle`.
    enum Ladder {
        case caretFirst
        case elementFirst
    }

    /// The anchor ladder — when a rung fails, go down to the next. The last one is "none".
    ///
    /// **Only rects with area count as a rung**: some apps report the element as 0×0 (or
    /// negative), and a badge attached to such a rect looks like it floats in a corner of the
    /// screen. Keeping this check here rather than in the reader is the contract — the reader
    /// passes on what AX answered as is, and only if the pure layer decides what is a usable
    /// anchor can it be verified as a table. The caret rung's validity (`isUsableCaret`) is the
    /// same.
    static func anchor(_ anchors: Anchors, for ladder: Ladder) -> Anchor? {
        if case .caretFirst = ladder, let caret = anchors.caret,
            isUsableCaret(caret, element: anchors.element)
        {
            return .caret(caret)
        }
        if let element = anchors.element, isUsable(element) { return .element(element) }
        if let window = anchors.window, isUsable(window) { return .window(window) }
        return nil
    }

    /// Whether a rect is fit to attach a badge to. **The only owner of this rule** — the geometry
    /// reader also uses it to decide "the element answered, so the window need not be read", so if
    /// it existed twice, the ladder could need a read the reader skipped.
    static func isUsable(_ rect: CGRect) -> Bool {
        rect.width > 0 && rect.height > 0
    }

    /// Whether a caret rect counts as a rung. The same contract as `isUsable` — the reader tries
    /// three caret variants in turn (`(loc,1)` → `(loc-1,1)` → text marker) and uses this to decide
    /// whether to move on to the next variant, so there is one copy of the rule, here.
    ///
    /// - **Height alone is enough** — Slack's composer reports the caret as 0×18, and that is the
    ///   exact caret.
    /// - **Not if it equals the element rect** — when the selection is at the end of the content,
    ///   the marker path degenerates to the whole element rect instead of the caret (measured on
    ///   Chromium).
    /// - **If the element rect is usable, it must lie within it** — a caret scrolled out of view or
    ///   a garbage value must not float outside the input field. `CGRect.intersects` returns true
    ///   even for a zero-width rect (confirmed on this platform).
    static func isUsableCaret(_ caret: CGRect, element: CGRect?) -> Bool {
        guard caret.height > 0, caret != element else { return false }
        guard let element, isUsable(element) else { return true }
        return caret.intersects(element)
    }

    /// Badge placement per rung (AX coordinate system).
    ///
    /// - Caret rung: **right below** the caret, left-aligned — the same spot as the indicator macOS
    ///   shows below the caret when switching input sources. At the start of a line, `(loc-1,1)`
    ///   is the newline character, so the rect is at the end of the previous line and the pill
    ///   appears there too — a quirk accepted after measurement, not special-cased.
    /// - Element rung: **outside, top-right** of the element — aligned to the right edge and lifted
    ///   above the element's top. Overlapping the text area would cover the characters the user is
    ///   typing.
    /// - Window rung: **inside, top-right** of the window — outside the window it would be
    ///   unreadable which window's state it is.
    static func badgeFrameInAXSpace(anchor: Anchor, size: CGSize) -> CGRect {
        switch anchor {
        case .caret(let caret):
            return CGRect(
                x: caret.minX, y: caret.maxY + caretGap,
                width: size.width, height: size.height)
        case .element(let element):
            return CGRect(
                x: element.maxX - size.width,
                y: element.minY - size.height - elementGap,
                width: size.width, height: size.height)
        case .window(let window):
            return CGRect(
                x: window.maxX - size.width - windowInset.horizontal,
                y: window.minY + windowInset.vertical,
                width: size.width, height: size.height)
        }
    }

    /// AX (top-left origin) → AppKit (bottom-left origin). **A global conversion that flips by the
    /// main screen's height alone**, measured to be pixel-aligned even on a secondary display
    /// attached to the left of the main display (negative AX x) — no per-display conversion is
    /// needed (`20260906_mode-indicator-anchor-ladder.md`).
    static func flip(_ rect: CGRect, primaryScreenMaxY: CGFloat) -> CGRect {
        CGRect(
            x: rect.minX, y: primaryScreenMaxY - rect.maxY,
            width: rect.width, height: rect.height)
    }

    /// The screen the anchor belongs to — the check axis is `frame` (the menu bar strip reason in
    /// the `Screen` comment). Kept in one place so the clamp and the screen border choose the
    /// screen by the same rule.
    private static func screen(near anchor: CGRect, in screens: [Screen]) -> Screen? {
        screens.first { $0.frame.intersects(anchor) }
    }

    /// Pushes the pill into **the `visibleFrame` of the screen the anchor is on** (all AppKit
    /// coordinates).
    ///
    /// Not using the main screen is the point: clamping an anchor at a window corner on a secondary
    /// display to the main screen would make the pill appear a whole screen away from the anchor.
    /// If no screen overlaps the anchor (the anchor is off screen), it falls back to the screen
    /// overlapping the pill, and failing that, the main screen.
    ///
    /// **Screen selection is on the `frame` axis in all three rungs; only the pushing range is
    /// `visibleFrame`** — see the menu bar strip reason in the `Screen` comment.
    static func clamp(_ frame: CGRect, nearAnchor anchor: CGRect, screens: [Screen]) -> CGRect {
        guard
            let screen = screen(near: anchor, in: screens)
                ?? screens.first(where: { $0.frame.intersects(frame) }) ?? screens.first
        else {
            // An empty screen list does not happen on a real device, but this is a pure function,
            // so the answer must be defined.
            return frame
        }
        return clamp(frame, into: screen.visibleFrame)
    }

    /// Pushes the rect into `bounds` — when `bounds` is smaller than the rect, aligns to the left
    /// and bottom edges.
    private static func clamp(_ rect: CGRect, into bounds: CGRect) -> CGRect {
        CGRect(
            x: min(max(rect.minX, bounds.minX), max(bounds.maxX - rect.width, bounds.minX)),
            y: min(max(rect.minY, bounds.minY), max(bounds.maxY - rect.height, bounds.minY)),
            width: rect.width, height: rect.height)
    }

    /// The single entry point for pill placement called by the controller — ladder → placement →
    /// coordinate conversion → clamp. `nil` when there is no anchor, and then the overlay is not
    /// shown (the ladder's last rung, "none").
    ///
    /// The caller reads `NSScreen` on main and passes `screens` and `primaryScreenMaxY`.
    /// `primaryScreenMaxY` is **`frame`'s maxY** — it is the reference for flipping the coordinate
    /// system, not a placement range, so passing `visibleFrame` here would shift every coordinate
    /// by the menu bar height.
    static func panelFrame(
        anchors: Anchors, ladder: Ladder, size: CGSize, screens: [Screen],
        primaryScreenMaxY: CGFloat
    ) -> CGRect? {
        guard let anchor = anchor(anchors, for: ladder) else { return nil }
        let badge = flip(
            badgeFrameInAXSpace(anchor: anchor, size: size),
            primaryScreenMaxY: primaryScreenMaxY)
        return clamp(
            badge, nearAnchor: flip(anchor.rect, primaryScreenMaxY: primaryScreenMaxY),
            screens: screens)
    }

    /// Placement of the border styles (window, screen) (all AppKit screen coordinates). `frame` is
    /// the range the border panel covers, and `labelFrame` is the label pill in its inner top-right
    /// corner.
    struct BorderLayout: Equatable {
        var frame: CGRect
        var labelFrame: CGRect
    }

    /// The label spot in the border's inner top-right corner — the same rule for window and screen
    /// borders.
    private static func borderLabelFrame(in frame: CGRect, labelSize: CGSize) -> CGRect {
        CGRect(
            x: frame.maxX - borderLabelInset - labelSize.width,
            y: frame.maxY - borderLabelInset - labelSize.height,
            width: labelSize.width, height: labelSize.height)
    }

    /// Screen border placement — chooses the anchor with the persistent badge's ladder (element →
    /// window) and surrounds **the `visibleFrame` of the display that anchor belongs to**. Without
    /// an anchor there is nothing, as with the badge.
    ///
    /// The screen is chosen by the anchor rect alone — no further AX reads. The element is inside
    /// the window, so the element rung and the window rung are on the same display. If no screen
    /// overlaps, it falls back to the first screen (the clamp's middle rung, "the screen
    /// overlapping the pill", means nothing here — the border frame is the screen).
    ///
    /// Why `visibleFrame` and not `frame`: surrounding `frame` would hide the top edge behind the
    /// menu bar and the bottom edge behind the Dock, making the border look three-sided. The label
    /// sits inside by the inset, so it does not overlap the menu bar.
    static func screenBorderLayout(
        anchors: Anchors, labelSize: CGSize, screens: [Screen], primaryScreenMaxY: CGFloat
    ) -> BorderLayout? {
        guard let anchor = anchor(anchors, for: .elementFirst) else { return nil }
        let anchorFrame = flip(anchor.rect, primaryScreenMaxY: primaryScreenMaxY)
        guard let screen = screen(near: anchorFrame, in: screens) ?? screens.first else {
            return nil
        }
        let frame = screen.visibleFrame
        return BorderLayout(frame: frame, labelFrame: borderLabelFrame(in: frame, labelSize: labelSize))
    }

    /// Window border placement — does not use the ladder and surrounds **the focused window's rect
    /// itself**. With no window or no area, there is nothing. Having no fallback is the contract:
    /// surrounding the element or the screen for a "window border" is not the style the user
    /// picked (the same answer, "none", as the badge without an anchor).
    ///
    /// The window frame is not clamped — a window that goes off screen should have its border cut
    /// off by as much. The label is pushed twice: into the `visibleFrame` of the anchor's screen
    /// (so the label stays visible even when the window's top-right is behind the menu bar or off
    /// screen), and then into the window frame (in a window narrower than the label width plus the
    /// inset, a label that goes outside the panel is cut at the panel's edge — the screen clamp
    /// cannot prevent that).
    static func windowBorderLayout(
        anchors: Anchors, labelSize: CGSize, screens: [Screen], primaryScreenMaxY: CGFloat
    ) -> BorderLayout? {
        guard let window = anchors.window, isUsable(window) else { return nil }
        let frame = flip(window, primaryScreenMaxY: primaryScreenMaxY)
        let onScreen = clamp(
            borderLabelFrame(in: frame, labelSize: labelSize), nearAnchor: frame, screens: screens)
        return BorderLayout(frame: frame, labelFrame: clamp(onScreen, into: frame))
    }
}
