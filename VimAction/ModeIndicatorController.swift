//
//  ModeIndicatorController.swift
//  VimAction
//

import AppKit
import Foundation
import Observation
import VimEngine

/// Form of the persistent display — Settings' "Indicator style". A **different axis** from
/// `ModeIndicatorStyle` (the look of a single pill: flash/badge): that one is the pill's size and level,
/// this one is what shows while not in Insert. The flash follows the caret/element ladder in every style —
/// switch feedback must be near where the user is looking.
///
/// The raw value is stored in UserDefaults as is — a missing or unknown value is the default (badge).
nonisolated enum ModeIndicatorPresentationStyle: String, Sendable {
    /// A small pill at the focused element's corner (default).
    case badge
    /// An accent-color border around the focused window + a label in the window's inner corner — an
    /// alternative style chosen in Settings. A per-window display cannot say which input field is meant,
    /// so it is not the default (`20260914_mode-indicator-display-policy.md`).
    case windowBorder
    /// An accent-color border around the display holding the focused window + a corner label — an
    /// alternative style chosen in Settings. A colored frame that stays on is tiring, so it is not the
    /// default (`20260914_mode-indicator-display-policy.md`).
    case screenBorder

    /// The two border styles share one panel (`ModeIndicatorBorderPanel`). The hide check looks at this
    /// predicate, so when a style is added the compiler catches it here — with a comparison like
    /// `!= .screenBorder`, a new style would silently become "not a border" and be hidden right after showing.
    var usesBorderPanel: Bool {
        switch self {
        case .badge: false
        case .windowBorder, .screenBorder: true
        }
    }
}

/// Coordinator joining mode, ladder and geometry — the single owner of what is shown on screen.
///
/// There are two layers. The **flash** appears for ~1 second on every mode change and disappears, and the
/// **persistent display** stays attached while not in Insert mode (`20260914_mode-indicator-display-policy.md`).
/// The persistent display can be turned off in Settings (leaving only the flash — `isPersistentEnabled`),
/// and takes one of three forms — a badge at the element corner (default), a focused window border, or a
/// screen border (`ModeIndicatorPresentationStyle`).
/// Updates are **event-driven only** — no timer polling, no relocation per key
/// (`20260906_mode-indicator-anchor-ladder.md`). There are five triggers, all gathering in the single
/// `reconcile` below: mode switch / anchor events (focus, app activation, window move, resize, display
/// reconfiguration) / ladder change / settings (toggle, persistent display, style).
@MainActor
@Observable
final class ModeIndicatorController {
    /// Serial queue for geometry reads only. **Not reusing the resolver's `readQueue` is the contract** — in a
    /// cold app this read can be eleven AX calls (element, position, size, window, plus caret variants for a
    /// flash; worst case 50ms×11), and the resolver queue feeds **the focus family cache that key dispatch
    /// depends on**. If display reads delayed that cache, the `.unresolved` window right after an app switch
    /// would widen and first edits would silently drop. QoS is lowered to `.utility` for the same reason (the
    /// resolver uses `.userInitiated`). Same grounds and shape as `AXTrustProber`, which keeps its own queue
    /// because of its ~600ms probe.
    private nonisolated static let geometryQueue = DispatchQueue(
        label: "dev.pilyang.VimAction.mode-indicator-geometry", qos: .utility)

    /// One bundle of state that triggers push in together. The rule is that the controller never queries the
    /// ladder itself — `AppState` owns the ladder (`menuBarIndicator`), and deciding only from received values
    /// keeps it table-testable as a single pure function.
    nonisolated struct Inputs: Equatable {
        var mode: Mode
        var indicator: MenuBarIndicator
        var processID: pid_t?

        init(mode: Mode, indicator: MenuBarIndicator, processID: pid_t?) {
            self.mode = mode
            self.indicator = indicator
            self.processID = processID
        }
    }

