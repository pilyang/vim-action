import Testing

@testable import VimEngine

/// Fixtures for the Normal mode "modifier escape" option.
///
/// When an unmapped combo containing a modifier in `Configuration.normalModeEscapeModifiers` arrives
/// in Normal mode, it gets `.passthrough` + a return to Insert. This option keeps text typed right after
/// a cmd/opt shortcut (Spotlight, Raycast, etc.) from being blocked by Normal mode.
/// For modifiers not in the set, or with the option off (empty set), the existing rule holds (pass through + Normal kept).

/// Settings with cmd/opt turned on as escape modifiers.
private let escapeOnCmdOpt = VimEngine.Configuration(normalModeEscapeModifiers: [.command, .option])

let escapeModifierFixtures: [KeySequenceFixture] = [
    // on (cmd, opt) × Cmd combo → escape to Insert
    KeySequenceFixture(
        "Cmd+Space in Normal with the escape option (cmd/opt) on → passes through and escapes to Insert",
        startMode: .normal,
        configuration: escapeOnCmdOpt,
        steps: [step(.init(.space, [.command]), .passthrough)],
        finalMode: .insert
    ),
    // on (cmd, opt) × Opt combo (character key) → escape to Insert
    KeySequenceFixture(
        "Opt+e in Normal with the escape option on → passes through and escapes to Insert",
        startMode: .normal,
        configuration: escapeOnCmdOpt,
        steps: [step(.char("e", [.option]), .passthrough)],
        finalMode: .insert
    ),
    // on (cmd, opt) × Ctrl combo → not in the set, so passes through as before + Normal kept
    // (Ctrl+t is an unmapped combo — the behavior of mapped ones such as Ctrl+d is pinned by CtrlComboFixtures)
    KeySequenceFixture(
        "Ctrl+t, not in the escape option, passes through but Normal is kept",
        startMode: .normal,
        configuration: escapeOnCmdOpt,
        steps: [step(.char("t", [.control]), .passthrough)],
        finalMode: .normal
    ),
    // off (default empty set) × Cmd combo → regression pin for the existing behavior
    KeySequenceFixture(
        "with the default settings (escape option off), Cmd+Space passes through but Normal is kept",
        startMode: .normal,
        steps: [step(.init(.space, [.command]), .passthrough)],
        finalMode: .normal
    ),
    // pending edge, on: g (swallow) → Cmd+Space (passthrough) → finally Insert
    KeySequenceFixture(
        "Cmd+Space after g in Normal with the escape option on → discards pending, passes through and escapes to Insert",
        startMode: .normal,
        configuration: escapeOnCmdOpt,
        steps: [
            step(.char("g"), .swallow),
            step(.init(.space, [.command]), .passthrough),
        ],
        finalMode: .insert
    ),
    // pending edge, off: g (swallow) → Cmd+Space (swallow) → finally Normal (existing behavior pin)
    KeySequenceFixture(
        "with the default settings (escape option off), Cmd+Space after g is swallowed as an invalid continuation and Normal is kept",
        startMode: .normal,
        steps: [
            step(.char("g"), .swallow),
            step(.init(.space, [.command]), .swallow),
        ],
        finalMode: .normal
    ),
    // Insert mode is unchanged — an escape combo passes through as is, mode kept
    KeySequenceFixture(
        "even with the escape option on, Cmd+Space in Insert passes through as is, mode unchanged",
        startMode: .insert,
        configuration: escapeOnCmdOpt,
        steps: [step(.init(.space, [.command]), .passthrough)],
        finalMode: .insert
    ),
    // An Esc with modifiers takes the escapeCombo check, not the "Esc cancel" branch (exact match).
    // If Esc were implemented as a base match, this case would flip to swallow + Normal and be caught here.
    KeySequenceFixture(
        "Cmd+Esc after g in Normal with the escape option on → passes through as an escape combo, not an Esc cancel, into Insert",
        startMode: .normal,
        configuration: escapeOnCmdOpt,
        steps: [
            step(.char("g"), .swallow),
            step(.init(.escape, [.command]), .passthrough),
        ],
        finalMode: .insert
    ),
    // Checks the purpose of escaping itself — after returning to Insert, the following character key passes through as typing
    KeySequenceFixture(
        "after returning to Insert via the escape option, the following character key (a) passes through as typing",
        startMode: .normal,
        configuration: escapeOnCmdOpt,
        steps: [
            step(.init(.space, [.command]), .passthrough),
            step(.char("a"), .passthrough),
        ],
        finalMode: .insert
    ),
]

@Test(arguments: escapeModifierFixtures)
func escapeModifiers(_ fixture: KeySequenceFixture) {
    expectFixture(fixture)
}
