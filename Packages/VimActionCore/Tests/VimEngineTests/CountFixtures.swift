import Testing

@testable import VimEngine

/// Leading count (`3w`) fixtures.
///
/// Rule: digits 1–9 always start or extend count accumulation; `0` is a motion (lineStart) when
/// the count slot is empty and a place value while accumulating (`1` → `0` = 10).
/// A motion with a count is emitted as repeated `.move` — no count slot is added to `.move`,
/// so every existing single-motion fixture still passes as count 1.

let countMotionFixtures: [KeySequenceFixture] = [
    KeySequenceFixture(
        "3w → wordForward repeated ×3",
        startMode: .normal,
        steps: [
            step(.char("3"), .swallow),
            step(.char("w"), .replace([.move(.wordForward), .move(.wordForward), .move(.wordForward)])),
        ],
        finalMode: .normal
    ),
    KeySequenceFixture(
        "10j → 0 attaches as a place value, lineDown ×10",
        startMode: .normal,
        steps: [
            step(.char("1"), .swallow),
            step(.char("0"), .swallow),
            step(.char("j"), .replace(Array(repeating: VimAction.move(.lineDown), count: 10))),
        ],
        finalMode: .normal
    ),
    // The count of an absolute-target motion differs from Vim's meaning (3G = line 3), but it is an idempotent
    // repetition, accepted knowing it is harmless — a line-target count is a later extension. This pin
    // fixes the contract "currently repeated output".
    KeySequenceFixture(
        "3G → documentEnd repeated ×3 accepted (absolute motion pin)",
        startMode: .normal,
        steps: [
            step(.char("3"), .swallow),
            step(.char("G"), .replace([.move(.documentEnd), .move(.documentEnd), .move(.documentEnd)])),
        ],
        finalMode: .normal
    ),
    // Same principle as ignoring the count of mode-change keys — the count is dropped when the g prefix completes.
    KeySequenceFixture(
        "3gg → count ignored, single documentStart output",
        startMode: .normal,
        steps: [
            step(.char("3"), .swallow),
            step(.char("g"), .swallow),
            step(.char("g"), .replace([.move(.documentStart)])),
        ],
        finalMode: .normal
    ),
]

@Test(arguments: countMotionFixtures)
func countMotions(_ fixture: KeySequenceFixture) {
    expectFixture(fixture)
}

// Count accumulation clamps at 1,000 — further digits are ignored and the accumulated state is
// kept. Unbounded, it would risk an Int overflow trap (a crash in the system-wide hook) and a runaway
// repeated-output array (a tap callback timeout), and anything over 1,000 is outside everyday use.
let countClampFixtures: [KeySequenceFixture] = [
    KeySequenceFixture(
        "99999j → lineDown repeated, clamped to 1,000",
        startMode: .normal,
        steps: [
            step(.char("9"), .swallow),
            step(.char("9"), .swallow),
            step(.char("9"), .swallow),
            step(.char("9"), .swallow),
            step(.char("9"), .swallow),
            step(.char("j"), .replace(Array(repeating: VimAction.move(.lineDown), count: 1_000))),
        ],
        finalMode: .normal
    )
]

@Test(arguments: countClampFixtures)
func countClamp(_ fixture: KeySequenceFixture) {
    expectFixture(fixture)
}

let countEdgeFixtures: [KeySequenceFixture] = [
    KeySequenceFixture(
        "an invalid key (q) after a count is a no-op discarding both — the following j is a single motion",
        startMode: .normal,
        steps: [
            step(.char("3"), .swallow),
            step(.char("q"), .swallow),
            step(.char("j"), .replace([.move(.lineDown)])),
        ],
        finalMode: .normal
    ),
    KeySequenceFixture(
        "Esc while typing a count cancels the count — the following j is a single motion",
        startMode: .normal,
        steps: [
            step(.char("3"), .swallow),
            step(.escape, .swallow),
            step(.char("j"), .replace([.move(.lineDown)])),
        ],
        finalMode: .normal
    ),
    // Repeated insertion like 3i is out of scope — even with a leading count, i just enters Insert.
    KeySequenceFixture(
        "3i → count ignored, enter Insert",
        startMode: .normal,
        steps: [
            step(.char("3"), .swallow),
            step(.char("i"), .swallow),
        ],
        finalMode: .insert
    ),
    // A digit with a modifier is not a count either — it passes through as an unmapped combo.
    KeySequenceFixture(
        "Ctrl+3 is not a count — passes through as an unmapped combo",
        startMode: .normal,
        steps: [step(.char("3", [.control]), .passthrough)],
        finalMode: .normal
    ),
]

@Test(arguments: countEdgeFixtures)
func countEdges(_ fixture: KeySequenceFixture) {
    expectFixture(fixture)
}
