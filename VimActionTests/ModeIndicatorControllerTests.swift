//
//  ModeIndicatorControllerTests.swift
//  VimActionTests
//

import AppKit
import Foundation
import Testing
import VimEngine

@testable import VimAction

/// The on-screen indicator's **display decision** (the pure layer) and **toggle and style
/// persistence**. No panel and no AX are created — the decision is a pure function, so only values
/// move, and the only trigger the controller tests call is the self-pid path (which neither reads
/// nor draws — `ModeIndicatorSelfProcessTests`).
struct ModeIndicatorPresentationTests {
    private func inputs(
        _ mode: Mode, _ indicator: MenuBarIndicator, pid: pid_t? = 42
    ) -> ModeIndicatorController.Inputs {
        .init(mode: mode, indicator: indicator, processID: pid)
    }

    private func presentation(
        _ mode: Mode, _ indicator: MenuBarIndicator, pid: pid_t? = 42, isEnabled: Bool = true,
        isPersistentEnabled: Bool = true, style: ModeIndicatorPresentationStyle = .badge
    ) -> ModeIndicatorController.Presentation? {
        ModeIndicatorController.presentation(
            isEnabled: isEnabled, isPersistentEnabled: isPersistentEnabled, style: style,
            inputs: inputs(mode, indicator, pid: pid))
    }

    @Test("Non-Insert modes get a label + persistent badge")
    func nonInsertModesShowBadge() {
        for mode in [Mode.normal, .visualChar, .visualLine] {
            let result = presentation(mode, .mode(mode))
            #expect(result?.label == mode.overlayLabel)
            #expect(result?.showsBadge == true)
            #expect(result?.processID == 42)
        }
    }

    /// Insert only flashes and leaves no badge — a badge in the default state would lose the meaning
    /// "you are in a dangerous mode right now".
    @Test("Insert has a label but no badge")
    func insertFlashesWithoutBadge() {
        let result = presentation(.insert, .mode(.insert))
        #expect(result?.label == "INSERT")
        #expect(result?.showsBadge == false)
    }

    /// Showing a mode label while not intercepting would repeat, in the middle of the screen, the lie
    /// removed from the menu bar: "saying Normal while not intercepting".
    @Test("Nothing is shown unless the ladder is .mode")
    func offLadderShowsNothing() {
        for indicator in [
            MenuBarIndicator.inactive, .interceptionOff, .appDisabled, .secureInput,
        ] {
            #expect(presentation(.normal, indicator) == nil)
        }
    }

    /// The setting with persistent display off — only the flash remains. The result must not be `nil`:
    /// `nil` would drop the flash too and be indistinguishable from "indicator off".
    @Test("With persistent display off, non-Insert modes get a label but no badge")
    func persistentOffFlashesWithoutBadge() {
        for mode in [Mode.normal, .visualChar, .visualLine] {
            let result = presentation(mode, .mode(mode), isPersistentEnabled: false)
            #expect(result != nil)
            #expect(result?.label == mode.overlayLabel)
            #expect(result?.showsBadge == false)
        }
    }

    @Test("With the toggle off nothing is shown, whatever the mode, ladder or persistent display setting")
    func disabledShowsNothing() {
        for mode in [Mode.insert, .normal, .visualChar, .visualLine] {
            for persistent in [true, false] {
                #expect(
                    presentation(
                        mode, .mode(mode), isEnabled: false, isPersistentEnabled: persistent)
                        == nil)
            }
        }
    }

    /// No app to attach to, no anchor — this path is the case where the target app has gone away.
    @Test("Nothing is shown without a pid")
    func missingProcessShowsNothing() {
        #expect(presentation(.normal, .mode(.normal), pid: nil) == nil)
    }

    /// The style has to ride on the decision result for `desired != current` to catch a style change.
    @Test("The decision result carries the style")
    func presentationCarriesStyle() {
        for style in [ModeIndicatorPresentationStyle.badge, .windowBorder, .screenBorder] {
            #expect(presentation(.normal, .mode(.normal), style: style)?.style == style)
        }
    }
}

