//
//  ModeIndicatorPanel.swift
//  VimAction
//

import AppKit

/// The difference in appearance between the two pill layers. Only size, corners and window level
/// differ, and the rest (non-activating panel setup, display path) is the same, so one value
/// separates them. (Whether the persistent display is a badge or a window/screen border is a
/// different axis — `ModeIndicatorPresentationStyle`.)
///
/// **The badge sitting one level lower is the only guarantee that "the flash is drawn above the
/// badge".** At the same level it would depend on the order of the last `orderFrontRegardless()`,
/// and it flips when the window moves and the badge is placed again later. In an app without a
/// caret, both pills attach to the element's top-right corner aligned right and bottom, and the
/// flash is larger in both directions, so it fully covers the badge — for 1 second after a switch
/// only the flash is visible, and the badge shows as it fades out. In an app with a caret, the
/// flash is under the caret and the badge at the element's corner, so for 1 second after a switch
/// the same label appears twice — a direct result of the decision that the flash starts from the
/// caret and the badge from the element (`20260906_mode-indicator-anchor-ladder.md`). The border
/// style's corner label is also badge style and at the same level.
enum ModeIndicatorStyle {
    /// Shown at the moment of a mode switch. One step larger and bolder.
    case flash
    /// Persistent while not in Insert. One step smaller and lighter — it stays up the whole time,
    /// so it must not become noise.
    case badge

    var font: NSFont {
        switch self {
        case .flash: .boldSystemFont(ofSize: 12)
        case .badge: .systemFont(ofSize: 10, weight: .semibold)
        }
    }

    /// Padding around the label (horizontal, vertical).
    var padding: (horizontal: CGFloat, vertical: CGFloat) {
        switch self {
        case .flash: (10, 5)
        case .badge: (7, 3)
        }
    }

    var cornerRadius: CGFloat {
        switch self {
        case .flash: 6
        case .badge: 5
        }
    }

    /// Same level as the menu bar — it must be visible above full-screen apps too. Only the badge
    /// is one level lower.
    var windowLevel: NSWindow.Level {
        switch self {
        case .flash: .statusBar
        case .badge: NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue - 1)
        }
    }
}

/// The pill that draws the mode label. Because of the PRD accessibility NFR of not distinguishing
/// by color alone, **text always accompanies it**, so the background stretches to fit the label
/// width (`size(for:style:)` owns that width). For the same reason the text color is not fixed but
/// derived from the accent color (`textColor(on:)`).
///
/// It is not `private` because the border panel uses the same view as its corner label — if pill
/// drawing (accent color, text color, size) existed twice, fixing only one would still compile.
final class ModeIndicatorPillView: NSView {
    private let style: ModeIndicatorStyle

    var label = "" {
        didSet {
            guard label != oldValue else { return }
            needsDisplay = true
        }
    }

    /// The mode color the user chose. `nil` means unset — then it is drawn with the system accent
    /// color.
    var fillColor: NSColor? {
        didSet { needsDisplay = true }
    }

