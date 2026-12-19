//
//  ResolvedProfile.swift
//  VimAction
//

import Carbon.HIToolbox
import CoreGraphics
import VimActionConfig
import VimEngine

/// The profile the execution path consumes — `AppProfile` converted **once at load**
/// (the `ConfigKeyStroke` → `KeyStroke` conversion is not done on every dispatch).
///
/// Being a `Sendable` value is part of the contract: it is read on main as a snapshot at the
/// moment of key input and crosses to the post serial queue (`DispatchContext`).
nonisolated struct ResolvedProfile: Equatable, Sendable {
    /// The app-side counterpart of `ConfigOverride` — the sequence is already `KeyStroke`s.
    enum Override: Equatable, Sendable {
        /// Replaces the whole key sequence — always 1 or more by the parser invariant
        /// ("supported ⟹ not an empty sequence").
        case strokes([KeyStroke])
        /// Every vocabulary item that uses this entry becomes an honest skip.
        case disabled

        init(_ override: ConfigOverride) {
            switch override {
            case .strokes(let strokes): self = .strokes(strokes.map(KeyStroke.init))
            case .disabled: self = .disabled
            }
        }
    }

    let name: String?
    /// The strategy **the user declared** for this app — what the execution check looks at is not
    /// this but the effective strategy folded together with the verdict
    /// (`DispatchContext.effectiveStrategy`). The original stays here because whether it came from
    /// `.auto` is material for observation (the strategy source label).
    ///
    /// **`ProfileStrategy` is not redeclared as an app-side type.** `Override` was redeclared
    /// because `ConfigKeyStroke` had to be translated into `KeyStroke`, but the strategy is a pure
    /// enum value with nothing to translate, and `ConfigAction` already passes through as is.
    let strategy: ProfileStrategy
    /// Element family for keyboard execution — `.forceText` bypasses the filtering. For the same
    /// reason the app-side type is not redeclared. It is consumed in **one place**, the effective
    /// family substitution in `KeyboardAdapter.mapping` (substitution only on the keyboard
    /// execution side — `usesAXWrite` and the AX branch look at the original family).
    let keyboardFamily: KeyboardFamily
    /// Scroll line count overrides — an explicit value **takes precedence** over the exact AX
    /// viewport value, and that extent read is skipped altogether. With `nil`, the AX viewport is
    /// tried, and if that also fails, `CommandKeyMapper`'s code constants (15/30) apply (the ladder
    /// and its reasons: `CommandKeyMapper.lineCount`).
    let halfPageLines: Int?
    let fullPageLines: Int?
    let motionOverrides: [Motion: Override]
    let actionOverrides: [ConfigAction: Override]

    /// No overrides — every mapper behaves exactly as its built-in table. The mappers' default,
    /// and the **builtIn re-lookup sentinel** the adapter uses to tell "is this skip caused by the
    /// profile".
    ///
    /// **It does not follow the bundled default strategy (`AppProfile.defaultStrategy`)** — that
    /// axis is handled by `noProfile`, which means the profile is absent. The `.keyboard` here is
    /// closer to "this value says nothing about the strategy" than to "strategy unspecified", and
    /// the mappers do not look at the strategy, so it is harmless.
    static let empty = ResolvedProfile()

    /// An app with **no profile file** — the same value as an empty profile file. It goes through
    /// `AppProfile()` to get the strategy from **the same constant** as the parser default (the
    /// default does not split into two places — `AppProfile.defaultStrategy`).
    static let noProfile = ResolvedProfile(AppProfile())

    private init() {
        name = nil
        strategy = .keyboard
        keyboardFamily = .keyMapping
        halfPageLines = nil
        fullPageLines = nil
        motionOverrides = [:]
        actionOverrides = [:]
    }

    init(_ profile: AppProfile) {
        name = profile.name
        strategy = profile.strategy
        keyboardFamily = profile.keyboardFamily
        halfPageLines = profile.halfPageLines
        fullPageLines = profile.fullPageLines
        // The base inheritance of the append-only motions (a/A) lives inside
        // `motionOverride(for:)` — the package's internal vocabulary table is not accessible, so
        // every case is baked through this public API.
        var overrides: [Motion: Override] = [:]
        for motion in Motion.allCases {
            if let override = profile.motionOverride(for: motion) {
                overrides[motion] = Override(override)
            }
        }
        motionOverrides = overrides
        actionOverrides = profile.actions.mapValues(Override.init)
    }

    /// Override of the action's **own key** — with `nil` the mapper uses its built-in constant.
    /// `.disabled` also folds to `nil` here: the adapter filters it out before the mapping lookup,
    /// so it never reaches the mapper.
    ///
    /// Being a named property is part of the contract — the mappers do not know the config
    /// vocabulary (`ConfigAction`), and `ResolvedProfile` remains the only translation point
    /// between config and execution.
    var newLineStrokes: [KeyStroke]? { strokes(for: .openLine) }

    /// Whether the key that makes a line is **turned off by the user.** `nil` from
    /// `newLineStrokes` lumps together "no override" and "disable", so a place that must not
    /// fail open to the default `Return` asks separately — the newline synthesis of a linewise `p`
    /// on the last line is that place (the adapter filters `.openLine` before the mapping lookup,
    /// but `.paste` does not pass that gate).
    var newLineDisabled: Bool { actionOverrides[.openLine] == .disabled }
    var pasteStrokes: [KeyStroke]? { strokes(for: .paste) }
    var undoStrokes: [KeyStroke]? { strokes(for: .undo) }
    var redoStrokes: [KeyStroke]? { strokes(for: .redo) }

    private func strokes(for action: ConfigAction) -> [KeyStroke]? {
        guard case .strokes(let strokes) = actionOverrides[action] else { return nil }
        return strokes
    }
}

// `nonisolated` is required — the project's default isolation (MainActor) also applies to
// extension members, so left alone this init would be bound to MainActor and the
// `strokes.map(KeyStroke.init)` above would raise an isolation warning.
nonisolated extension KeyStroke {
    /// Config notation (platform-neutral) → one execution keystroke. Arrow and function keys are
    /// layout-independent fixed key codes, so they have none of the layout issues of character
    /// keys (which is also why the config vocabulary excluded character keys in v1).
    ///
    /// Both switches are **intentionally exhaustive** — when the config vocabulary grows, the
    /// compiler forces the platform mapping decision here (being the opposite direction of the
    /// "no exhaustive switch in VimAction" contract is correct).
    init(_ stroke: ConfigKeyStroke) {
        let keyCode: Int
        switch stroke.key {
        case .left: keyCode = kVK_LeftArrow
        case .right: keyCode = kVK_RightArrow
        case .up: keyCode = kVK_UpArrow
        case .down: keyCode = kVK_DownArrow
        case .return: keyCode = kVK_Return
        case .escape: keyCode = kVK_Escape
        case .tab: keyCode = kVK_Tab
        case .home: keyCode = kVK_Home
        case .end: keyCode = kVK_End
        case .pageUp: keyCode = kVK_PageUp
        case .pageDown: keyCode = kVK_PageDown
        }

        var flags: CGEventFlags = []
        for modifier in stroke.modifiers {
            switch modifier {
            case .cmd: flags.insert(.maskCommand)
            case .opt: flags.insert(.maskAlternate)
            case .ctrl: flags.insert(.maskControl)
            case .shift: flags.insert(.maskShift)
            }
        }

        self.init(keyCode, flags)
    }
}