/// Whether to start a read — the core decision of the coordination. Mistakes here are quiet (too
/// few, and the badge stays in a stale spot; too many, and AX round trips multiply per transition),
/// which is why it is pinned as a table.
struct ModeIndicatorReadCoalescingTests {
    private let normal = ModeIndicatorController.Presentation(
        mode: .normal, showsBadge: true, processID: 42, style: .badge)
    private let insert = ModeIndicatorController.Presentation(
        mode: .insert, showsBadge: false, processID: 42, style: .badge)
    private let normalBorder = ModeIndicatorController.Presentation(
        mode: .normal, showsBadge: true, processID: 42, style: .screenBorder)
    private let insertBorder = ModeIndicatorController.Presentation(
        mode: .insert, showsBadge: false, processID: 42, style: .screenBorder)
    /// Normal with persistent display off — the decision result has the same shape as Insert (no badge).
    private let normalFlashOnly = ModeIndicatorController.Presentation(
        mode: .normal, showsBadge: false, processID: 42, style: .badge)

    private func needsRead(
        desired: ModeIndicatorController.Presentation,
        current: ModeIndicatorController.Presentation? = nil,
        inFlight: ModeIndicatorController.InFlight? = nil, token: Int = 1,
        pendingFlash: Bool = false, rereadGeometry: Bool = false
    ) -> Bool {
        ModeIndicatorController.needsGeometryRead(
            desired: desired, current: current, inFlight: inFlight, token: token,
            pendingFlash: pendingFlash, rereadGeometry: rereadGeometry)
    }

    /// The ladder observation loop's re-arm follows while the mode transition's read is still
    /// running — reading again then would bump the token, discard the read just started and delay
    /// the flash by one round trip.
    @Test("Does not read again while reading the same state with the same token")
    func inFlightReadForSameStateIsReused() {
        let inFlight = ModeIndicatorController.InFlight(request: normal, token: 7)
        #expect(
            needsRead(
                desired: normal, current: normal, inFlight: inFlight, token: 7,
                pendingFlash: true) == false)
    }

    /// If the in-flight read is already scheduled for discard (left the ladder and came back), it must not be
    /// waited on — even when it lands, the token mismatch throws it away and nothing is left on screen.
    @Test("Reads again if the in-flight read's token is stale")
    func staleInFlightTokenForcesNewRead() {
        let inFlight = ModeIndicatorController.InFlight(request: normal, token: 7)
        #expect(
            needsRead(
                desired: normal, current: normal, inFlight: inFlight, token: 9,
                pendingFlash: true))
    }

    @Test("Reads again when the geometry changed, even while reading the same state")
    func geometrySignalForcesNewRead() {
        let inFlight = ModeIndicatorController.InFlight(request: normal, token: 7)
        #expect(
            needsRead(
                desired: normal, current: normal, inFlight: inFlight, token: 7,
                rereadGeometry: true))
    }

    /// Insert has no badge, so anchor events (focus, window move, display reconfiguration) must cost zero
    /// AX round trips — a read on every window drag would throw away the benefit of being event-driven.
    @Test("Insert's anchor events do not read")
    func insertAnchorEventsDoNotRead() {
        #expect(needsRead(desired: insert, current: insert, rereadGeometry: true) == false)
    }

    /// The transition itself still has to flash even in Insert, so it reads.
    @Test("A pending flash reads even in Insert")
    func pendingFlashReadsEvenForInsert() {
        #expect(needsRead(desired: insert, current: insert, pendingFlash: true))
    }

    @Test("When the same badge is already showing, a ladder change alone does not read")
    func unchangedBadgeSkipsRead() {
        #expect(needsRead(desired: normal, current: normal) == false)
    }

    @Test("Reads when what to display has changed")
    func changedPresentationReads() {
        #expect(needsRead(desired: normal, current: insert))
        #expect(needsRead(desired: normal, current: nil))
    }

    /// A style change is a different state even with the same label and pid — drawing the new shape
    /// needs the anchor read again. The window border also needs the window rect, so a switch
    /// between borders is a new read too.
    @Test("Reads when the style changes while the persistent display is showing")
    func styleSwitchWithBadgeShowingReads() {
        let normalWindowBorder = ModeIndicatorController.Presentation(
            mode: .normal, showsBadge: true, processID: 42, style: .windowBorder)
        #expect(needsRead(desired: normalBorder, current: normal))
        #expect(needsRead(desired: normal, current: normalBorder))
        #expect(needsRead(desired: normalWindowBorder, current: normalBorder))
    }

    /// Insert has no persistent display, so a shape change has nothing to read.
    @Test("A style change in Insert does not read")
    func styleSwitchInInsertDoesNotRead() {
        #expect(needsRead(desired: insertBorder, current: insert) == false)
    }

    /// The persistent-display-off setting must cost the same as Insert — zero AX round trips on
    /// anchor events.
    @Test("Anchor events with persistent display off do not read")
    func persistentOffAnchorEventsDoNotRead() {
        #expect(
            needsRead(desired: normalFlashOnly, current: normalFlashOnly, rereadGeometry: true)
                == false)
    }

    /// on→off has nothing to read (hiding is `hidePersistentPanels`'s job); off→on has to draw, so it reads.
    @Test("The persistent display toggle reads only when turning on")
    func persistentToggleReadsOnlyWhenTurningOn() {
        #expect(needsRead(desired: normalFlashOnly, current: normal) == false)
        #expect(needsRead(desired: normal, current: normalFlashOnly))
    }
}

