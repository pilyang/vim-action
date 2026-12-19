import Testing

@testable import VimEngine

/// A fixture describing, for one key sequence fed in order, the expected output at each step and the final mode.
///
/// Later fixtures, such as the movement key set, are added in per-group files as code tables
/// (e.g. `MotionFixtures.swift`) that plug this type straight into `@Test(arguments:)`.
///
/// Fixtures are Swift code tables, not JSON — type or contract changes surface as compile errors rather than
/// runtime decoding errors, and renames carry through to the fixtures.
struct KeySequenceFixture: Sendable, CustomTestStringConvertible {
    /// The name that identifies the fixture in failure reports.
    let name: String
    /// Starting mode. When omitted, the engine default (Insert).
    let startMode: Mode
    /// Engine settings to inject. When omitted, the defaults (all off).
    let configuration: VimEngine.Configuration
    /// Each key and the expected output right after feeding it.
    let steps: [Step]
    /// The expected mode after the whole sequence is fed.
    let finalMode: Mode

    struct Step: Sendable {
        let key: Key
        let expect: EngineOutput
    }

    init(
        _ name: String,
        startMode: Mode = .insert,
        configuration: VimEngine.Configuration = .init(),
        steps: [Step],
        finalMode: Mode
    ) {
        self.name = name
        self.startMode = startMode
        self.configuration = configuration
        self.steps = steps
        self.finalMode = finalMode
    }

    var testDescription: String { name }
}

/// A helper for writing fixtures briefly, as in `[.escape → .swallow, .char("i") → .swallow]`.
func step(_ key: Key, _ expect: EngineOutput) -> KeySequenceFixture.Step {
    KeySequenceFixture.Step(key: key, expect: expect)
}

/// Runs one fixture and checks each step's output and the final mode.
func expectFixture(_ fixture: KeySequenceFixture, sourceLocation: SourceLocation = #_sourceLocation) {
    var engine = VimEngine(mode: fixture.startMode, configuration: fixture.configuration)
    for (index, step) in fixture.steps.enumerated() {
        let output = engine.handle(step.key)
        #expect(output == step.expect, "step \(index) (\(step.key)) output mismatch", sourceLocation: sourceLocation)
    }
    #expect(engine.mode == fixture.finalMode, "final mode mismatch", sourceLocation: sourceLocation)
}