    /// What should be on screen now. With `nil` (= `presentation` gives no answer) nothing is shown.
    nonisolated struct Presentation: Equatable {
        /// Carries the **mode**, not the label — pushing a color into a showing panel requires knowing which
        /// mode it currently shows. `mode → label` is injective (NORMAL, INSERT, VISUAL, V-LINE), so equality
        /// means the same as with the label. **The color itself is not carried**: if it were,
        /// `desired != current` would be true on a color change too, causing an AX re-read with unchanged geometry.
        var mode: Mode
        /// Always `false` for Insert — the flash shows, but no persistent display remains. For the persistent
        /// display to mean "you are in a risky mode now", it must be absent in the default state (Insert). With
        /// the persistent display turned off (`isPersistentEnabled == false`), every mode is `false` — the
        /// Insert path is the "flash only" path, so the code below it does not know the setting.
        var showsBadge: Bool
        var processID: pid_t
        /// Form of the persistent display. It is carried here so that `desired != current` is true on a style
        /// change too, causing a redraw.
        var style: ModeIndicatorPresentationStyle

        /// Text printed on the pill — derived from the mode (two copies would drift apart).
        var label: String { mode.overlayLabel }
    }

    /// Display decision — **the pure layer of this feature.** It calls neither AX nor AppKit, so it is verified
    /// with tables.
    ///
    /// The display condition reuses the menu-bar ladder as is — anything other than `.mode` (tap broken,
    /// master off, per-app disabled, Secure Input) shows nothing. Showing a mode label while not intercepting
    /// would repeat, in the middle of the screen, the lie removed from the menu bar: "says Normal while not
    /// intercepting" (`20260914_mode-indicator-display-policy.md`).
    nonisolated static func presentation(
        isEnabled: Bool, isPersistentEnabled: Bool, style: ModeIndicatorPresentationStyle,
        inputs: Inputs
    ) -> Presentation? {
        guard isEnabled, case .mode = inputs.indicator, let processID = inputs.processID else {
            return nil
        }
        return Presentation(
            mode: inputs.mode,
            showsBadge: inputs.mode.showsPersistentBadge && isPersistentEnabled,
            processID: processID,
            style: style)
    }

    /// Whether a new geometry read must be started — **a pure function, verified with tables.** A wrong
    /// decision has quiet symptoms: too few and the badge stays at a stale spot, too many and AX round trips
    /// multiply on every switch.
    ///
    /// **If the same state is already being read with the same token, that read is the answer.** Without this
    /// branch every mode switch reads twice: the ladder observation loop's re-arm is scheduled in `mode`'s
    /// willSet and follows before the switch read lands, while `pendingFlash` is still set, so the check is
    /// true. The token then goes up, the just-started read is discarded, and in a cold app the flash shows one
    /// round trip late (worst case 50ms×N).
    nonisolated static func needsGeometryRead(
        desired: Presentation, current: Presentation?, inFlight: InFlight?, token: Int,
        pendingFlash: Bool, rereadGeometry: Bool
    ) -> Bool {
        if !rereadGeometry, let inFlight, inFlight.request == desired, inFlight.token == token {
            return false
        }
        // A pending flash needs a frame to draw, and the persistent display re-reads only when the geometry
        // went stale or the state (label, style) changed — the second term is why anchor events in Insert
        // cost zero AX round trips.
        return pendingFlash || (desired.showsBadge && (rereadGeometry || desired != current))
    }

    /// On-screen indicator on/off. **This property is the runtime SSOT**, and didSet is responsible for
    /// storing — an external `defaults write` while running is ignored until restart (the same ownership
    /// model as the escape option). Together with `isPersistentEnabled`, `style` and the three per-mode colors,
    /// it is a stored property that is not `@ObservationIgnored` — those six are all that Settings binds, and
    /// since all other internal state is ignored, the ladder observation loop does not track read progress.
    var isEnabled: Bool {
        didSet {
            guard oldValue != isEnabled else { return }
            defaults.set(isEnabled, forKey: PreferenceKeys.onScreenModeIndicatorEnabled)
            // Re-decide from the last received state — off hides at once, and on shows the badge right away
            // if currently in Normal or Visual. There is no reason to route our own state change through the
            // observation graph.
            reconcile(flashes: false, rereadGeometry: false)
        }
    }