/// Persistence of persistent display on/off — the same ownership model as the toggle, guarding the
/// same assertion pitfall.
@MainActor
struct ModeIndicatorPersistentVisibilityTests {
    @Test("Unset key → product default on")
    func defaultsToEnabled() {
        withTemporaryDefaults { defaults in
            #expect(ModeIndicatorController(defaults: defaults).isPersistentEnabled)
        }
    }

    @Test("A stored false is loaded at init")
    func storedFalseLoadsAtInit() {
        withTemporaryDefaults { defaults in
            defaults.set(false, forKey: PreferenceKeys.onScreenModeIndicatorPersistentEnabled)
            #expect(ModeIndicatorController(defaults: defaults).isPersistentEnabled == false)
        }
    }

    @Test("Persistent display persistence: didSet saves → a new controller loads it at init")
    func persistsAcrossControllers() {
        withTemporaryDefaults { defaults in
            let first = ModeIndicatorController(defaults: defaults)
            first.isPersistentEnabled = false
            // Presence check first — `bool(forKey:)` returns false for an unset key too, so without
            // it the test passes even with persistence deleted entirely.
            #expect(
                defaults.object(forKey: PreferenceKeys.onScreenModeIndicatorPersistentEnabled)
                    != nil)
            #expect(
                defaults.bool(forKey: PreferenceKeys.onScreenModeIndicatorPersistentEnabled)
                    == false)

            let second = ModeIndicatorController(defaults: defaults)
            #expect(second.isPersistentEnabled == false)
        }
    }

    /// Same grounds as the toggle — if no input was ever pushed, nothing reaches the screen or AX.
    @Test("With no input ever pushed, changing persistent display is harmless")
    func togglingWithoutInputsIsHarmless() {
        withTemporaryDefaults { defaults in
            let controller = ModeIndicatorController(defaults: defaults)
            controller.isPersistentEnabled = false
            controller.isPersistentEnabled = true
            #expect(controller.isPersistentEnabled)
        }
    }
}

@MainActor
struct ModeIndicatorToggleTests {
    @Test("Unset key → product default on")
    func defaultsToEnabled() throws {
        try withTemporaryDefaults { defaults in
            #expect(ModeIndicatorController(defaults: defaults).isEnabled)
        }
    }

    @Test("A stored false is loaded at init")
    func storedFalseLoadsAtInit() throws {
        try withTemporaryDefaults { defaults in
            defaults.set(false, forKey: PreferenceKeys.onScreenModeIndicatorEnabled)
            #expect(ModeIndicatorController(defaults: defaults).isEnabled == false)
        }
    }

    @Test("Toggle persistence: didSet saves → a new controller loads it at init")
    func togglePersistsAcrossControllers() throws {
        try withTemporaryDefaults { defaults in
            let first = ModeIndicatorController(defaults: defaults)
            first.isEnabled = false
            // Presence check first — `bool(forKey:)` returns false for an unset key too, so without
            // it the test passes even with persistence deleted entirely.
            #expect(defaults.object(forKey: PreferenceKeys.onScreenModeIndicatorEnabled) != nil)
            #expect(defaults.bool(forKey: PreferenceKeys.onScreenModeIndicatorEnabled) == false)

            let second = ModeIndicatorController(defaults: defaults)
            #expect(second.isEnabled == false)
        }
    }

