import Testing

@testable import VimEngine

/// Cancellation depth matrix — exhaustively checks Esc (exact match) and escape modifier combos at
/// each depth of a partial command (while typing a count / after `d` / after `di` / after `d3`).
///
/// Rule: cancellation is a cross-cutting rule that takes precedence over any mapping.
/// - Esc → if something is pending, discard it all + swallow (so a cancelling Esc does not also
///   close an app modal); otherwise passthrough (deliver the cancel to the app) — Normal kept either way
/// - Escape combo → discard all pending + passthrough + transition to Insert
///
/// Each fixture also checks, with a follow-up key (w), that pending really is empty after the cancel.

private let escapeOnCmdOpt = VimEngine.Configuration(normalModeEscapeModifiers: [.command, .option])
private let cmdSpace = Key(.space, [.command])

/// Entry sequences per partial-command depth (every key is swallowed while accumulating).
private let pendingDepths: [(label: String, keys: [Key])] = [
    ("typing a count (3)", [.char("3")]),
    ("typing a two-digit count (12)", [.char("1"), .char("2")]),
    ("operator pending (d)", [.char("d")]),
    ("scope pending (di)", [.char("d"), .char("i")]),
    // change transitions to Insert on completion, so separately pin that cancelling does not trigger the transition.
    ("operator pending (c)", [.char("c")]),
    ("scope pending (ci)", [.char("c"), .char("i")]),
    ("typing an operator count (d3)", [.char("d"), .char("3")]),
    ("linewise g pending (dg)", [.char("d"), .char("g")]),
    ("all slots in use (2d3)", [.char("2"), .char("d"), .char("3")]),
]

let escCancellationFixtures: [KeySequenceFixture] = pendingDepths.map { depth in
    KeySequenceFixture(
        "\(depth.label) Esc → discard all, Normal kept — the following w is a single motion",
        startMode: .normal,
        steps: depth.keys.map { step($0, .swallow) } + [
            step(.escape, .swallow),
            step(.char("w"), .replace([.move(.wordForward)])),
        ],
        finalMode: .normal
    )
}

@Test(arguments: escCancellationFixtures)
func escCancellations(_ fixture: KeySequenceFixture) {
    expectFixture(fixture)
}

// A Normal Esc with nothing pending has nothing to cancel — it passes through to the app so repeated Esc
// gives "enter Normal → deliver a cancel to the app". Staying in Normal is the key signal
// (the escape combo's passthrough pairs with a transition to Insert).
let escPassthroughFixtures: [KeySequenceFixture] = [
    KeySequenceFixture(
        "Esc in the empty state → pass through, Normal kept",
        startMode: .normal,
        steps: [step(.escape, .passthrough)],
        finalMode: .normal
    ),
    KeySequenceFixture(
        "consecutive Esc after a cancelling (swallowed) Esc → passes through from the second on — the repeated-Esc scenario",
        startMode: .normal,
        steps: [
            step(.char("d"), .swallow),
            step(.escape, .swallow),
            step(.escape, .passthrough),
        ],
        finalMode: .normal
    ),
    KeySequenceFixture(
        "Ctrl+[ in the empty state → passes through like Esc, Normal kept (via normalization)",
        startMode: .normal,
        steps: [step(Key.char("[", [.control]), .passthrough)],
        finalMode: .normal
    ),
]

@Test(arguments: escPassthroughFixtures)
func escPassthroughs(_ fixture: KeySequenceFixture) {
    expectFixture(fixture)
}

let comboCancellationFixtures: [KeySequenceFixture] = pendingDepths.map { depth in
    KeySequenceFixture(
        "\(depth.label) Cmd+Space → discard all, pass through and escape to Insert",
        startMode: .normal,
        configuration: escapeOnCmdOpt,
        steps: depth.keys.map { step($0, .swallow) } + [
            step(cmdSpace, .passthrough)
        ],
        finalMode: .insert
    )
}

@Test(arguments: comboCancellationFixtures)
func comboCancellations(_ fixture: KeySequenceFixture) {
    expectFixture(fixture)
}

// With the escape option off (the default), the non-escape combo rule applies — pending is discarded
// as invalid but the mode is kept. A complementary pin to the cancellation matrix.
let comboCancellationOffFixtures: [KeySequenceFixture] = [
    KeySequenceFixture(
        "escape option off: Cmd+Space after d is an invalid no-op — Normal kept, the following w is a single motion",
        startMode: .normal,
        steps: [
            step(.char("d"), .swallow),
            step(cmdSpace, .swallow),
            step(.char("w"), .replace([.move(.wordForward)])),
        ],
        finalMode: .normal
    ),
    // Ctrl+t is an unmapped combo — the behavior of mapped ones such as Ctrl+d is pinned by CtrlComboFixtures.
    KeySequenceFixture(
        "escape option off: a non-escape combo (Ctrl+t) during a count passes through and the count is discarded",
        startMode: .normal,
        steps: [
            step(.char("3"), .swallow),
            step(.char("t", [.control]), .passthrough),
            step(.char("w"), .replace([.move(.wordForward)])),
        ],
        finalMode: .normal
    ),
]

@Test(arguments: comboCancellationOffFixtures)
func comboCancellationsOff(_ fixture: KeySequenceFixture) {
    expectFixture(fixture)
}
