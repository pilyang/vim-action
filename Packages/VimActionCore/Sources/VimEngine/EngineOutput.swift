/// The engine's instruction to the tap layer on how to handle an incoming key event.
public enum EventDecision: Hashable, Sendable {
    /// Swallow the event — the original key input is not delivered to the frontmost app.
    case swallow
    /// Pass the event through — the engine stays out and the original reaches the app unchanged.
    case passthrough
    /// Replace the original — swallow it, then run `actions` in its place.
    case replace
}

/// The result of one `handle(_:)` call: how to handle this key, and the abstract actions to run.
public struct EngineOutput: Hashable, Sendable {
    public var decision: EventDecision
    public var actions: [VimAction]

    public init(decision: EventDecision, actions: [VimAction] = []) {
        self.decision = decision
        self.actions = actions
    }

    /// Let the original key flow through to the app unchanged (engine not involved).
    public static let passthrough = EngineOutput(decision: .passthrough)
    /// Swallow the original key (no action — e.g. a mode-switch key).
    public static let swallow = EngineOutput(decision: .swallow)
    /// Swallow the original key and run `actions` in its place (e.g. a motion key).
    public static func replace(_ actions: [VimAction]) -> EngineOutput {
        EngineOutput(decision: .replace, actions: actions)
    }
}