    /// Without wiring (`bootstrap`) the controller has never received state — toggling in that state must
    /// reach neither the screen nor AX. This is why the tests never bring up a real overlay.
    @Test("With no input ever pushed, the toggle is harmless")
    func togglingWithoutInputsIsHarmless() throws {
        try withTemporaryDefaults { defaults in
            let controller = ModeIndicatorController(defaults: defaults)
            controller.isEnabled = false
            controller.isEnabled = true
            #expect(controller.isEnabled)
        }
    }
}

/// The self-pid path — when VimAction is frontmost (menu bar icon click, Settings window) the
/// resolver attaches to our pid; that path neither reads nor draws, but **must invalidate any
/// in-flight read**. Otherwise a read in flight toward the previous app lands and redraws the old
/// badge or border just hidden (PR #68 review).
///
/// Why this path is harmless in tests: the three panels are only created on first display (all
/// nil), and neither AX nor `NSScreen` is called — the token is the only observable side effect,
/// so the token is asserted.
@MainActor
struct ModeIndicatorSelfProcessTests {
    private var selfInputs: ModeIndicatorController.Inputs {
        .init(
            mode: .normal, indicator: .mode(.normal),
            processID: ProcessInfo.processInfo.processIdentifier)
    }

    @Test("An anchor event for the self pid invalidates in-flight reads")
    func selfProcessAnchorEventInvalidatesInFlightReads() {
        withTemporaryDefaults { defaults in
            let controller = ModeIndicatorController(defaults: defaults)
            let before = controller.token
            controller.anchorDidChange(selfInputs)
            #expect(controller.token != before)
        }
    }

    /// The path of changing the style in the Settings window — didSet → reconcile takes the self-pid branch.
    @Test("A style change in the self-pid state also invalidates in-flight reads")
    func styleChangeWhileSelfFrontmostInvalidatesInFlightReads() {
        withTemporaryDefaults { defaults in
            let controller = ModeIndicatorController(defaults: defaults)
            controller.anchorDidChange(selfInputs)
            let before = controller.token
            controller.style = .screenBorder
            #expect(controller.token != before)
        }
    }
}

/// Persistence of the persistent display style — the same ownership model as the toggle, guarding
/// the same assertion pitfall.
@MainActor
struct ModeIndicatorStyleTests {
    @Test("Unset key → product default badge")
    func defaultsToBadgeWhenKeyAbsent() {
        withTemporaryDefaults { defaults in
            #expect(ModeIndicatorController(defaults: defaults).style == .badge)
        }
    }

    @Test("A stored screen border is loaded at init")
    func storedScreenBorderLoadsAtInit() {
        withTemporaryDefaults { defaults in
            defaults.set(
                ModeIndicatorPresentationStyle.screenBorder.rawValue,
                forKey: PreferenceKeys.onScreenModeIndicatorStyle)
            #expect(ModeIndicatorController(defaults: defaults).style == .screenBorder)
        }
    }

    @Test("A stored window border is loaded at init")
    func storedWindowBorderLoadsAtInit() {
        withTemporaryDefaults { defaults in
            defaults.set(
                ModeIndicatorPresentationStyle.windowBorder.rawValue,
                forKey: PreferenceKeys.onScreenModeIndicatorStyle)
            #expect(ModeIndicatorController(defaults: defaults).style == .windowBorder)
        }
    }

    /// If the persisted string changes, the user's setting quietly reverts to the default — other tests
    /// comparing `.rawValue` to `.rawValue` cannot catch that regression, so it is pinned with literals.
    @Test("Raw values are a persistence contract")
    func rawValuesArePersistenceContract() {
        #expect(ModeIndicatorPresentationStyle.badge.rawValue == "badge")
        #expect(ModeIndicatorPresentationStyle.windowBorder.rawValue == "windowBorder")
        #expect(ModeIndicatorPresentationStyle.screenBorder.rawValue == "screenBorder")
    }

