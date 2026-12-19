//
//  ModeIndicatorBorderPanel.swift
//  VimAction
//

import AppKit

/// Persistent display for the border styles (window, screen) — draws an accent-color border and a
/// corner label pill together in **one** panel covering the caller's frame (the focused window's rect
/// or the display's `visibleFrame`). Both styles share one instance — the controller remembers which
/// form is showing.
///
/// The point is that the label is a subview of the same panel: one `hide()` removes the border and the
/// label together, so the label never lingers in a screen corner right after the style goes back to the
/// badge. The label always accompanies the border because of the PRD accessibility NFR (never
/// distinguish by color alone) — a border by itself cannot say which mode it is.
///
/// The non-activating panel setup comes from `ModeIndicatorPanel.makeOverlayPanel` — that setup is the
/// delicate part, so it is not built twice. The level is the badge's (`statusBar - 1`): the flash draws
/// above it. Since the panel covers the screen, `ignoresMouseEvents` matters especially — swallowing even
/// one click means the user clicked us instead of the app.
@MainActor
final class ModeIndicatorBorderPanel {
    private let panel: NSPanel
    private let border: ModeIndicatorBorderView
    private let pill: ModeIndicatorPillView

    init() {
        border = ModeIndicatorBorderView(frame: .zero)
        pill = ModeIndicatorPillView(style: .badge)
        border.addSubview(pill)
        panel = ModeIndicatorPanel.makeOverlayPanel(level: ModeIndicatorStyle.badge.windowLevel)
        panel.contentView = border
    }

    /// Shows the border at `frame` and the label at `labelFrame` and **leaves them there** — the same
    /// contract as the badge's `show` (no animation, no timer, idempotent). Both are screen coordinates;
    /// the label is moved into the panel's coordinates.
    func show(_ label: String, at frame: NSRect, labelFrame: NSRect, color: NSColor?) {
        setColor(color)
        pill.label = label
        pill.frame = labelFrame.offsetBy(dx: -frame.minX, dy: -frame.minY)
        panel.setFrame(frame, display: true)
        panel.orderFrontRegardless()
    }

    /// Swaps **only the color** while showing — the line and the corner label share a color, so it is
    /// set in one place (same contract as the pill's `setColor`: geometry is not touched).
    func setColor(_ color: NSColor?) {
        border.strokeColor = color
        pill.fillColor = color
    }

    /// Hides immediately — same reason and same contract as the badge's `hide`.
    func hide() {
        panel.orderOut(nil)
    }
}

/// The border line. Its color follows the pill's rule — the user's mode color, or when unset (`nil`)
/// the system accent color resolved in the appearance at draw time.
private final class ModeIndicatorBorderView: NSView {
    var strokeColor: NSColor? {
        didSet { needsDisplay = true }
    }

    override func draw(_ dirtyRect: NSRect) {
        // The line must sit fully inside bounds — if half is clipped outside the panel, it is half as thick.
        // Window and screen borders use the same corner radius (twice the line width) — on the window
        // border it does not look misaligned with the window corners either (real device), so it is not split by style.
        let width = ModeIndicatorLayout.borderStrokeWidth
        let path = NSBezierPath(
            roundedRect: bounds.insetBy(dx: width / 2, dy: width / 2),
            xRadius: width * 2, yRadius: width * 2)
        path.lineWidth = width
        (strokeColor ?? NSColor.controlAccentColor).setStroke()
        path.stroke()
    }
}