    /// Persistent display on/off — off leaves only the flash on mode switches. Same ownership model as
    /// `isEnabled` (this property is the runtime SSOT, didSet stores). Settings' "Show" Picker binds here. The
    /// decision just folds `showsBadge`, so everything below (read coalescing, hiding) takes the same path as
    /// Insert — anchor events while off cost zero AX round trips.
    var isPersistentEnabled: Bool {
        didSet {
            guard oldValue != isPersistentEnabled else { return }
            defaults.set(
                isPersistentEnabled, forKey: PreferenceKeys.onScreenModeIndicatorPersistentEnabled)
            // Off hides the showing persistent display at once; on re-reads and draws through
            // `desired != current` if currently in Normal or Visual (the same convergence as the toggle).
            reconcile(flashes: false, rereadGeometry: false)
        }
    }

    /// Form of the persistent display — same ownership model as `isEnabled` (this property is the runtime SSOT,
    /// didSet stores). Settings' Picker binds here.
    var style: ModeIndicatorPresentationStyle {
        didSet {
            guard oldValue != style else { return }
            defaults.set(style.rawValue, forKey: PreferenceKeys.onScreenModeIndicatorStyle)
            // `Presentation` carries the style, so `desired != current` becomes true — if the persistent display
            // should be showing, it re-reads and draws in the new form, and the previous form's panel hides at once.
            reconcile(flashes: false, rereadGeometry: false)
        }
    }

    /// Normal mode indicator color — `nil` is unset (the system accent color). Same ownership model as
    /// `isEnabled` and `style` (this property is the runtime SSOT, didSet persists), and Settings'
    /// `ColorPicker` binds here.
    ///
    /// **The missing `oldValue != new` guard is intentional**: persisting and repainting touch neither AX nor
    /// geometry, so repeated calls are harmless (the continuous calls during a Picker drag are the live
    /// preview), and `NSColor` equality gives false negatives for the same color depending on the color space
    /// instance, so a guard would be the less reliable side.
    ///
    /// A "use accent color" toggle + Bool key was rejected — deriving the toggle from whether the color key is
    /// nil makes it flip back until a color is picked after turning it off, and an independent key would have
    /// to snapshot the accent color into the key the moment it is turned off. "Unset = accent color" + a Reset
    /// button closes with the color key alone.
    var normalColor: NSColor? {
        didSet {
            persist(normalColor, forKey: PreferenceKeys.onScreenModeIndicatorNormalColor)
            repaintColors()
        }
    }

    /// Insert mode indicator color — same ownership model and rules as `normalColor`. Insert has no persistent
    /// display, so this color shows only in the INSERT flash at the moment of the switch.
    var insertColor: NSColor? {
        didSet {
            persist(insertColor, forKey: PreferenceKeys.onScreenModeIndicatorInsertColor)
            repaintColors()
        }
    }

    /// Visual mode (shared by VISUAL and V-LINE) indicator color — same ownership model and rules as `normalColor`.
    var visualColor: NSColor? {
        didSet {
            persist(visualColor, forKey: PreferenceKeys.onScreenModeIndicatorVisualColor)
            repaintColors()
        }
    }

    @ObservationIgnored private nonisolated(unsafe) let defaults: UserDefaults

    /// The latest request not yet reflected on screen. A new trigger arriving mid-read overwrites only this,
    /// so **it folds into the single latest state**.
    @ObservationIgnored private var pending: Presentation?
    /// **The flash request lives apart from `pending`.** Stored together, an anchor or ladder event arriving
    /// mid-read would overwrite `pending` and a legitimate flash would vanish entirely — Esc right after
    /// Cmd-Tab (app activation) is a common combination, so this really happens. It is cleared only when
    /// `finish` actually draws and when the display is blocked entirely.
    @ObservationIgnored private var pendingFlash = false
    /// The read in progress — the request and the token at the time it started. **Holding the token too is
    /// the contract**: looking at the request alone, a read already marked for discard while "leaving the
    /// ladder and coming back" would be mistaken as still usable, and nothing would be drawn.
    nonisolated struct InFlight: Equatable {
        var request: Presentation
        var token: Int
    }