    /// The premise of the hide decision — which styles share the border panel.
    @Test("Only the window and screen borders use the border panel")
    func borderStylesShareTheBorderPanel() {
        #expect(ModeIndicatorPresentationStyle.badge.usesBorderPanel == false)
        #expect(ModeIndicatorPresentationStyle.windowBorder.usesBorderPanel)
        #expect(ModeIndicatorPresentationStyle.screenBorder.usesBorderPanel)
    }

    /// Even when styles are added or renamed, a stored value must never leave nothing showing.
    @Test("An unknown raw value falls back to the default")
    func unknownRawValueFallsBackToBadge() {
        withTemporaryDefaults { defaults in
            defaults.set("neon", forKey: PreferenceKeys.onScreenModeIndicatorStyle)
            #expect(ModeIndicatorController(defaults: defaults).style == .badge)
        }
    }

    @Test("Style persistence: didSet saves → a new controller loads it at init")
    func stylePersistsAcrossControllers() {
        for style in [ModeIndicatorPresentationStyle.windowBorder, .screenBorder] {
            withTemporaryDefaults { defaults in
                let first = ModeIndicatorController(defaults: defaults)
                first.style = style
                // Presence check first — without it the test passes as "default badge" even with
                // persistence deleted entirely.
                #expect(defaults.object(forKey: PreferenceKeys.onScreenModeIndicatorStyle) != nil)
                #expect(
                    defaults.string(forKey: PreferenceKeys.onScreenModeIndicatorStyle)
                        == style.rawValue)

                let second = ModeIndicatorController(defaults: defaults)
                #expect(second.style == style)
            }
        }
    }

    /// Same grounds as the toggle — if no input was ever pushed, nothing reaches the screen or AX.
    @Test("With no input ever pushed, changing the style is harmless")
    func changingStyleWithoutInputsIsHarmless() {
        withTemporaryDefaults { defaults in
            let controller = ModeIndicatorController(defaults: defaults)
            controller.style = .screenBorder
            controller.style = .badge
            #expect(controller.style == .badge)
        }
    }
}

/// Pill text color — the user picks the accent color, so white text is not always readable.
///
/// **That the samples are fixed sRGB components, not dynamic system colors like
/// `NSColor.systemYellow`, is the contract.** A dynamic color's value depends on the appearance,
/// tying the answer to the machine running the test — graphite is exactly that: light #8E8E93 is
/// 3.26:1 against white text (white text), dark #98989D is 2.87:1 (black text), so they fall on
/// either side of the 3:1 line.
@MainActor
struct ModeIndicatorPillContrastTests {
    private func accent(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat) -> NSColor {
        NSColor(srgbRed: red, green: green, blue: blue, alpha: 1)
    }

    /// 3:1 or better against white text — blue 4.00:1, purple 4.12, pink 3.64, red 3.55.
    @Test("Accent colors where white text reads keep white text")
    func darkAccentsKeepWhiteText() {
        let accents = [
            accent(0, 0.48, 1), accent(0.69, 0.32, 0.87), accent(1, 0.18, 0.33),
            accent(1, 0.23, 0.19),
        ]
        for color in accents {
            #expect(ModeIndicatorPanel.textColor(on: color) == .white)
        }
    }

    /// Yellow accent + white text is 1.41:1, practically unreadable — this table guards against
    /// that regression. (Orange 2.21, green 2.14, dark graphite 2.84.)
    @Test("Light accent colors flip to black text")
    func lightAccentsFlipToBlackText() {
        let accents = [
            accent(1, 0.84, 0), accent(1, 0.58, 0), accent(0.16, 0.8, 0.25),
            accent(0.6, 0.6, 0.62),
        ]
        for color in accents {
            #expect(ModeIndicatorPanel.textColor(on: color) == .black)
        }
    }

    /// Black-and-white extremes — a pure function must have a defined answer.
    @Test("A black background gets white text, a white background black text")
    func extremesResolve() {
        #expect(ModeIndicatorPanel.textColor(on: accent(0, 0, 0)) == .white)
        #expect(ModeIndicatorPanel.textColor(on: accent(1, 1, 1)) == .black)
    }
}