    init(style: ModeIndicatorStyle) {
        self.style = style
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used — created only in code") }

    /// Size of the panel holding the label — **the value the controller passes to the pure
    /// layout**. The view, not the layout, decides the badge size because the font metrics live
    /// here; the pure layer only receives the size and uses it.
    static func size(for label: String, style: ModeIndicatorStyle) -> CGSize {
        let text = (label as NSString).size(withAttributes: [.font: style.font])
        let padding = style.padding
        return CGSize(
            width: ceil(text.width) + padding.horizontal * 2,
            height: ceil(text.height) + padding.vertical * 2)
    }

    override func draw(_ dirtyRect: NSRect) {
        // The accent color is a dynamic color, so it must be resolved **in the appearance at draw
        // time** — which is why both the background color and the text color are decided here.
        // A user color is fixed sRGB and needs no such resolution, but the text color derivation
        // below runs in the same place in both cases.
        let background = fillColor ?? NSColor.controlAccentColor
        background.setFill()
        NSBezierPath(
            roundedRect: bounds, xRadius: style.cornerRadius, yRadius: style.cornerRadius
        ).fill()
        let attributes: [NSAttributedString.Key: Any] = [
            .font: style.font, .foregroundColor: ModeIndicatorPanel.textColor(on: background),
        ]
        let text = label as NSString
        let size = text.size(withAttributes: attributes)
        text.draw(
            at: NSPoint(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2),
            withAttributes: attributes)
    }
}

/// A non-activating overlay panel that shows the mode label.
///
/// **Never taking the frontmost app away is why this type exists** — it uses only
/// `.nonactivatingPanel` + `orderFrontRegardless()` and never calls `makeKey…` or the
/// `NSApp.activate` family. If VimAction were activated, `FrontmostAppGate`'s frontmost cache
/// would be overwritten with itself, shaking the per-app disable check and the menu's
/// conveniences. The setup combination is exactly what the spike verified by cycling 7 apps at a
/// 200ms period (`20260906_mode-indicator-anchor-ladder.md`).
///
/// There are two instances — one for the flash and one for the persistent badge. Only the style
/// differs and the rest is the same, so the type is not split. Only the border panel
/// (`ModeIndicatorBorderPanel`) has different content and thus a different type, but it gets its
/// panel setup from the single `makeOverlayPanel` below — that setup is the delicate part of this
/// file, and if it existed twice, fixing only one would still compile.
@MainActor
final class ModeIndicatorPanel {
    /// Fade in → hold → fade out. About 1 second in total (used only by `flash`).
    private static let fadeIn: TimeInterval = 0.15
    private static let hold: TimeInterval = 0.7
    private static let fadeOut: TimeInterval = 0.3

    private let panel: NSPanel
    private let pill: ModeIndicatorPillView
    /// The scheduled fade-out. If a new flash comes while shown, it is cancelled and scheduled
    /// again.
    private var fadeOutWork: DispatchWorkItem?

    init(style: ModeIndicatorStyle) {
        pill = ModeIndicatorPillView(style: style)
        panel = Self.makeOverlayPanel(level: style.windowLevel)
        panel.contentView = pill
    }