    /// The state the last trigger pushed in. The toggle and style didSets re-decide from here.
    @ObservationIgnored private var lastInputs: Inputs?
    /// What is currently meant to be drawn. **Compare only with this value, not the previous event** — the
    /// ladder observation loop is level-triggered (intermediate transitions are lost and it converges to the
    /// current value), so edge comparison does not hold.
    @ObservationIgnored private var current: Presentation?
    @ObservationIgnored private var inFlight: InFlight?
    /// Token for discarding reads that land late — **every** trigger that changes the display state raises it.
    /// Clearing `pending` when leaving the ladder is not enough: a read already in flight would land and show a
    /// label that "says NORMAL while not intercepting" (the same device and reason as
    /// `FocusedElementResolver.refreshToken`).
    ///
    /// Only reading is open, for a regression test — whether the own-pid path raises the token can only be
    /// observed through this value, without a screen (`ModeIndicatorSelfProcessTests`).
    @ObservationIgnored private(set) var token = 0

    /// Panels are created only on first display — no `NSPanel` is created at launch, and in a run with nothing
    /// to show (permission not granted, always in Insert, toggle off) they are never created. The border panel
    /// exists only once a border style has been chosen.
    @ObservationIgnored private var flashPanel: ModeIndicatorPanel?
    @ObservationIgnored private var badgePanel: ModeIndicatorPanel?
    @ObservationIgnored private var borderPanel: ModeIndicatorBorderPanel?
    /// Which style the border panel is currently showing in — window and screen borders share one panel, so
    /// `keeping` alone cannot tell "same panel, different form". Without this, switching from screen border to
    /// window border left the screen-sized border in place while the Settings window was open, then jumped to
    /// window size on return — badge ↔ border disappears at once, but this one switch looked like "the setting
    /// did not take".
    @ObservationIgnored private var borderPanelStyle: ModeIndicatorPresentationStyle?

