//
//  EventTapDecisionTests.swift
//  VimActionTests
//

import Carbon.HIToolbox
import CoreGraphics
import Testing
import VimEngine
@testable import VimAction

/// Fixture: key sequence → how the last key is handled (pass-through or not) and the final mode.
///
/// The engine is internal to the controller, so its state cannot be injected — entering
/// Normal is driven by an Esc event too. Checks stop at the return value (nil/non-nil) and
/// `mode`: the content of actions belongs to the engine tests, and coupling to it here would
/// break app tests every time the engine output grows.
struct EventTapDecisionFixture: Sendable, CustomTestStringConvertible {
    var name: String
    var sequence: [KeyStroke]
    var lastKeyPassesThrough: Bool
    var finalMode: Mode

    init(_ name: String, _ sequence: [KeyStroke], passesThrough: Bool, finalMode: Mode) {
        self.name = name
        self.sequence = sequence
        self.lastKeyPassesThrough = passesThrough
        self.finalMode = finalMode
    }

    var testDescription: String { name }
}

/// Cases that hold regardless of layout — only special keys (keycode match) are used.
let layoutInvariantDecisionFixtures: [EventTapDecisionFixture] = [
    .init(
        "Insert: Space passes through",
        [KeyStroke(kVK_Space)],
        passesThrough: true, finalMode: .insert
    ),
    .init(
        "Insert: Esc swallowed + switch to Normal",
        [KeyStroke(kVK_Escape)],
        passesThrough: false, finalMode: .normal
    ),
    .init(
        "Normal: Cmd+Space passes through + back to Insert (escape combo on by default)",
        [KeyStroke(kVK_Escape), KeyStroke(kVK_Space, [.maskCommand])],
        passesThrough: true, finalMode: .insert
    ),
]

/// Character key cases — the keycode↔character pairs hold only on QWERTY-family layouts.
let qwertyDecisionFixtures: [EventTapDecisionFixture] = [
    .init(
        "Insert: character j passes through",
        [KeyStroke(kVK_ANSI_J)],
        passesThrough: true, finalMode: .insert
    ),
    .init(
        "Normal: h swallowed (replace — actions go to the execution queue)",
        [KeyStroke(kVK_Escape), KeyStroke(kVK_ANSI_H)],
        passesThrough: false, finalMode: .normal
    ),
    .init(
        "Normal: i swallowed + switch to Insert",
        [KeyStroke(kVK_Escape), KeyStroke(kVK_ANSI_I)],
        passesThrough: false, finalMode: .insert
    ),
    .init(
        "Normal: unmapped q swallowed",
        [KeyStroke(kVK_Escape), KeyStroke(kVK_ANSI_Q)],
        passesThrough: false, finalMode: .normal
    ),
]

@MainActor
struct EventTapDecisionTests {
    @Test("Key sequence → decision and mode — layout-invariant", arguments: layoutInvariantDecisionFixtures)
    func decideLayoutInvariant(_ fixture: EventTapDecisionFixture) throws {
        try assertDecision(fixture)
    }

    @Test(
        "Key sequence → decision and mode — QWERTY characters",
        .enabled("the keycode↔character expectations hold only on QWERTY-family layouts") {
            await isQwertyLayout()
        },
        arguments: qwertyDecisionFixtures
    )
    func decideQwerty(_ fixture: EventTapDecisionFixture) throws {
        try assertDecision(fixture)
    }

    private func assertDecision(_ fixture: EventTapDecisionFixture) throws {
        // A pure method path that does not involve installing the tap — startIfPermitted is not called.
        // Inject a temporary suite: .standard would leak settings persisted by real use on this machine.
        try withTemporaryDefaults { defaults in
            let controller = EventTapController(defaults: defaults)
            var lastResult: Unmanaged<CGEvent>?
            for stroke in fixture.sequence {
                let event = try #require(
                    CGEvent(keyboardEventSource: nil, virtualKey: stroke.keyCode, keyDown: true),
                    "Failed to create a synthetic CGEvent: \(fixture.name)"
                )
                event.flags = stroke.flags
                lastResult = controller.handleKeyDown(event)
            }
            #expect((lastResult != nil) == fixture.lastKeyPassesThrough, "\(fixture.name)")
            #expect(controller.mode == fixture.finalMode, "\(fixture.name)")
        }
    }
}
