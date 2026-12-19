//
//  MenuBarIndicatorTests.swift
//  VimActionTests
//

import AppKit
import Testing
import VimEngine

@testable import VimAction

/// Menu bar status derivation — `EventTapController`'s `status` and `mode` are `private(set)`,
/// so `.running`/`.secureInput` cannot be produced through the controller. The pure function is
/// called directly to cover every branch of the priority ladder (same reason as `EventTapStatusTextTests`).
@MainActor
struct MenuBarIndicatorTests {
    /// The default is "all healthy, nothing overlapping" — each test flips only the axis it cares about.
    private func resolve(
        status: EventTapController.Status = .running,
        interception: Bool = true,
        appDisabled: Bool = false,
        mode: Mode = .normal
    ) -> MenuBarIndicator {
        MenuBarIndicator.resolve(
            status: status, isInterceptionEnabled: interception,
            isTargetAppDisabled: appDisabled, mode: mode)
    }

    @Test("Each of the 5 ladder rungs comes from its own condition")
    func ladderCoversEveryRung() {
        #expect(resolve(status: .failed) == .inactive)
        #expect(resolve(interception: false) == .interceptionOff)
        #expect(resolve(appDisabled: true) == .appDisabled)
        #expect(resolve(status: .secureInput) == .secureInput)
        #expect(resolve(mode: .insert) == .mode(.insert))
    }

    /// If the tap is not up, nothing else matters — when it has failed, interception is
    /// impossible regardless of the toggle or per-app settings.
    @Test("Tap failure beats every rung")
    func inactiveOutranksEverything() {
        for status: EventTapController.Status in [.waitingForPermission, .failed, .stopped] {
            #expect(resolve(status: status, interception: false, appDisabled: true) == .inactive)
            #expect(resolve(status: status, appDisabled: true, mode: .visualLine) == .inactive)
        }
    }

    /// The master toggle off is broader than per-app settings — everything passes through, whatever the app.
    @Test("Toggle off beats per-app disabled")
    func interceptionOffOutranksAppDisabled() {
        #expect(resolve(interception: false, appDisabled: true) == .interceptionOff)
    }

    /// The key priority call of this PR — even when Secure Input is released this app is not
    /// intercepted, so showing `lock.square` ("resumes soon") would be a lie.
    @Test("Per-app disabled beats Secure Input")
    func appDisabledOutranksSecureInput() {
        #expect(resolve(status: .secureInput, appDisabled: true) == .appDisabled)
        #expect(resolve(status: .secureInput, appDisabled: false) == .secureInput)
    }

    @Test("Per-app disabled covers the frozen mode")
    func appDisabledOutranksMode() {
        // The gate passes keys through before the engine, so the mode is frozen at its last value —
        // drawing it would falsely claim "intercepting".
        for mode: Mode in [.normal, .insert, .visualChar, .visualLine] {
            #expect(resolve(appDisabled: true, mode: mode) == .appDisabled)
        }
    }

    @Test("Glyph names")
    func glyphNames() {
        #expect(MenuBarIndicator.inactive.glyph == "square.dashed")
        #expect(MenuBarIndicator.interceptionOff.glyph == "square.slash")
        #expect(MenuBarIndicator.appDisabled.glyph == "minus.square")
        #expect(MenuBarIndicator.secureInput.glyph == "lock.square")
        #expect(MenuBarIndicator.mode(.normal).glyph == "n.square.fill")
    }

    /// `NSImage.menuBarSymbol(named:)` force-unwraps with `!` — a single typo in a name is a
    /// runtime crash when the menu bar renders.
    @Test("Every glyph name is an existing SF Symbol")
    func everyGlyphNameResolves() {
        let indicators: [MenuBarIndicator] = [
            .inactive, .interceptionOff, .appDisabled, .secureInput,
            .mode(.normal), .mode(.insert), .mode(.visualChar), .mode(.visualLine),
        ]
        for indicator in indicators {
            #expect(
                NSImage(systemSymbolName: indicator.glyph, accessibilityDescription: nil) != nil,
                "\(indicator.glyph)")
        }
    }

    @Test("Accessibility labels")
    func accessibilityLabels() {
        #expect(MenuBarIndicator.inactive.accessibilityLabel == "VimAction — inactive")
        #expect(MenuBarIndicator.interceptionOff.accessibilityLabel == "VimAction — disabled")
        #expect(
            MenuBarIndicator.appDisabled.accessibilityLabel == "VimAction — disabled for this app")
        #expect(
            MenuBarIndicator.secureInput.accessibilityLabel
                == "VimAction — paused for secure input")
        #expect(MenuBarIndicator.mode(.visualLine).accessibilityLabel == "VimAction — Visual Line mode")
    }

    /// The custom "Vl" image takes a different render path from SF Symbols, so it must be true only
    /// when the mode is actually shown — otherwise "Vl" stays frozen in a non-intercepting state.
    @Test("The Visual-line custom glyph is used only while the mode is live")
    func visualLineGlyphOnlyWhenModeIsShown() {
        #expect(resolve(mode: .visualLine).showsVisualLineGlyph)

        #expect(!resolve(appDisabled: true, mode: .visualLine).showsVisualLineGlyph)
        #expect(!resolve(interception: false, mode: .visualLine).showsVisualLineGlyph)
        #expect(!resolve(status: .secureInput, mode: .visualLine).showsVisualLineGlyph)
        #expect(!resolve(status: .failed, mode: .visualLine).showsVisualLineGlyph)
        // Other Visual wises stay on the SF Symbol path.
        #expect(!resolve(mode: .visualChar).showsVisualLineGlyph)
    }
}
