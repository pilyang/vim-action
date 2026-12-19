import VimEngine

/// `profiles/<bundle-id>.yaml` — only for refining behavior in special apps. Six fields, no `enabled`
/// (per-app on/off is owned solely by `config.yaml`).
///
/// **Every field except `strategy` and `keyboardFamily` is optional or an empty collection** — code constants such as
/// the scroll defaults 15/30 belong to the app; this layer only expresses "no value". Only those two carry defaults because
/// for them "unspecified" is not the absence of a value but **a decided default behavior**.
public struct AppProfile: Hashable, Sendable {
    /// The bundled default strategy — what an app runs with when it has **no** profile or does not set `strategy`.
    ///
    /// **Being a single constant is the contract.** The default really lives in two places — the parser default (file
    /// exists, field absent) and the app-side no-profile path (`ResolvedProfile.noProfile`) — and changing only one would make
    /// the two cases behave differently. The `keyboard` → `auto` switch is this commit, after passing the dogfooding gate (2026-08-14 —
    /// every edge of the verdict state machine fired in real use: Slack fail → protection, Notion deny list, re-probe recovery,
    /// TextEdit trusted → AX, no incidents); if problems arise, revert only this commit
    /// (the bundled default strategy in architecture `auto-strategy-probe.md`).
    public static let defaultStrategy: ProfileStrategy = .auto

    /// Display name.
    public let name: String?
    /// This app's execution strategy. `defaultStrategy` when unspecified.
    public let strategy: ProfileStrategy
    /// Element family for keyboard execution. `.keyMapping` when unspecified, so the behavior diff is zero.
    public let keyboardFamily: KeyboardFamily
    /// Scroll line count overrides fitted to the viewport (valid 1...200).
    public let halfPageLines: Int?
    public let fullPageLines: Int?
    /// Per-motion overrides and disables. Look them up with `motionOverride(for:)`.
    public let motions: [Motion: ConfigOverride]
    /// Command overrides and disables. A sequence replaces **the action's own key** (Return for o/O, Cmd-V for p, etc.),
    /// while the motion prefix that positions it stays owned by `motions`.
    public let actions: [ConfigAction: ConfigOverride]

    public init(
        name: String? = nil,
        strategy: ProfileStrategy = defaultStrategy,
        keyboardFamily: KeyboardFamily = .keyMapping,
        halfPageLines: Int? = nil,
        fullPageLines: Int? = nil,
        motions: [Motion: ConfigOverride] = [:],
        actions: [ConfigAction: ConfigOverride] = [:]
    ) {
        self.name = name
        self.strategy = strategy
        self.keyboardFamily = keyboardFamily
        self.halfPageLines = halfPageLines
        self.fullPageLines = fullPageLines
        self.motions = motions
        self.actions = actions
    }

    /// The **single point** for looking up motion overrides.
    ///
    /// Append-only motions (a/A) are not in the vocabulary; they inherit the override or disable of their base motion
    /// (`char_right`/`line_end`) here — from the user's point of view, the line end of `$` and of `A` is the same concept.
    public func motionOverride(for motion: Motion) -> ConfigOverride? {
        motions[MotionVocabulary.overrideKey(for: motion)]
    }
}

/// A `motions:` or `actions:` value — a sequence override or disable. The two sections share the value grammar and
/// robustness rules, so they share one type. Only what gets replaced differs: for a motion, that motion's sequence;
/// for an action, **the action's own key**.
public enum ConfigOverride: Hashable, Sendable {
    /// Replaces the whole key sequence. **Always one or more** — the parser filters out empty arrays
    /// (protecting the mapper invariant "supported ⟹ non-empty sequence").
    case strokes([ConfigKeyStroke])
    /// Every vocabulary item that uses this entry (for a motion, `G`, `dG`, `vG`) becomes an honest skip —
    /// the same as the mapper's `nil` path.
    case disabled
}

/// A `strategy:` value — what this app's actions are executed with.
///
/// The rationale for the dual strategy is in architecture `strategy-dispatch.md`; `auto` became
/// properly parsed in PR-D2.
public enum ProfileStrategy: String, Hashable, Sendable, CaseIterable {
    /// Executes with AX range/caret writes. Unsupported actions are delegated to keyboard (delegation table).
    case accessibility
    /// Executes with synthetic key events.
    case keyboard
    /// Leaves it to the probe verdict — trusted means accessibility, pending or untrusted means keyboard.
    ///
    /// **This value never reaches the execution layer**: the callback folds it with the verdict into the effective strategy
    /// (`effectiveStrategy(_:verdict:)`) and carries that in `DispatchContext`; adapters see only the folded value.
    /// The verdict layers and lifetimes are owned (SSOT) by architecture `auto-strategy-probe.md`.
    case auto
}

/// A `keyboard_family:` value — whether keyboard execution recognizes the element or bypasses it.
///
/// **An explicit-only axis that auto-detection never selects** — force-text is a way of discarding the filtering layer
/// that blocks editing in non-text UI (the layer that keeps `dd` from deleting files in Finder),
/// so a single resolver misreport gets promoted into a destructive sequence (architecture `keyboard-adapter.md`).
///
/// The substitution applies **only on the keyboard execution side** (the filtering gate, the mapper call, the `.nonText`
/// block inside the mapper and the hybrid delegated part all see the substituted value). The AX branch keeps the original family.
/// The substitution happens in **one place**: the entry of `KeyboardAdapter.mapping`.
public enum KeyboardFamily: String, Hashable, Sendable, CaseIterable {
    /// Recognizes the element family to pick sequences and filter out dangerous vocabulary — the default and the preferred fallback.
    case keyMapping = "key_mapping"
    /// Bypasses element detection and always emits the TextArea sequence — a last resort.
    case forceText = "force_text"
}

/// `actions:` vocabulary v1, five entries — derived from `VimAction` cases.
public enum ConfigAction: String, Hashable, Sendable, CaseIterable {
    case openLine = "open_line"
    case paste
    case undo
    case redo
    case scroll

    /// Whether a sequence override is meaningful — the same as whether the action has its own key.
    /// Only `scroll` does not: the strokes it posts are exactly the `line_down`/`line_up` motions, so overriding belongs to
    /// `motions`, and it would also clash with its count unit of "repeat by the line count".
    var hasOwnKey: Bool { self != .scroll }
}
