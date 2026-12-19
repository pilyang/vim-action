//
//  ModeIndicatorColor.swift
//  VimAction
//

import AppKit
import VimEngine

/// The **pure layer** of indicator colors — stored string ↔ color conversion and the mode → color table.
/// It knows neither the screen nor UserDefaults (ownership, persistence and application belong to
/// `ModeIndicatorController`), so all of it is verified with tables.
///
/// Why the storage format is an sRGB `#RRGGBBAA` string: it can be read and written with `defaults`,
/// parsing and serialization are pure functions, and it is not tied to the appearance (light/dark).
nonisolated enum ModeIndicatorColor {
    /// Stored string → color. Accepts only `#` + exactly 8 hex digits, case-insensitive — the user
    /// can put the value in directly with `defaults write`. Everything else is `nil` (= unset = accent
    /// color): one unreadable value must never keep the indicator from showing.
    ///
    /// `UInt32(_:radix:)` accepts a sign (`+FFFFFFF`), so **a separate hex-digit check is needed**.
    static func color(fromHex hex: String) -> NSColor? {
        let digits = hex.dropFirst()
        guard hex.count == 9, hex.hasPrefix("#"), digits.allSatisfy(\.isHexDigit),
            let value = UInt32(digits, radix: 16)
        else { return nil }
        func component(_ shift: UInt32) -> CGFloat {
            CGFloat((value >> shift) & 0xFF) / 255
        }
        return NSColor(
            srgbRed: component(24), green: component(16), blue: component(8), alpha: component(0))
    }

    /// Color → stored string. A color that cannot be converted to sRGB (pattern or image colors) is `nil`.
    ///
    /// **Clamping the components is a contract**: `ColorPicker` gives Display P3 colors, and the sRGB
    /// conversion returns out-of-gamut components as negative or above 1. Fed to `%02X` as is, they
    /// produce a string that is not 8 digits and does not read back — saved, yet unset on the next launch.
    static func hex(from color: NSColor) -> String? {
        guard let srgb = color.usingColorSpace(.sRGB) else { return nil }
        func byte(_ component: CGFloat) -> Int {
            Int((min(max(component, 0), 1) * 255).rounded())
        }
        return String(
            format: "#%02X%02X%02X%02X", byte(srgb.redComponent), byte(srgb.greenComponent),
            byte(srgb.blueComponent), byte(srgb.alphaComponent))
    }

    /// Mode → user color. `nil` draws with the system accent color (that is how unset shows).
    ///
    /// All three modes follow the same rule — the model has no exceptions ("a color per mode, accent
    /// color when unset"). Insert has no persistent display, so its color shows only in the INSERT
    /// flash at the moment of the switch — Insert is still not drawn in the Normal color, because then
    /// the Insert-entry flash would not show the switch in color. VISUAL and V-LINE share one color:
    /// they are the same mode family, and color is the second signal that separates mode families
    /// (the first is the label that always accompanies it).
    static func color(for mode: Mode, normal: NSColor?, insert: NSColor?, visual: NSColor?)
        -> NSColor?
    {
        switch mode {
        case .normal: normal
        case .insert: insert
        case .visualChar, .visualLine: visual
        }
    }
}
