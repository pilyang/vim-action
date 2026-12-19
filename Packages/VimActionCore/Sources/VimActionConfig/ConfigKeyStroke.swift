/// One key stroke expressed by the config.
///
/// **Platform neutral** — conversion to `CGKeyCode`/`CGEventFlags` is the app's (`KeyStroke`) job, so it is not here.
public struct ConfigKeyStroke: Hashable, Sendable {
    public let key: ConfigKey
    public let modifiers: Set<ConfigModifier>

    public init(_ key: ConfigKey, _ modifiers: Set<ConfigModifier> = []) {
        self.key = key
        self.modifiers = modifiers
    }

    /// Parses a `[modifier-]key` token. Modifier order does not matter, and **only all-lowercase** is valid —
    /// `Cmd-Down` fails the same way as an unknown keyword (no case tolerance).
    ///
    /// Kept internal to the parser so the notation never leaves the file.
    init?(token: String) {
        let components = token.split(separator: "-", omittingEmptySubsequences: false)
        guard let keyName = components.last, let key = ConfigKey(rawValue: String(keyName)) else {
            return nil
        }

        var modifiers: Set<ConfigModifier> = []
        for component in components.dropLast() {
            guard let modifier = ConfigModifier(rawValue: String(component)) else { return nil }
            modifiers.insert(modifier)
        }

        self.init(key, modifiers)
    }
}

/// Key names v1, eleven of them. Character keys (`cmd-z` and the like) depend on the layout, so v1 excludes them.
public enum ConfigKey: String, Hashable, Sendable, CaseIterable {
    case left
    case right
    case up
    case down
    case `return`
    case escape
    case tab
    case home
    case end
    case pageUp = "page_up"
    case pageDown = "page_down"
}

public enum ConfigModifier: String, Hashable, Sendable, CaseIterable {
    case cmd
    case opt
    case ctrl
    case shift
}