    /// The **only** creation point of the non-activating overlay panel — both pills and the border
    /// all get theirs here. The setup combination is exactly what the spike verified, and if any
    /// one piece is missing the symptom is silent (it takes the frontmost app away, disappears as
    /// soon as it appears, or is invisible in other Spaces).
    static func makeOverlayPanel(level: NSWindow.Level) -> NSPanel {
        let panel = NSPanel(
            contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
            defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = level
        panel.ignoresMouseEvents = true
        // We are never activated, so with `hidesOnDeactivate` on it would disappear as soon as it
        // appears.
        panel.hidesOnDeactivate = false
        // The badge and the border use the same combination as the flash — moving to another
        // Space triggers a re-anchor through the app activation notification, which moves them
        // onto the new Space's element immediately, so the verified combination is not split
        // apart for the persistent display.
        panel.collectionBehavior = [
            .canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle,
        ]
        return panel
    }

    static func size(for label: String, style: ModeIndicatorStyle) -> CGSize {
        ModeIndicatorPillView.size(for: label, style: style)
    }

    /// The pill's text color — picks the one readable on the accent color. **A pure function,
    /// verified as a table.**
    ///
    /// White text is the default because it is what macOS uses on accent-colored controls. But the
    /// user picks the accent color, and white text on a bright accent color is practically
    /// unreadable — white text contrast **measured in the dark appearance** is yellow 1.41:1,
    /// green 2.02, orange 2.23, graphite 2.87 (blue 3.23, red 3.43, pink 3.52, purple 3.63). So it
    /// switches to black text only for accent colors where white text drops below the large-text
    /// minimum contrast of 3:1: blue, purple, pink and red stay as they are, keeping the existing
    /// appearance and macOS convention, and only the other four flip to black text.
    ///
    /// **Graphite sits on the 3:1 line and splits by appearance** — #8E8E93 in light (3.26:1 →
    /// white text), #98989D in dark (2.87:1 → black text). The accent color is a dynamic color
    /// resolved at draw time, and this check is made with that value, so that is the correct
    /// behavior. But **tests must not use dynamic system colors** — the answer would be tied to the
    /// appearance of the machine running the tests.
    ///
    /// The same function decides when the user picked a mode color — picking a bright color flips
    /// the text to black. **Alpha is ignored**: luminance comes from the three components only, so
    /// even on a translucent background the text is opaque black or white, and that is why the
    /// label stays however transparent the background is made.
    ///
    /// It is here rather than on the view because the view is `private` and tests cannot reach it.
    static func textColor(on background: NSColor) -> NSColor {
        guard let srgb = background.usingColorSpace(.sRGB) else { return .white }
        func linear(_ value: CGFloat) -> CGFloat {
            value <= 0.03928 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        let luminance =
            0.2126 * linear(srgb.redComponent) + 0.7152 * linear(srgb.greenComponent)
            + 0.0722 * linear(srgb.blueComponent)
        // Is the WCAG contrast ratio (1.05 / (L + 0.05)) 3 or more — the same check without the
        // division.
        return luminance <= 1.05 / 3 - 0.05 ? .white : .black
    }

    /// Shows the label at `frame` and fades out after ~1 second. Calling it again while shown
    /// **swaps the label and position and restarts the timer** — in consecutive switches, if the
    /// next label appeared on top while the previous one was fading, it would be unreadable which
    /// one is current.
    func flash(_ label: String, at frame: NSRect, color: NSColor?) {
        fadeOutWork?.cancel()
        place(label, at: frame, color: color)
        // If already shown, alpha is not reset to 0 — that would blink on every consecutive
        // switch. In the middle of a fade-out it climbs back from the current alpha to 1 and
        // continues without a break.
        if !panel.isVisible { panel.alphaValue = 0 }
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Self.fadeIn
            panel.animator().alphaValue = 1
        }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            NSAnimationContext.runAnimationGroup { context in
                context.duration = Self.fadeOut
                self.panel.animator().alphaValue = 0
            } completionHandler: { [weak self] in
                // If a new flash came during the animation, it raised the alpha back — hiding here
                // would make the label just shown disappear.
                guard let self, panel.alphaValue == 0 else { return }
                panel.orderOut(nil)
            }
        }
        fadeOutWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.fadeIn + Self.hold, execute: work)
    }

    /// Shows the label at `frame` and **leaves it there** — the display path of the persistent
    /// badge.
    ///
    /// Having neither animation nor timer is the point: the badge is placed again on every focus
    /// and window event, and a fade each time would make the badge wobble while a window moves,
    /// and a scheduled fade-out would make the badge disappear while nothing happens. It is
    /// idempotent, so calling it again with the same position is safe.
    func show(_ label: String, at frame: NSRect, color: NSColor?) {
        fadeOutWork?.cancel()
        fadeOutWork = nil
        place(label, at: frame, color: color)
        panel.alphaValue = 1
        panel.orderFrontRegardless()
    }

    /// Hides immediately — when the ladder has left `.mode` or the anchor is gone. No fade: it is
    /// hidden because "this label is no longer true", so while it lingers it lies.
    func hide() {
        fadeOutWork?.cancel()
        fadeOutWork = nil
        panel.orderOut(nil)
    }

    /// Swaps **only the color** while shown — the path for changing the color in Settings. It does
    /// not touch geometry, so no AX re-read is needed.
    func setColor(_ color: NSColor?) {
        pill.fillColor = color
    }

    private func place(_ label: String, at frame: NSRect, color: NSColor?) {
        pill.label = label
        pill.fillColor = color
        panel.setFrame(frame, display: true)
    }
}
