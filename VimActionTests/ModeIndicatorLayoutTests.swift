//
//  ModeIndicatorLayoutTests.swift
//  VimActionTests
//

import CoreGraphics
import Testing

@testable import VimAction

/// The pure layer of overlay placement. It calls neither AppKit nor AX, so every screen setup is a fixture —
/// tying it to a real machine's display arrangement would make CI and development machines disagree.
struct ModeIndicatorLayoutTests {
    /// A single main display (AppKit coordinates: origin (0,0), height 1000).
    private let primary = CGRect(x: 0, y: 0, width: 1600, height: 1000)
    /// A secondary display attached to the **left** of the main screen — in this arrangement AX x becomes negative.
    private let secondaryOnLeft = CGRect(x: -1200, y: 0, width: 1200, height: 1000)
    private var primaryMaxY: CGFloat { primary.maxY }
    /// The band the menu bar takes — `visibleFrame` is this much lower than `frame`.
    private let menuBarHeight: CGFloat = 25

    /// Screen fixture. Reproduces the split between the axis used to choose (`frame`) and the axis used to place (`visibleFrame`).
    private func screen(_ frame: CGRect) -> ModeIndicatorLayout.Screen {
        .init(
            frame: frame,
            visibleFrame: CGRect(
                x: frame.minX, y: frame.minY,
                width: frame.width, height: frame.height - menuBarHeight))
    }

    private var primaryScreen: ModeIndicatorLayout.Screen { screen(primary) }
    private var secondaryScreen: ModeIndicatorLayout.Screen { screen(secondaryOnLeft) }

    private let badge = CGSize(width: 80, height: 22)

    /// The typical measured case — a caret inside the element (AX coordinates).
    private let element = CGRect(x: 100, y: 200, width: 300, height: 40)
    private let window = CGRect(x: 50, y: 100, width: 800, height: 600)
    private let caret = CGRect(x: 150, y: 210, width: 1, height: 18)

    // MARK: - Ladder

