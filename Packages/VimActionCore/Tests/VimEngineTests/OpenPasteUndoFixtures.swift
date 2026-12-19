import Testing

@testable import VimEngine

/// Fixtures for Normal mode `o`/`O` (open a new line and enter Insert), `p`/`P` (paste) and `u` (delegated to native undo).
///
/// Output contract: the three keys have different count policies — `3o` ignores it (cannot be expressed, the 3i principle),
/// `3p` is the count of a single action (one edit unit, the 3x rule), `3u` is repeated output (the `.move` rule).
/// (decisions: 20260902_count-policy-expressibility.md)

let openPasteUndoFixtures: [KeySequenceFixture] = [
    // Basic behavior
    KeySequenceFixture(
        "o → open a new line below and enter Insert",
        startMode: .normal,
        steps: [step(.char("o"), .replace([.openLine(above: false)]))],
        finalMode: .insert
    ),
    KeySequenceFixture(
        "O → open a new line above and enter Insert",
        startMode: .normal,
        steps: [step(.char("O"), .replace([.openLine(above: true)]))],
        finalMode: .insert
    ),
    KeySequenceFixture(
        "p → paste after the cursor",
        startMode: .normal,
        steps: [step(.char("p"), .replace([.paste(before: false, count: 1)]))],
        finalMode: .normal
    ),
    KeySequenceFixture(
        "P → paste before the cursor",
        startMode: .normal,
        steps: [step(.char("P"), .replace([.paste(before: true, count: 1)]))],
        finalMode: .normal
    ),
    KeySequenceFixture(
        "u → delegate to native undo once",
        startMode: .normal,
        steps: [step(.char("u"), .replace([.undo]))],
        finalMode: .normal
    ),

    // The three count policies — a different rule per key, pinned side by side
    KeySequenceFixture(
        "3o → count ignored, same output as o (the 3i principle)",
        startMode: .normal,
        steps: [
            step(.char("3"), .swallow),
            step(.char("o"), .replace([.openLine(above: false)])),
        ],
        finalMode: .insert
    ),
    KeySequenceFixture(
        "3O → the uppercase ignores the count the same way (a separate case, so the symmetry is pinned by a fixture)",
        startMode: .normal,
        steps: [
            step(.char("3"), .swallow),
            step(.char("O"), .replace([.openLine(above: true)])),
        ],
        finalMode: .insert
    ),
    KeySequenceFixture(
        "3p → count 3 on a single action (one edit unit, the 3x rule)",
        startMode: .normal,
        steps: [
            step(.char("3"), .swallow),
            step(.char("p"), .replace([.paste(before: false, count: 3)])),
        ],
        finalMode: .normal
    ),
    KeySequenceFixture(
        "3P → the uppercase likewise gets count 3 (a separate case, so the symmetry is pinned by a fixture)",
        startMode: .normal,
        steps: [
            step(.char("3"), .swallow),
            step(.char("P"), .replace([.paste(before: true, count: 3)])),
        ],
        finalMode: .normal
    ),
    KeySequenceFixture(
        "12p → two-digit count accumulated, count 12",
        startMode: .normal,
        steps: [
            step(.char("1"), .swallow),
            step(.char("2"), .swallow),
            step(.char("p"), .replace([.paste(before: false, count: 12)])),
        ],
        finalMode: .normal
    ),
    KeySequenceFixture(
        "3u → undo repeated output ×3 (the .move rule)",
        startMode: .normal,
        steps: [
            step(.char("3"), .swallow),
            step(.char("u"), .replace([.undo, .undo, .undo])),
        ],
        finalMode: .normal
    ),

    // Invalid while an operator is pending — handled by the existing opMotions whitelist, only pinned here
    KeySequenceFixture(
        "do → invalid no-op, nothing left over (the following motion is normal)",
        startMode: .normal,
        steps: [
            step(.char("d"), .swallow),
            step(.char("o"), .swallow),
            step(.char("j"), .replace([.move(.lineDown)])),
        ],
        finalMode: .normal
    ),
    KeySequenceFixture(
        "dp → invalid no-op, nothing left over",
        startMode: .normal,
        steps: [
            step(.char("d"), .swallow),
            step(.char("p"), .swallow),
            step(.char("j"), .replace([.move(.lineDown)])),
        ],
        finalMode: .normal
    ),
    KeySequenceFixture(
        "du → invalid no-op, nothing left over",
        startMode: .normal,
        steps: [
            step(.char("d"), .swallow),
            step(.char("u"), .swallow),
            step(.char("j"), .replace([.move(.lineDown)])),
        ],
        finalMode: .normal
    ),

    // Unmapped swallow in Visual — outside the PRD v1 Visual vocabulary (o = anchor swap, p = replace selection,
    // u = lowercase are deferred as out of scope); bare keys with no mapping are swallowed
    KeySequenceFixture(
        "o in Visual is unmapped — swallowed, mode kept",
        startMode: .visualChar,
        steps: [step(.char("o"), .swallow)],
        finalMode: .visualChar
    ),
    KeySequenceFixture(
        "O in Visual is unmapped — swallowed, mode kept",
        startMode: .visualChar,
        steps: [step(.char("O"), .swallow)],
        finalMode: .visualChar
    ),
    KeySequenceFixture(
        "p in Visual is unmapped — swallowed, mode kept",
        startMode: .visualChar,
        steps: [step(.char("p"), .swallow)],
        finalMode: .visualChar
    ),
    KeySequenceFixture(
        "P in Visual is unmapped — swallowed, mode kept",
        startMode: .visualChar,
        steps: [step(.char("P"), .swallow)],
        finalMode: .visualChar
    ),
    KeySequenceFixture(
        "u in Visual is unmapped — swallowed, mode kept",
        startMode: .visualChar,
        steps: [step(.char("u"), .swallow)],
        finalMode: .visualChar
    ),

    // Esc cancel interaction — Esc while accumulating a count discards pending
    KeySequenceFixture(
        "Esc while accumulating a count, then p → single output with count 1",
        startMode: .normal,
        steps: [
            step(.char("3"), .swallow),
            step(.escape, .swallow),
            step(.char("p"), .replace([.paste(before: false, count: 1)])),
        ],
        finalMode: .normal
    ),
    KeySequenceFixture(
        "Esc while accumulating a count, then u → single output",
        startMode: .normal,
        steps: [
            step(.char("3"), .swallow),
            step(.escape, .swallow),
            step(.char("u"), .replace([.undo])),
        ],
        finalMode: .normal
    ),
]

@Test(arguments: openPasteUndoFixtures)
func openPasteUndo(_ fixture: KeySequenceFixture) {
    expectFixture(fixture)
}