    /// Injecting `defaults` is for tests — with `.standard`, since TEST_HOST is the app process, values persisted
    /// on the real machine leak in (same reason as `EventTapController`).
    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.isEnabled = defaults.bool(
            forKey: PreferenceKeys.onScreenModeIndicatorEnabled,
            default: PreferenceKeys.onScreenModeIndicatorEnabledDefault)
        self.isPersistentEnabled = defaults.bool(
            forKey: PreferenceKeys.onScreenModeIndicatorPersistentEnabled,
            default: PreferenceKeys.onScreenModeIndicatorPersistentEnabledDefault)
        // A missing key and an unknown raw value both fold to the default — even if styles are added or
        // renamed, a stored value never causes nothing to show.
        self.style =
            defaults.string(forKey: PreferenceKeys.onScreenModeIndicatorStyle)
            .flatMap(ModeIndicatorPresentationStyle.init(rawValue:))
            ?? PreferenceKeys.onScreenModeIndicatorStyleDefault
        // A missing key and an unreadable value are both `nil` (unset = accent color) — no path where the
        // indicator fails to show because of a color.
        self.normalColor = Self.storedColor(
            defaults, forKey: PreferenceKeys.onScreenModeIndicatorNormalColor)
        self.insertColor = Self.storedColor(
            defaults, forKey: PreferenceKeys.onScreenModeIndicatorInsertColor)
        self.visualColor = Self.storedColor(
            defaults, forKey: PreferenceKeys.onScreenModeIndicatorVisualColor)
    }

    private nonisolated static func storedColor(_ defaults: UserDefaults, forKey key: String)
        -> NSColor?
    {
        defaults.string(forKey: key).flatMap(ModeIndicatorColor.color(fromHex:))
    }

    /// Persists one color — **writes only when there is a hex to store, and removes the key in every other
    /// case.** Resetting to unset (`nil`) and a color that cannot be converted to sRGB close under one rule, so
    /// neither leaves a stale value in the key.
    private func persist(_ color: NSColor?, forKey key: String) {
        if let color, let hex = ModeIndicatorColor.hex(from: color) {
            defaults.set(hex, forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }
    }

    // MARK: - Triggers

    /// The mode changed. **Called in the synchronous section of the tap callback** — all it does here is the
    /// decision (pure) + assigning the request + one enqueue; AX reads and `NSScreen` lookups are all deferred
    /// (the light-callback invariant, `20260725_tap-main-runloop-and-callback-light.md`).
    func modeDidChange(_ inputs: Inputs) {
        lastInputs = inputs
        reconcile(flashes: true, rereadGeometry: true)
    }

    /// The anchor may have moved — focused element change, app activation, window move, resize, display
    /// reconfiguration. The mode is unchanged, so there is no flash, and it re-reads only when the persistent
    /// display should be showing (in Insert, anchor events cost zero AX round trips).
    func anchorDidChange(_ inputs: Inputs) {
        lastInputs = inputs
        reconcile(flashes: false, rereadGeometry: true)
    }

    /// The ladder may have changed — tap broken, master off, kill switch, per-app disabled, Secure Input,
    /// config reload. The geometry is unchanged, so it reads **only when what to show actually changed**.
    func stateDidChange(_ inputs: Inputs) {
        lastInputs = inputs
        reconcile(flashes: false, rereadGeometry: false)
    }

    // MARK: - Coordination

    /// The single meeting point of the five triggers. Idempotent — calling it any number of times with the
    /// same input adds neither screen changes nor reads.
    private func reconcile(flashes: Bool, rereadGeometry: Bool) {
        guard let inputs = lastInputs,
            let desired = Self.presentation(
                isEnabled: isEnabled, isPersistentEnabled: isPersistentEnabled, style: style,
                inputs: inputs)
        else {
            // Every reason the display is blocked entirely (left the ladder, toggle off, no pid, no input
            // received yet) gathers in this one place. Hide at once, without a fade.
            token &+= 1
            pending = nil
            pendingFlash = false
            current = nil
            flashPanel?.hide()
            hidePersistentPanels(keeping: nil)
            return
        }
        // When we ourselves become frontmost (menu-bar icon click, Settings window), the resolver attaches
        // to our pid, but the ladder is on the non-self cache axis and is still `.mode` — left alone, the badge
        // would move **onto our Settings window**. It is not hidden: a badge blinking every time the menu
        // opens would be worse.
        guard desired.processID != Self.ownProcessID else {
            // Neither reads nor touches `current`, but **clears the lie**: if the mode switches to Insert while
            // we are frontmost (Esc, i in our window), the "NORMAL" badge left on the previous app's element stays
            // attached, untrue, until the next anchor event. A style change takes exactly this path too — while
            // the Settings window is open we are frontmost — so the previous style's panel hides here at once, and
            // the new style is drawn by the anchor event when the user returns to the app (the same convergence as
            // turning the toggle on).
            //
            // **It also invalidates the read in flight.** Without raising the token, a read already in flight
            // toward the previous app would land after the hide here and redraw the old badge or border — the
            // style just changed would appear reverted until the next anchor event. A pending flash **expires**:
            // this guard comes before the line that sets `pendingFlash`, so switches while we are frontmost never
            // set a flash in the first place, and what gets cleared here is always a flash that "started in the
            // previous app and missed its moment" (the same contract as `finish` dropping an anchorless flash).
            // `inFlight` is not cleared — only `finish` may clear it, so that `pump()`'s one-in-flight guard holds.
            token &+= 1
            pending = nil
            pendingFlash = false
            hidePersistentPanels(keeping: desired.showsBadge ? desired.style : nil)
            return
        }
        if flashes { pendingFlash = true }
        let needsRead = Self.needsGeometryRead(
            desired: desired, current: current, inFlight: inFlight, token: token,
            pendingFlash: pendingFlash, rereadGeometry: rereadGeometry)
        // **Must come after the decision**: moved before it, `desired != current` would always be false and it
        // would never re-read when the state changes.
        current = desired
        hidePersistentPanels(keeping: desired.showsBadge ? desired.style : nil)
        guard needsRead else {
            // Nothing changed — **do not raise the token.** Raising it would discard the read in progress and
            // the just-requested flash would never reach the screen.
            return
        }
        token &+= 1
        pending = desired
        pump()
    }

    /// Starts **only one read at a time**. When requests pile up during a burst, not a queue but the single
    /// `pending` slot holds only the latest one and runs it after the current read finishes — on paths where
    /// notifications arrive in a row, like a window drag, AX round trips do not multiply by the event count.
    private func pump() {
        guard inFlight == nil, let request = pending else { return }
        pending = nil
        let token = self.token
        inFlight = InFlight(request: request, token: token)
        // Only the flash uses the caret — it is read only when a flash is pending, so relocation on anchor and
        // ladder events stays at today's cost. It must be captured **here**: `finish`'s stale-token path comes
        // back in with a newer `pendingFlash`. The only path that sets a flash (`modeDidChange`) always raises
        // the token and starts a new read, so a flash is never drawn from a read started without the caret.
        let includesCaret = pendingFlash
        // Only the window border style's persistent display uses the window rect — the condition must match
        // the consumer (`finish`'s `showsBadge` guard and style switch) so that Insert and flash-only requests
        // do not waste three window round trips. The `inFlight.request == desired` comparison carries the
        // style, so a read started without the window is never reused for a window border request (the same
        // invariant as the caret).
        let includesWindow = request.showsBadge && request.style == .windowBorder
        Self.geometryQueue.async { [weak self] in
            let anchors = ModeIndicatorGeometryReader.read(
                processID: request.processID, includesCaret: includesCaret,
                includesWindow: includesWindow)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.finish(request, token: token, anchors: anchors)
                }
            }
        }
    }

    private func finish(
        _ request: Presentation, token: Int, anchors: ModeIndicatorLayout.Anchors
    ) {
        inFlight = nil
        // The state changed again during the read — this result is already stale. Moving straight on to the
        // next read without drawing keeps a stale label from flickering for a frame. If it was a switch that
        // blocked the display, `pending` is empty so `pump()` is a no-op, and that path already hid the screen.
        guard token == self.token else {
            pump()
            return
        }
        // `NSScreen` is read only on main — the pure layer receives the result as values.
        let screens = NSScreen.screens
        guard let primary = screens.first else { return }
        let layoutScreens = screens.map {
            ModeIndicatorLayout.Screen(frame: $0.frame, visibleFrame: $0.visibleFrame)
        }
        // Build the flash and persistent display frames from the anchors of one read — only the first rung of the ladder differs.
        func frame(ladder: ModeIndicatorLayout.Ladder, style: ModeIndicatorStyle) -> NSRect? {
            ModeIndicatorLayout.panelFrame(
                anchors: anchors, ladder: ladder,
                size: ModeIndicatorPanel.size(for: request.label, style: style),
                screens: layoutScreens, primaryScreenMaxY: primary.frame.maxY)
        }
        // The user color (`nil` when unset → the panel draws with the accent color). Computed once so the flash
        // and the persistent display use the same value — both are the same mode of the same request.
        let color = ModeIndicatorColor.color(
            for: request.mode, normal: normalColor, insert: insertColor, visual: visualColor)
        // The flash ladder (caret → element → window) contains the badge ladder, so without a flash frame there
        // is no anchor at all — the last rung of the ladder; with nowhere to attach, nothing is shown.
        // **No retry**: "no anchor" is the answer, and the next anchor event calls this path again.
        guard let flashFrame = frame(ladder: .caretFirst, style: .flash) else {
            // **Dropping** the flash request here is the contract. Held, it would revive on the next anchor event
            // (a window move, etc.) and flash the label of a long-finished switch at the wrong time. A flash is a
            // notice bound to its moment, so if missed it should expire.
            pendingFlash = false
            flashPanel?.hide()
            hidePersistentPanels(keeping: nil)
            return
        }
        if pendingFlash {
            pendingFlash = false
            let panel = flashPanel ?? ModeIndicatorPanel(style: .flash)
            flashPanel = panel
            panel.flash(request.label, at: flashFrame, color: color)
        }
        guard request.showsBadge else {
            hidePersistentPanels(keeping: nil)
            return
        }
        // The persistent display's ladder starts at the element — with only a caret and no element or window
        // (theoretically), the flash shows but the persistent display has nowhere to attach and hides.
        switch request.style {
        case .badge:
            if let badgeFrame = frame(ladder: .elementFirst, style: .badge) {
                let panel = badgePanel ?? ModeIndicatorPanel(style: .badge)
                badgePanel = panel
                panel.show(request.label, at: badgeFrame, color: color)
                hidePersistentPanels(keeping: .badge)
            } else {
                hidePersistentPanels(keeping: nil)
            }
        case .windowBorder, .screenBorder:
            let labelSize = ModeIndicatorPanel.size(for: request.label, style: .badge)
            let layout =
                request.style == .windowBorder
                ? ModeIndicatorLayout.windowBorderLayout(
                    anchors: anchors, labelSize: labelSize, screens: layoutScreens,
                    primaryScreenMaxY: primary.frame.maxY)
                : ModeIndicatorLayout.screenBorderLayout(
                    anchors: anchors, labelSize: labelSize, screens: layoutScreens,
                    primaryScreenMaxY: primary.frame.maxY)
            if let layout {
                let panel = borderPanel ?? ModeIndicatorBorderPanel()
                borderPanel = panel
                // Record the form first — the `keeping` below must not see the panel just drawn as "a different
                // form" and hide it.
                borderPanelStyle = request.style
                panel.show(
                    request.label, at: layout.frame, labelFrame: layout.labelFrame, color: color)
                hidePersistentPanels(keeping: request.style)
            } else {
                hidePersistentPanels(keeping: nil)
            }
        }
    }

    /// Repaints the showing panels **without re-reading geometry** — color has nothing to do with geometry, so
    /// a color change must not cause AX round trips.
    ///
    /// **Being a separate path that bypasses `reconcile` is the point**: colors are changed in the Settings
    /// window, and then we are frontmost, so `reconcile` neither reads nor touches `current` in its own-pid
    /// branch. Thanks to that, `current` is **exactly the previous app's display still on screen**, so pushing
    /// that mode's color here changes the badge or border the user is looking at, in place.
    /// Panels are created only on first display, so if nothing has ever shown it is entirely a no-op.
    private func repaintColors() {
        let color = current.flatMap {
            ModeIndicatorColor.color(
                for: $0.mode, normal: normalColor, insert: insertColor, visual: visualColor)
        }
        flashPanel?.setColor(color)
        badgePanel?.setColor(color)
        borderPanel?.setColor(color)
    }

    /// Hides the persistent display panels other than `style` (all of them for `nil`). **The single point of
    /// the hide rules** — every hide reason that applies to the badge (Insert, left the ladder, toggle off, no
    /// pid, own pid, no anchor, style change) applies to the border too, in the same place. The two border
    /// styles share the border panel, so even when the style to keep is a border, it hides **if it differs
    /// from the form currently showing** — that way the previous form disappears at once on a window ↔ screen
    /// border switch too.
    private func hidePersistentPanels(keeping style: ModeIndicatorPresentationStyle?) {
        if style != .badge { badgePanel?.hide() }
        if style?.usesBorderPanel != true || style != borderPanelStyle {
            borderPanel?.hide()
            borderPanelStyle = nil
        }
    }

    /// VimAction's own pid — the value compared against so that it is never used as an anchor.
    private nonisolated static let ownProcessID = ProcessInfo.processInfo.processIdentifier
}
