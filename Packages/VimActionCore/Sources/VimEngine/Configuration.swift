extension VimEngine {
    /// Injected settings that tune engine behavior. Every engine default is off (an empty set);
    /// the app layer translates user settings into this value and injects it into `VimEngine.init`.
    public struct Configuration: Sendable {
        /// When an unmapped combo containing any of these modifiers arrives in Normal mode,
        /// escape to Insert. This option keeps text typed right after a cmd/opt shortcut
        /// (Spotlight, Raycast, etc.) from being blocked by Normal mode. An empty set keeps the existing behavior.
        public var normalModeEscapeModifiers: Set<Key.Modifier>

        public init(normalModeEscapeModifiers: Set<Key.Modifier> = []) {
            self.normalModeEscapeModifiers = normalModeEscapeModifiers
        }
    }
}