    @Test("The flash ladder goes caret → element → window → none")
    func caretFirstLadderPrefersCaretThenElementThenWindow() {
        #expect(
            ModeIndicatorLayout.anchor(
                .init(element: element, window: window, caret: caret), for: .caretFirst)
                == .caret(caret))
        #expect(
            ModeIndicatorLayout.anchor(.init(element: element, window: window), for: .caretFirst)
                == .element(element))
        #expect(
            ModeIndicatorLayout.anchor(.init(window: window), for: .caretFirst) == .window(window))
        #expect(ModeIndicatorLayout.anchor(.init(), for: .caretFirst) == nil)
    }

    /// If the badge followed the caret it would have to re-read on every key and every scroll — the badge does not look at the caret.
    @Test("The badge ladder goes element → window → none and does not look at the caret")
    func elementFirstLadderIgnoresCaret() {
        #expect(
            ModeIndicatorLayout.anchor(
                .init(element: element, window: window, caret: caret), for: .elementFirst)
                == .element(element))
        #expect(
            ModeIndicatorLayout.anchor(.init(window: window, caret: caret), for: .elementFirst)
                == .window(window))
        #expect(ModeIndicatorLayout.anchor(.init(caret: caret), for: .elementFirst) == nil)
    }

    /// Some apps report a 0×0 element — a badge attached to that rect looks like it floats in a corner of
    /// the screen, so it is not accepted as a rung and must fall to the window.
    @Test("A rect with no area does not count as a rung")
    func degenerateRectFallsThrough() {
        let empty = CGRect(x: 100, y: 200, width: 0, height: 0)
        let zeroHeight = CGRect(x: 100, y: 200, width: 300, height: 0)

        #expect(
            ModeIndicatorLayout.anchor(.init(element: empty, window: window), for: .elementFirst)
                == .window(window))
        #expect(
            ModeIndicatorLayout.anchor(
                .init(element: zeroHeight, window: window), for: .elementFirst)
                == .window(window))
        #expect(
            ModeIndicatorLayout.anchor(.init(element: empty, window: empty), for: .elementFirst)
                == nil)
    }

    // MARK: - Caret validity

    /// The Slack composer reports its caret as 0×18, and that is the correct caret — width is not checked.
    @Test("A zero-width caret is usable")
    func zeroWidthCaretIsUsable() {
        let slack = CGRect(x: 150, y: 210, width: 0, height: 18)
        #expect(ModeIndicatorLayout.isUsableCaret(slack, element: element))
        #expect(
            ModeIndicatorLayout.anchor(.init(element: element, caret: slack), for: .caretFirst)
                == .caret(slack))
    }

    @Test("A zero-height caret does not count")
    func zeroHeightCaretIsRejected() {
        let flat = CGRect(x: 150, y: 210, width: 1, height: 0)
        #expect(ModeIndicatorLayout.isUsableCaret(flat, element: element) == false)
        #expect(
            ModeIndicatorLayout.anchor(.init(element: element, caret: flat), for: .caretFirst)
                == .element(element))
    }

    /// When the selection is at the end of the content, the marker path returns the whole element rect instead of the caret — using that
    /// degenerate value as the caret makes the pill appear below the input field.
    @Test("A caret equal to the element rect does not count")
    func caretEqualToElementIsRejected() {
        #expect(ModeIndicatorLayout.isUsableCaret(element, element: element) == false)
        #expect(
            ModeIndicatorLayout.anchor(.init(element: element, caret: element), for: .caretFirst)
                == .element(element))
    }

    /// A caret scrolled out of view, or a garbage value, must not float outside the input field.
    @Test("A caret outside the element does not count")
    func caretOutsideElementIsRejected() {
        let scrolledOut = CGRect(x: 150, y: 500, width: 1, height: 18)
        #expect(ModeIndicatorLayout.isUsableCaret(scrolledOut, element: element) == false)
        #expect(
            ModeIndicatorLayout.anchor(
                .init(element: element, caret: scrolledOut), for: .caretFirst)
                == .element(element))
    }

    /// Without an element rect, or with one of no area, "is it inside" cannot be asked — only height is checked.
    @Test("When the element rect is not usable, only the caret's height is checked")
    func caretWithUnusableElementNeedsOnlyHeight() {
        let empty = CGRect(x: 100, y: 200, width: 0, height: 0)
        #expect(ModeIndicatorLayout.isUsableCaret(caret, element: nil))
        #expect(ModeIndicatorLayout.isUsableCaret(caret, element: empty))
        #expect(
            ModeIndicatorLayout.anchor(.init(element: empty, caret: caret), for: .caretFirst)
                == .caret(caret))
    }

    // MARK: - Placement (AX coordinates: y grows downward)

    /// The same spot where macOS shows its indicator below the caret when switching input sources.
    @Test("The caret rung goes right below the caret, left-aligned")
    func caretPillSitsBelowCaretLeftAligned() {
        let frame = ModeIndicatorLayout.badgeFrameInAXSpace(anchor: .caret(caret), size: badge)

        #expect(frame.minX == caret.minX)
        #expect(frame.minY == caret.maxY + 4)
        #expect(frame.size == badge)
    }

    /// Overlapping the text area would hide the characters the user is typing — so it goes **outside** the element, above it.
    @Test("The element rung goes outside the element, top right")
    func elementBadgeSitsOutsideTopRight() {
        let frame = ModeIndicatorLayout.badgeFrameInAXSpace(anchor: .element(element), size: badge)

        #expect(frame.maxX == element.maxX)  // right-aligned
        #expect(frame.maxY < element.minY)  // above the element top (in AX, minY is the top)
        #expect(frame.size == badge)
    }

    /// Outside the window, it would not read as the state of any particular window.
    @Test("The window rung goes inside the window, top right")
    func windowBadgeSitsInsideTopRight() {
        let frame = ModeIndicatorLayout.badgeFrameInAXSpace(anchor: .window(window), size: badge)

        #expect(frame.maxX < window.maxX)
        #expect(frame.minX > window.minX)
        #expect(frame.minY > window.minY)
        #expect(frame.maxY < window.maxY)
    }

    // MARK: - Coordinate conversion

    @Test("AX → AppKit flips by the main screen height alone")
    func flipUsesPrimaryScreenHeight() {
        let rect = CGRect(x: 100, y: 200, width: 300, height: 40)
        let flipped = ModeIndicatorLayout.flip(rect, primaryScreenMaxY: primaryMaxY)

        #expect(flipped.minX == 100)  // x is left untouched
        #expect(flipped.minY == primaryMaxY - rect.maxY)  // 1000 - 240 = 760
        #expect(flipped.size == rect.size)
    }

    /// On a secondary screen to the left of the main display, AX x is negative. It was measured that the **same** global
    /// conversion, with no per-display conversion, aligns to the pixel — a negative x must be preserved as is.
    @Test("A secondary display (negative AX x) uses the same global conversion")
    func flipPreservesNegativeXOnSecondaryDisplay() {
        let rect = CGRect(x: -900, y: 300, width: 300, height: 40)
        let flipped = ModeIndicatorLayout.flip(rect, primaryScreenMaxY: primaryMaxY)

        #expect(flipped.minX == -900)
        #expect(flipped.minY == primaryMaxY - rect.maxY)  // 1000 - 340 = 660
    }

    // MARK: - Clamp

    /// The reference is **the screen the anchor is on**, not the main screen — clamping to the main screen would show
    /// a secondary display's badge one whole screen away from its anchor.
    @Test("Clamping pushes into the screen the anchor is on")
    func clampUsesScreenContainingAnchor() {
        let screens = [primaryScreen, secondaryScreen]
        // An anchor straddling the right edge of the secondary screen, and a badge sticking out past it.
        let anchor = CGRect(x: -200, y: 500, width: 180, height: 40)
        let frame = CGRect(x: -40, y: 500, width: badge.width, height: badge.height)

        let clamped = ModeIndicatorLayout.clamp(frame, nearAnchor: anchor, screens: screens)

        #expect(clamped.maxX == secondaryOnLeft.maxX)
        #expect(clamped.minY == frame.minY)  // already inside vertically, so unchanged
        #expect(clamped.size == frame.size)
    }

    @Test("A badge above the screen comes down into the screen")
    func clampPullsBadgeBackFromTopEdge() {
        let anchor = CGRect(x: 100, y: 960, width: 300, height: 40)
        let frame = CGRect(x: 100, y: 990, width: badge.width, height: badge.height)

        let clamped = ModeIndicatorLayout.clamp(frame, nearAnchor: anchor, screens: [primaryScreen])

        // Not the screen's **top edge** but the top edge of `visibleFrame` — a pill behind the menu bar is
        // invisible and reads as a broken feature.
        #expect(clamped.maxY == primaryScreen.visibleFrame.maxY)
        #expect(clamped.minX == frame.minX)
    }

    /// The very reason the choosing axis and the placing axis are split — an anchor in the menu bar band does not intersect
    /// that screen's `visibleFrame`, so if containment were also checked against `visibleFrame` the anchor would
    /// not find its own display, fall to `screens.first` (the main screen), and the pill would jump a whole screen.
    @Test("An anchor in the menu bar band stays on its own display and is pushed below the band")
    func clampKeepsMenuBarBandAnchorOnItsOwnScreen() {
        // An anchor inside the secondary screen's menu bar band (975~1000) — it does not overlap the main screen.
        let anchor = CGRect(x: -600, y: 980, width: 300, height: 18)
        let frame = CGRect(x: -400, y: 985, width: badge.width, height: badge.height)

        let clamped = ModeIndicatorLayout.clamp(
            frame, nearAnchor: anchor, screens: [primaryScreen, secondaryScreen])

        // ⓐ It does not jump to the main screen (`screens.first`).
        #expect(clamped.minX == frame.minX)
        #expect(secondaryOnLeft.contains(clamped))
        // ⓑ It sits right below that screen's menu bar band.
        #expect(clamped.maxY == secondaryScreen.visibleFrame.maxY)
    }

    // MARK: - Whole pipeline

    /// The last rung of the ladder — with nowhere to attach, no overlay is shown.
    @Test("Without an anchor there is no panel frame")
    func noAnchorMeansNoPanel() {
        #expect(
            ModeIndicatorLayout.panelFrame(
                anchors: .init(), ladder: .caretFirst, size: badge, screens: [primaryScreen],
                primaryScreenMaxY: primaryMaxY) == nil)
    }

    @Test("The whole pipeline for an element anchor yields a frame inside the screen")
    func panelFrameEndToEnd() {
        let frame = ModeIndicatorLayout.panelFrame(
            anchors: .init(element: element), ladder: .elementFirst, size: badge,
            screens: [primaryScreen], primaryScreenMaxY: primaryMaxY)

        let expected = ModeIndicatorLayout.clamp(
            ModeIndicatorLayout.flip(
                ModeIndicatorLayout.badgeFrameInAXSpace(anchor: .element(element), size: badge),
                primaryScreenMaxY: primaryMaxY),
            nearAnchor: ModeIndicatorLayout.flip(element, primaryScreenMaxY: primaryMaxY),
            screens: [primaryScreen])
        #expect(frame == expected)
        #expect(primaryScreen.visibleFrame.contains(frame!))
    }

    /// A zero-width caret on a secondary display (Slack) — screen selection must find its own display even from a zero-width anchor
    /// so the pill does not jump to the main screen (relies on the zero-width behavior of `CGRect.intersects`).
    @Test("A zero-width caret on a secondary display also sits inside that screen")
    func caretPanelFrameEndToEnd() {
        let element = CGRect(x: -900, y: 300, width: 300, height: 40)
        let caret = CGRect(x: -800, y: 310, width: 0, height: 18)
        let frame = ModeIndicatorLayout.panelFrame(
            anchors: .init(element: element, caret: caret), ladder: .caretFirst, size: badge,
            screens: [primaryScreen, secondaryScreen], primaryScreenMaxY: primaryMaxY)

        let expected = ModeIndicatorLayout.flip(
            ModeIndicatorLayout.badgeFrameInAXSpace(anchor: .caret(caret), size: badge),
            primaryScreenMaxY: primaryMaxY)
        #expect(frame == expected)  // already inside the screen, so the clamp does not move it
        #expect(secondaryScreen.visibleFrame.contains(frame!))
    }

    // MARK: - Screen border

    @Test("The border surrounds the visibleFrame of the screen the anchor is on")
    func borderCoversVisibleFrameOfAnchorScreen() {
        let layout = ModeIndicatorLayout.screenBorderLayout(
            anchors: .init(element: element), labelSize: badge,
            screens: [primaryScreen, secondaryScreen], primaryScreenMaxY: primaryMaxY)

        // `visibleFrame`, not `frame` — with the top edge hidden behind the menu bar it would look three-sided.
        #expect(layout?.frame == primaryScreen.visibleFrame)
    }

    @Test("The corner label goes inside the border, top right")
    func borderLabelSitsInsideTopRightCorner() {
        let layout = ModeIndicatorLayout.screenBorderLayout(
            anchors: .init(element: element), labelSize: badge,
            screens: [primaryScreen], primaryScreenMaxY: primaryMaxY)!

        #expect(layout.labelFrame.size == badge)
        #expect(layout.frame.contains(layout.labelFrame))
        // Inside the line thickness, so it does not overlap the line.
        #expect(layout.frame.maxX - layout.labelFrame.maxX > ModeIndicatorLayout.borderStrokeWidth)
        #expect(layout.frame.maxY - layout.labelFrame.maxY > ModeIndicatorLayout.borderStrokeWidth)
        // Far from the left and bottom — it is the top-right corner.
        #expect(layout.labelFrame.minX > layout.frame.midX)
        #expect(layout.labelFrame.minY > layout.frame.midY)
    }

    /// The element is inside the window, so the element rung and the window rung are on the same display — the screen is chosen
    /// from the anchor rect alone, without reading more AX.
    @Test("The border follows an anchor on a secondary display")
    func borderFollowsAnchorToSecondaryDisplay() {
        let element = CGRect(x: -900, y: 300, width: 300, height: 40)
        let byElement = ModeIndicatorLayout.screenBorderLayout(
            anchors: .init(element: element), labelSize: badge,
            screens: [primaryScreen, secondaryScreen], primaryScreenMaxY: primaryMaxY)
        let window = CGRect(x: -1100, y: 100, width: 800, height: 600)
        let byWindow = ModeIndicatorLayout.screenBorderLayout(
            anchors: .init(window: window), labelSize: badge,
            screens: [primaryScreen, secondaryScreen], primaryScreenMaxY: primaryMaxY)

        #expect(byElement?.frame == secondaryScreen.visibleFrame)
        #expect(byWindow?.frame == secondaryScreen.visibleFrame)
    }

    /// If the anchor overlaps no screen (off screen), it is the first screen — a pure function must have a defined answer.
    @Test("With no overlapping screen it falls back to the first screen")
    func borderFallsBackToFirstScreenWhenNoneIntersects() {
        let offScreen = CGRect(x: 5000, y: 5000, width: 300, height: 40)
        let layout = ModeIndicatorLayout.screenBorderLayout(
            anchors: .init(element: offScreen), labelSize: badge,
            screens: [secondaryScreen, primaryScreen], primaryScreenMaxY: primaryMaxY)

        #expect(layout?.frame == secondaryScreen.visibleFrame)
    }

    /// The same ladder as the badge (element → window), so a caret alone gives no border either.
    @Test("Without an anchor there is no border")
    func borderWithoutAnchorIsNil() {
        #expect(
            ModeIndicatorLayout.screenBorderLayout(
                anchors: .init(), labelSize: badge, screens: [primaryScreen],
                primaryScreenMaxY: primaryMaxY) == nil)
        #expect(
            ModeIndicatorLayout.screenBorderLayout(
                anchors: .init(caret: caret), labelSize: badge, screens: [primaryScreen],
                primaryScreenMaxY: primaryMaxY) == nil)
    }

    // MARK: - Window border

    /// It does not climb the ladder — even with an element present, it surrounds the window rect itself.
    @Test("The window border surrounds the window rect as is even when there is an element")
    func windowBorderCoversWindowFrameEvenWithElement() {
        let layout = ModeIndicatorLayout.windowBorderLayout(
            anchors: .init(element: element, window: window, caret: caret), labelSize: badge,
            screens: [primaryScreen], primaryScreenMaxY: primaryMaxY)

        #expect(layout?.frame == ModeIndicatorLayout.flip(window, primaryScreenMaxY: primaryMaxY))
    }

    /// It is a "window border", so without a window there is nothing — it does not fall to the element or the screen.
    @Test("Without a window, or with one of no area, there is no window border")
    func windowBorderWithoutUsableWindowIsNil() {
        let flat = CGRect(x: 50, y: 100, width: 0, height: 600)
        for anchors in [
            ModeIndicatorLayout.Anchors(), .init(element: element), .init(element: element, window: flat),
        ] {
            #expect(
                ModeIndicatorLayout.windowBorderLayout(
                    anchors: anchors, labelSize: badge, screens: [primaryScreen],
                    primaryScreenMaxY: primaryMaxY) == nil)
        }
    }

    @Test("The window border's label goes inside the window, top right")
    func windowBorderLabelSitsInsideTopRightCorner() {
        let layout = ModeIndicatorLayout.windowBorderLayout(
            anchors: .init(window: window), labelSize: badge,
            screens: [primaryScreen], primaryScreenMaxY: primaryMaxY)!

        #expect(layout.labelFrame.size == badge)
        #expect(layout.frame.contains(layout.labelFrame))
        #expect(layout.frame.maxX - layout.labelFrame.maxX > ModeIndicatorLayout.borderStrokeWidth)
        #expect(layout.frame.maxY - layout.labelFrame.maxY > ModeIndicatorLayout.borderStrokeWidth)
        #expect(layout.labelFrame.minX > layout.frame.midX)
        #expect(layout.labelFrame.minY > layout.frame.midY)
    }

    /// A window on a secondary display (negative AX x) — the global flip as is, and the label clamp does not jump to the main screen.
    @Test("A window border on a secondary display sits inside that screen")
    func windowBorderOnSecondaryDisplay() {
        let window = CGRect(x: -1100, y: 100, width: 800, height: 600)
        let layout = ModeIndicatorLayout.windowBorderLayout(
            anchors: .init(window: window), labelSize: badge,
            screens: [primaryScreen, secondaryScreen], primaryScreenMaxY: primaryMaxY)!

        #expect(layout.frame == ModeIndicatorLayout.flip(window, primaryScreenMaxY: primaryMaxY))
        #expect(secondaryScreen.visibleFrame.contains(layout.labelFrame))
    }

    /// Even when the window reaches up into the menu bar band (AX y=0), the label does not go behind the menu bar.
    @Test("The label of a window straddling the menu bar band comes down below the band")
    func windowBorderLabelStaysBelowMenuBar() {
        let tall = CGRect(x: 50, y: 0, width: 800, height: 1000)
        let layout = ModeIndicatorLayout.windowBorderLayout(
            anchors: .init(window: tall), labelSize: badge,
            screens: [primaryScreen], primaryScreenMaxY: primaryMaxY)!

        #expect(layout.labelFrame.maxY <= primaryScreen.visibleFrame.maxY)
        #expect(layout.frame.contains(layout.labelFrame))
    }

    /// A small window only a little wider than the label — keeping the inset would push the label outside the window, where the panel edge clips it.
    /// The screen clamp cannot prevent this, so it is pushed once more by the window frame.
    @Test("In a small window the label is pushed inside the window")
    func windowBorderLabelIsClampedIntoSmallWindow() {
        let small = CGRect(x: 300, y: 300, width: 90, height: 50)
        let layout = ModeIndicatorLayout.windowBorderLayout(
            anchors: .init(window: small), labelSize: badge,
            screens: [primaryScreen], primaryScreenMaxY: primaryMaxY)!

        #expect(layout.frame.contains(layout.labelFrame))
    }
}
