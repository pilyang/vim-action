//
//  Preferences.swift
//  VimAction
//

import Foundation
import VimEngine

/// UserDefaults keys — each has a single owner that loads (init) and saves (didSet) it: the two
/// interception and escape keys belong to EventTapController, the six on-screen indicator keys
/// (toggle, persistent display, style and three per-mode colors) to ModeIndicatorController.
/// (The singular `PreferenceKey` is avoided because it collides with the SwiftUI protocol.)
/// `nonisolated` — the project default is MainActor isolation, which would make even the key
/// constants main-isolated, but the kill switch persists through these keys from a dedicated
/// thread, so they must be readable outside isolation.
nonisolated enum PreferenceKeys {
    /// Interception master toggle. On by default.
    static let interceptionEnabled = "interceptionEnabled"
    /// Option to auto-escape Normal mode on cmd/opt combos.
    static let normalModeEscapeEnabled = "normalModeEscapeEnabled"
    /// On-screen mode indicator (flash + persistent badge) on/off. On by default.
    static let onScreenModeIndicatorEnabled = "onScreenModeIndicatorEnabled"
    /// Persistent display of the on-screen indicator (the badge or border that stays while not in
    /// Insert) on/off — when off, only the flash remains. On by default.
    static let onScreenModeIndicatorPersistentEnabled = "onScreenModeIndicatorPersistentEnabled"
    /// Persistent display style of the on-screen indicator — the raw string of
    /// `ModeIndicatorPresentationStyle`. Badge by default.
    static let onScreenModeIndicatorStyle = "onScreenModeIndicatorStyle"
    /// Normal mode indicator color — an sRGB `#RRGGBBAA` string (8 uppercase digits). **Having no
    /// default constant is by design**: the default is the absence of a value (no key = system
    /// accent color), so users who never touch the setting see no change in appearance. An
    /// unreadable value also folds into absence.
    static let onScreenModeIndicatorNormalColor = "onScreenModeIndicatorNormalColor"
    /// Insert mode indicator color — same format and same default rule as above. Insert has no
    /// persistent display, so this color shows only in the INSERT flash at the moment of switching.
    static let onScreenModeIndicatorInsertColor = "onScreenModeIndicatorInsertColor"
    /// Visual mode (shared by VISUAL and V-LINE) indicator color — same format and same default
    /// rule as above.
    static let onScreenModeIndicatorVisualColor = "onScreenModeIndicatorVisualColor"
    /// Whether first-launch onboarding (opening the Settings window automatically) has already been
    /// shown. Unlike the keys above, AppState owns it.
    static let didShowOnboarding = "didShowOnboarding"

    /// Product default of the escape option — read by EventTapController init.
    static let normalModeEscapeEnabledDefault = true
    /// Product default of the indicator — read by ModeIndicatorController init. **Being on is a
    /// decision**: this feature is a safety device against "typing without knowing the mode", so it
    /// has to protect first-launch users.
    static let onScreenModeIndicatorEnabledDefault = true
    /// Product default of persistent display — on. The hybrid policy (flash on switching +
    /// persistent display outside Insert) is the default; keeping only the flash is an opt-out
    /// chosen in Settings (`20260914_mode-indicator-display-policy.md`).
    static let onScreenModeIndicatorPersistentEnabledDefault = true
    /// Product default of the style — the badge. Window and screen borders are alternative styles
    /// chosen in Settings (`20260914_mode-indicator-display-policy.md`). A missing or unknown value
    /// also means this.
    static let onScreenModeIndicatorStyleDefault = ModeIndicatorPresentationStyle.badge
}

/// Whether to push the Settings window up at launch — only when not trusted and never shown yet.
///
/// As an `LSUIElement` app, launching opens no window and the only not-trusted signal is the menu
/// bar glyph, so the user does not even know a permission is needed. Discoverability comes only
/// from pushing.
///
/// "Has been shown" must be checked with `object(forKey:) != nil` — `defaults.bool` returns false
/// even for an unset key, so comparing values alone would not notice the persistence code being
/// deleted (a known assertion trap in this repo). A pure function, so unit tests cover every
/// branch (the same pattern as `eventTapStatusText`).
func shouldPresentOnboarding(isTrusted: Bool, defaults: UserDefaults) -> Bool {
    !isTrusted && defaults.object(forKey: PreferenceKeys.didShowOnboarding) == nil
}

/// The single point that translates the escape option into the engine Configuration.
/// on = cmd/opt (product default), off = empty set (ctrl is excluded because it may collide with
/// future Vim keys — confirmed by the user 2026-07-14).
func makeConfiguration(normalModeEscapeEnabled: Bool) -> VimEngine.Configuration {
    .init(normalModeEscapeModifiers: normalModeEscapeEnabled ? [.command, .option] : [])
}

extension UserDefaults {
    /// Reads an unset key as the given default — `register(defaults:)` is process-wide and would
    /// tangle with the suite injection of tests, so it is not used.
    func bool(forKey key: String, default defaultValue: Bool) -> Bool {
        object(forKey: key) == nil ? defaultValue : bool(forKey: key)
    }
}
