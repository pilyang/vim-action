//
//  ModeIndicatorColorTests.swift
//  VimActionTests
//

import AppKit
import Foundation
import Testing
import VimEngine

@testable import VimAction

/// Stored string ↔ color conversion — a pure function, so it is pinned with a table. Users can put values in directly
/// with `defaults write`, so **the boundary between tolerance (letter case) and refusal (everything else) is the contract**.
struct ModeIndicatorColorHexTests {
    @Test("hex round trip — writing a parsed color gives the same string")
    func roundTripsThroughColor() throws {
        for hex in ["#FF8000CC", "#00000000", "#FFFFFFFF", "#123456AB"] {
            let color = try #require(ModeIndicatorColor.color(fromHex: hex))
            #expect(ModeIndicatorColor.hex(from: color) == hex)
        }
    }

    /// Hand-written values are often lowercase — read them, but write in a single form (uppercase).
    @Test("Reads lowercase input and serializes as uppercase")
    func lowercaseInputNormalizesToUppercase() throws {
        let color = try #require(ModeIndicatorColor.color(fromHex: "#ff8000cc"))
        #expect(ModeIndicatorColor.hex(from: color) == "#FF8000CC")
    }

    @Test("The component order is RGBA")
    func componentsAreRedGreenBlueAlpha() throws {
        let color = try #require(ModeIndicatorColor.color(fromHex: "#FF000080"))
        let srgb = try #require(color.usingColorSpace(.sRGB))
        #expect(srgb.redComponent == 1)
        #expect(srgb.greenComponent == 0)
        #expect(srgb.blueComponent == 0)
        #expect(abs(srgb.alphaComponent - 128.0 / 255) < 0.0001)
    }

    /// Every unreadable value folds to unset (accent color) — one typo must not make the indicator disappear.
    /// Why `#+FFFFFFF` is in the table: `UInt32(_:radix:)` accepts a sign, so without a digit-count check it
    /// would pass silently.
    @Test("Every invalid input is nil")
    func malformedInputIsRejected() {
        for hex in [
            "FF8000CC", "#FF8000", "#FF8000CCC", "#GGGGGGGG", "", "#", "#+FFFFFFF", "#FF8000C",
        ] {
            #expect(ModeIndicatorColor.color(fromHex: hex) == nil, "\(hex)")
        }
    }

    /// `ColorPicker` gives Display P3 colors — sRGB conversion yields out-of-gamut components (negative, above 1), so
    /// without clamping `%02X` produces a string that is not 8 digits and **gets saved but cannot be read back**.
    @Test("Out-of-gamut colors serialize to valid 8 digits and read back")
    func outOfGamutColorSerializesAndParsesBack() throws {
        let p3 = NSColor(displayP3Red: 1, green: 0, blue: 0, alpha: 1)
        let hex = try #require(ModeIndicatorColor.hex(from: p3))
        #expect(hex.count == 9)
        #expect(hex.hasPrefix("#"))
        // Calling `allSatisfy` inside `#expect` makes the macro expansion lose rethrows — build the value outside
        // and pass it in.
        let digitsAreHex = hex.dropFirst().allSatisfy(\.isHexDigit)
        #expect(digitsAreHex)
        #expect(ModeIndicatorColor.color(fromHex: hex) != nil)
    }
}

/// Mode → color table. The decision is that the three modes follow the same rule (the model has no exceptions) and only VISUAL and V-LINE
/// share one color (the rationale is in the `ModeIndicatorColor.color(for:normal:insert:visual:)` comment).
struct ModeIndicatorColorForModeTests {
    private let normal = NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)
    private let insert = NSColor(srgbRed: 0, green: 1, blue: 0, alpha: 1)
    private let visual = NSColor(srgbRed: 0, green: 0, blue: 1, alpha: 1)

    private func color(_ mode: Mode) -> NSColor? {
        ModeIndicatorColor.color(for: mode, normal: normal, insert: insert, visual: visual)
    }

    /// If colors mixed, transitions would not show as colors — whether each of the three gets its own color is the core of the table.
    @Test("Each mode has its own color, only the two Visual modes share one")
    func modesMapToTheirColor() {
        #expect(color(.normal) == normal)
        #expect(color(.insert) == insert)
        #expect(color(.visualChar) == visual)
        #expect(color(.visualLine) == visual)
    }

    @Test("When unset, every mode is nil")
    func unsetColorsFallBackForEveryMode() {
        for mode in [Mode.normal, .insert, .visualChar, .visualLine] {
            #expect(
                ModeIndicatorColor.color(for: mode, normal: nil, insert: nil, visual: nil) == nil)
        }
    }
}

/// Color ownership and persistence — the same ownership model as toggle and style (the runtime SSOT is the property, didSet saves),
/// guarding against the same assertion trap (`object(forKey:) != nil` first). Creates neither a panel nor AX.
@MainActor
struct ModeIndicatorColorPersistenceTests {
    /// `#FF8000CC` = (1, 0.5, 0, 0.8) — 0.5 and 0.8 land on 0x80 and 0xCC, which pins the rounding too.
    private let orange = NSColor(srgbRed: 1, green: 0.5, blue: 0, alpha: 0.8)

    /// The default is the **absence** of a value — users who never touch the setting see the same accent color as before.
    @Test("Unset keys → both nil")
    func defaultsToUnset() {
        withTemporaryDefaults { defaults in
            let controller = ModeIndicatorController(defaults: defaults)
            #expect(controller.normalColor == nil)
            #expect(controller.insertColor == nil)
            #expect(controller.visualColor == nil)
        }
    }

