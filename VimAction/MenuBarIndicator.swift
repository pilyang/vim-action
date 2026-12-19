//
//  MenuBarIndicator.swift
//  VimAction
//

import VimEngine

/// What the menu bar shows right now — the single result of the priority ladder. The glyph, the
/// accessibility text and whether to use the custom image are all derived from it.
///
/// It is `nonisolated` because this type is a pure value — the overlay's display check compares
/// ladder results outside isolation (`ModeIndicatorController.presentation`).
///
/// The ladder is gathered into one value to prevent drift: if the three derivations each
/// re-implemented the priority, fixing just one would still compile, and the breakage that follows
/// is silent (e.g. Visual-line's custom "Vl" image staying frozen in a state where nothing is
/// intercepted).
nonisolated enum MenuBarIndicator: Equatable {
    /// The tap is not up (not permitted, broken, shut down).
    case inactive
    /// The interception master toggle is off.
    case interceptionOff
    /// The target app (the non-self cache `lastNonSelfBundleID`) is in `config.yaml`'s disable
    /// list.
    case appDisabled
    /// OS Secure Event Input is suppressing key delivery.
    case secureInput
    /// None of the above, so the mode is actually live.
    case mode(Mode)

    /// The SF Symbol name to show. Fill is the "are keys blocked" axis, so states where keys pass
    /// through (`appDisabled`, Insert) are unfilled.
    var glyph: String {
        switch self {
        case .inactive: "square.dashed"
        case .interceptionOff: "square.slash"
        case .appDisabled: "minus.square"
        case .secureInput: "lock.square"
        case .mode(let mode): mode.menuBarGlyph
        }
    }

    /// Menu bar state text read by people, e.g. VoiceOver.
    var accessibilityLabel: String {
        switch self {
        case .inactive: "VimAction — inactive"
        case .interceptionOff: "VimAction — disabled"
        // Same wording as the menu item 'Disable for This App' — ties the cause to the way out.
        case .appDisabled: "VimAction — disabled for this app"
        case .secureInput: "VimAction — paused for secure input"
        case .mode(let mode): "VimAction — \(mode.displayName) mode"
        }
    }

    /// Only Visual-line is drawn with the custom "Vl" template image (SF Symbols' letter squares
    /// hold only one letter, so there is no `vl.square`). It is true **only when the mode is
    /// actually displayed** after passing the ladder, so this derivation need not follow when a
    /// new state joins the ladder.
    var showsVisualLineGlyph: Bool { self == .mode(.visualLine) }

    /// The priority ladder — written only once, here.
    ///
    /// **Tap broken > master toggle off > disabled per app > Secure Input > mode**. Broader states
    /// beat narrower ones (the first two mean no interception regardless of app), and the user's
    /// intent beats the OS's temporary suppression — showing `lock.square` in an app the user
    /// disabled would suggest "it resumes once SEI is released", but in this app nothing is
    /// intercepted even after release.
    ///
    /// It is part of the contract that `isTargetAppDisabled` is **on the non-self cache axis** (not
    /// the frontmost app, which is the gate's check axis) — see
    /// `FrontmostAppGate.isTargetAppDisabled`.
    ///
    /// status and mode are `private(set)`, so `.running`/`.secureInput` cannot be produced through
    /// the controller — only a pure function lets every branch be unit-tested (same pattern as
    /// `eventTapStatusText`; being a static on the type matches `FrontmostAppGate.isDisabled`).
    static func resolve(
        status: EventTapController.Status,
        isInterceptionEnabled: Bool,
        isTargetAppDisabled: Bool,
        mode: Mode
    ) -> MenuBarIndicator {
        switch status {
        case .running, .secureInput:
            guard isInterceptionEnabled else { return .interceptionOff }
            if isTargetAppDisabled { return .appDisabled }
            return status == .secureInput ? .secureInput : .mode(mode)
        default:
            return .inactive
        }
    }
}
