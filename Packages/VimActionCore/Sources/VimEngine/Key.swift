/// The input value the event tap layer hands to the engine after normalizing a `CGEvent`.
///
/// The engine has no macOS dependencies, so it knows nothing of `CGKeyCode` or `CGEventFlags`.
/// The tap layer translating those into this representation is the contract between the two worlds.
///
/// Characters are generalized as `Character` and modifiers are split into a `Set`. A pure enum (`.h`, `.dollar`…)
/// grows a case per key set, modifier combinations explode the cases, and it cannot hold arbitrary characters (`f{char}`).
public struct Key: Hashable, Sendable {
    /// The normalized body of a physical key. Character keys are generalized into one `Character`,
    /// and only keys that cannot be expressed as a character get their own cases.
    public enum Base: Hashable, Sendable {
        case char(Character)
        case escape
        case enter
        case tab
        case space
    }

    /// Shift is not included here — see the normalization rule below.
    public enum Modifier: Hashable, Sendable {
        case control
        case option
        case command
    }

    public var base: Base
    public var modifiers: Set<Modifier>

    public init(_ base: Base, _ modifiers: Set<Modifier> = []) {
        self.base = base
        self.modifiers = modifiers
    }
}

extension Key {
    /// Normalization rule: shift already reflected in the character is not put into `modifiers`.
    ///
    /// So `$`, `G` and `^` arrive as their own `Character` and carry no `.shift` modifier.
    /// (`Modifier` has no shift in the first place.) `modifiers` is used only for Ctrl/Option/Command
    /// combinations not absorbed into a character (e.g. `Ctrl-d`).
    public static func char(_ character: Character, _ modifiers: Set<Modifier> = []) -> Key {
        Key(.char(character), modifiers)
    }

    public static let escape = Key(.escape)
    public static let enter = Key(.enter)
    public static let tab = Key(.tab)
    public static let space = Key(.space)
}