    @Test("Normal color persistence: didSet saves → a new controller's init loads")
    func normalColorPersistsAcrossControllers() {
        withTemporaryDefaults { defaults in
            let first = ModeIndicatorController(defaults: defaults)
            first.normalColor = orange
            // Existence check first — without it, removing persistence entirely would pass as "unset".
            #expect(
                defaults.object(forKey: PreferenceKeys.onScreenModeIndicatorNormalColor) != nil)
            #expect(
                defaults.string(forKey: PreferenceKeys.onScreenModeIndicatorNormalColor)
                    == "#FF8000CC")

            let second = ModeIndicatorController(defaults: defaults)
            #expect(
                second.normalColor.flatMap(ModeIndicatorColor.hex(from:)) == "#FF8000CC")
        }
    }

    /// Insert has no persistent display, but its color lives by the same rule as the other two — the flash uses it.
    @Test("The Insert color persists under its own key")
    func insertColorUsesItsOwnKey() {
        withTemporaryDefaults { defaults in
            let first = ModeIndicatorController(defaults: defaults)
            first.insertColor = orange
            // Existence check first — without it, removing persistence entirely would pass as "unset".
            #expect(
                defaults.object(forKey: PreferenceKeys.onScreenModeIndicatorInsertColor) != nil)
            #expect(
                defaults.string(forKey: PreferenceKeys.onScreenModeIndicatorInsertColor)
                    == "#FF8000CC")
            #expect(defaults.object(forKey: PreferenceKeys.onScreenModeIndicatorNormalColor) == nil)

            let second = ModeIndicatorController(defaults: defaults)
            #expect(second.insertColor.flatMap(ModeIndicatorColor.hex(from:)) == "#FF8000CC")
        }
    }

    /// The keys must be separate so that choosing Normal does not overwrite Visual.
    @Test("The Visual color persists under its own key")
    func visualColorUsesItsOwnKey() {
        withTemporaryDefaults { defaults in
            let first = ModeIndicatorController(defaults: defaults)
            first.visualColor = orange
            #expect(
                defaults.object(forKey: PreferenceKeys.onScreenModeIndicatorVisualColor) != nil)
            #expect(defaults.object(forKey: PreferenceKeys.onScreenModeIndicatorNormalColor) == nil)

            let second = ModeIndicatorController(defaults: defaults)
            #expect(second.visualColor.flatMap(ModeIndicatorColor.hex(from:)) == "#FF8000CC")
            #expect(second.normalColor == nil)
        }
    }

    /// The path of "Reset to system accent" — the key must be removed for the accent color to follow **dynamically**. Ignoring
    /// the value while leaving it would bring it back on the next launch.
    @Test("Setting back to nil removes the key")
    func resettingRemovesTheKeys() {
        withTemporaryDefaults { defaults in
            let controller = ModeIndicatorController(defaults: defaults)
            controller.normalColor = orange
            controller.insertColor = orange
            controller.visualColor = orange
            controller.normalColor = nil
            controller.insertColor = nil
            controller.visualColor = nil
            #expect(defaults.object(forKey: PreferenceKeys.onScreenModeIndicatorNormalColor) == nil)
            #expect(defaults.object(forKey: PreferenceKeys.onScreenModeIndicatorInsertColor) == nil)
            #expect(defaults.object(forKey: PreferenceKeys.onScreenModeIndicatorVisualColor) == nil)

            let second = ModeIndicatorController(defaults: defaults)
            #expect(second.normalColor == nil)
            #expect(second.insertColor == nil)
            #expect(second.visualColor == nil)
        }
    }

    /// Even if a hand-written value is broken the indicator must appear — it folds to unset.
    @Test("An unreadable stored value folds to unset")
    func unreadableStoredValueFallsBackToUnset() {
        withTemporaryDefaults { defaults in
            defaults.set("neon", forKey: PreferenceKeys.onScreenModeIndicatorNormalColor)
            #expect(ModeIndicatorController(defaults: defaults).normalColor == nil)
        }
    }

    /// The same rationale as toggle and style — if no input was ever pushed, it touches neither the screen nor AX (the panel is
    /// only created on first display).
    @Test("Changing colors is harmless if no input was ever pushed")
    func changingColorsWithoutInputsIsHarmless() {
        withTemporaryDefaults { defaults in
            let controller = ModeIndicatorController(defaults: defaults)
            controller.normalColor = orange
            controller.visualColor = nil
            #expect(controller.normalColor == orange)
            #expect(controller.visualColor == nil)
        }
    }
}

/// Text on the user's color — takes the same check as the accent color as is. **Ignoring alpha is the contract**:
/// however transparent the background is made, the label must stay opaque black or white (the PRD accessibility NFR that
/// a label always accompanies it).
@MainActor
struct ModeIndicatorUserColorTextTests {
    @Test("A light user color flips to black text")
    func brightUserColorFlipsToBlackText() {
        #expect(
            ModeIndicatorPanel.textColor(on: NSColor(srgbRed: 1, green: 0.84, blue: 0, alpha: 1))
                == .black)
    }

    @Test("Alpha does not change the text color check")
    func alphaDoesNotChangeTheVerdict() {
        for alpha in [CGFloat(0), 0.2, 1] {
            #expect(
                ModeIndicatorPanel.textColor(
                    on: NSColor(srgbRed: 1, green: 0.84, blue: 0, alpha: alpha)) == .black)
            #expect(
                ModeIndicatorPanel.textColor(
                    on: NSColor(srgbRed: 0, green: 0.48, blue: 1, alpha: alpha)) == .white)
        }
    }
}
