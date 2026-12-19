import Testing

@testable import VimEngine

/// Visual mode fixtures — selection extension by motions (+ count), the selection actions `y d x c`,
/// interaction with Normal pending (3v/dv), and cancel/unmapped edges.
///
/// Output contract: motions emit repeated `extendSelection` (the same count rule as `.move`);
/// line rounding in a linewise session is the adapter's job, so motion output is the same in char and line modes.
/// (decisions: 20260723_visual-output-contract.md)

/// Settings with cmd/opt turned on as escape modifiers (same as EscapeModifierFixtures).
private let escapeOnCmdOpt = VimEngine.Configuration(normalModeEscapeModifiers: [.command, .option])

let visualFixtures: [KeySequenceFixture] = [
    // Motion → selection extension
    KeySequenceFixture(
        "w in Visual-char → extends the selection to the next word",
        startMode: .visualChar,
        steps: [step(.char("w"), .replace([.extendSelection(.wordForward)]))],
        finalMode: .visualChar
    ),
    KeySequenceFixture(
        "j in Visual-line → motion output is the same as char (line rounding is the adapter's job)",
        startMode: .visualLine,
        steps: [step(.char("j"), .replace([.extendSelection(.lineDown)]))],
        finalMode: .visualLine
    ),
    KeySequenceFixture(
        "$ in Visual-char → extends to the line end",
        startMode: .visualChar,
        steps: [step(.char("$"), .replace([.extendSelection(.lineEnd)]))],
        finalMode: .visualChar
    ),
    KeySequenceFixture(
        "G in Visual-char → extends to the document end",
        startMode: .visualChar,
        steps: [step(.char("G"), .replace([.extendSelection(.documentEnd)]))],
        finalMode: .visualChar
    ),
    KeySequenceFixture(
        "gg in Visual-char → extends to the document start (g prefix completion)",
        startMode: .visualChar,
        steps: [
            step(.char("g"), .swallow),
            step(.char("g"), .replace([.extendSelection(.documentStart)])),
        ],
        finalMode: .visualChar
    ),

    // Count — the same repeated-output rule as `.move`
    KeySequenceFixture(
        "3j in Visual-char → extension repeated 3 times",
        startMode: .visualChar,
        steps: [
            step(.char("3"), .swallow),
            step(.char("j"), .replace(Array(repeating: VimAction.extendSelection(.lineDown), count: 3))),
        ],
        finalMode: .visualChar
    ),
    KeySequenceFixture(
        "12l in Visual-char → two-digit count accumulated, then extended 12 times",
        startMode: .visualChar,
        steps: [
            step(.char("1"), .swallow),
            step(.char("2"), .swallow),
            step(.char("l"), .replace(Array(repeating: VimAction.extendSelection(.charRight), count: 12))),
        ],
        finalMode: .visualChar
    ),
    KeySequenceFixture(
        "0 in Visual-char is the lineStart motion when the count slot is empty (the 0 rule)",
        startMode: .visualChar,
        steps: [step(.char("0"), .replace([.extendSelection(.lineStart)]))],
        finalMode: .visualChar
    ),
    KeySequenceFixture(
        "10j in Visual-char → 0 accumulates as a place value (the 0 rule)",
        startMode: .visualChar,
        steps: [
            step(.char("1"), .swallow),
            step(.char("0"), .swallow),
            step(.char("j"), .replace(Array(repeating: VimAction.extendSelection(.lineDown), count: 10))),
        ],
        finalMode: .visualChar
    ),
    KeySequenceFixture(
        "3gg in Visual-char → count dropped, a single extension (same principle as Normal gg)",
        startMode: .visualChar,
        steps: [
            step(.char("3"), .swallow),
            step(.char("g"), .swallow),
            step(.char("g"), .replace([.extendSelection(.documentStart)])),
        ],
        finalMode: .visualChar
    ),
    KeySequenceFixture(
        "3G in Visual-char → repeated output accepted (the same deferral as Normal motion 3G)",
        startMode: .visualChar,
        steps: [
            step(.char("3"), .swallow),
            step(.char("G"), .replace(Array(repeating: VimAction.extendSelection(.documentEnd), count: 3))),
        ],
        finalMode: .visualChar
    ),

    // Selection actions y d x c
    KeySequenceFixture(
        "y in Visual-char → copy the selection + collapse, then return to Normal (only y carries clearSelection)",
        startMode: .visualChar,
        steps: [step(.char("y"), .replace([.edit(.yank, .selection), .clearSelection]))],
        finalMode: .normal
    ),
    KeySequenceFixture(
        "d in Visual-char → delete the selection, then return to Normal",
        startMode: .visualChar,
        steps: [step(.char("d"), .replace([.edit(.delete, .selection)]))],
        finalMode: .normal
    ),
    KeySequenceFixture(
        "x in Visual-char → same output as d (x ≡ d)",
        startMode: .visualChar,
        steps: [step(.char("x"), .replace([.edit(.delete, .selection)]))],
        finalMode: .normal
    ),
    KeySequenceFixture(
        "c in Visual-char → delete the selection and enter Insert",
        startMode: .visualChar,
        steps: [step(.char("c"), .replace([.edit(.change, .selection)]))],
        finalMode: .insert
    ),
    KeySequenceFixture(
        "d in Visual-line → output is the same .selection as char (the line range is adapter selection state)",
        startMode: .visualLine,
        steps: [step(.char("d"), .replace([.edit(.delete, .selection)]))],
        finalMode: .normal
    ),
    KeySequenceFixture(
        "s in Visual-char → same output as c (s ≡ c)",
        startMode: .visualChar,
        steps: [step(.char("s"), .replace([.edit(.change, .selection)]))],
        finalMode: .insert
    ),
    // In Vim, S changes the lines covered by the selection linewise — a visualLine session is
    // already linewise, so the same output as c is correct, and a charwise session first explicitly
    // emits the line expansion, giving the same action sequence as V then c.
    KeySequenceFixture(
        "S in Visual-line → same output as c (linewise change)",
        startMode: .visualLine,
        steps: [step(.char("S"), .replace([.edit(.change, .selection)]))],
        finalMode: .insert
    ),
    KeySequenceFixture(
        "S in Visual-char → line expansion + line change combined (same action sequence as V then c)",
        startMode: .visualChar,
        steps: [
            step(
                .char("S"),
                .replace([.switchSelectionWise(linewise: true), .edit(.change, .selection)])
            )
        ],
        finalMode: .insert
    ),
    KeySequenceFixture(
        "V then S → select lines, then change them (the workaround path from charwise)",
        startMode: .normal,
        steps: [
            step(.char("V"), .replace([.beginSelection(linewise: true)])),
            step(.char("S"), .replace([.edit(.change, .selection)])),
        ],
        finalMode: .insert
    ),
    KeySequenceFixture(
        "entry to completion: v → extend with w → copy with y → Normal",
        startMode: .normal,
        steps: [
            step(.char("v"), .replace([.beginSelection(linewise: false)])),
            step(.char("w"), .replace([.extendSelection(.wordForward)])),
            step(.char("y"), .replace([.edit(.yank, .selection), .clearSelection])),
        ],
        finalMode: .normal
    ),
    KeySequenceFixture(
        "count + operator (3d) in Visual → count dropped and executed (same as Vim)",
        startMode: .visualChar,
        steps: [
            step(.char("3"), .swallow),
            step(.char("d"), .replace([.edit(.delete, .selection)])),
        ],
        finalMode: .normal
    ),
    KeySequenceFixture(
        "count + c in Visual → count dropped, delete the selection and enter Insert",
        startMode: .visualChar,
        steps: [
            step(.char("3"), .swallow),
            step(.char("c"), .replace([.edit(.change, .selection)])),
        ],
        finalMode: .insert
    ),

    // Interaction with Normal pending (decisions: 20260902_count-policy-expressibility.md)
    KeySequenceFixture(
        "3v in Normal → count dropped, enter Visual (same principle as 3i)",
        startMode: .normal,
        steps: [
            step(.char("3"), .swallow),
            step(.char("v"), .replace([.beginSelection(linewise: false)])),
        ],
        finalMode: .visualChar
    ),
    KeySequenceFixture(
        "dv in Normal → invalid no-op, does not enter Visual (same as dq)",
        startMode: .normal,
        steps: [
            step(.char("d"), .swallow),
            step(.char("v"), .swallow),
        ],
        finalMode: .normal
    ),

    // Cancel and edges
    KeySequenceFixture(
        "Esc while accumulating a count in Visual → discard pending + clear the selection + Normal",
        startMode: .visualChar,
        steps: [
            step(.char("3"), .swallow),
            step(.escape, .replace([.clearSelection])),
        ],
        finalMode: .normal
    ),
    KeySequenceFixture(
        "an invalid key after the g prefix in Visual → a no-op discarding the prefix together with the key",
        startMode: .visualChar,
        steps: [
            step(.char("g"), .swallow),
            step(.char("q"), .swallow),
            // Check that no state is left over — the following motion works normally.
            step(.char("w"), .replace([.extendSelection(.wordForward)])),
        ],
        finalMode: .visualChar
    ),
    KeySequenceFixture(
        "escape combo in Visual → passes through and escapes to Insert (no clearSelection — the combo may act on the selection)",
        startMode: .visualChar,
        configuration: escapeOnCmdOpt,
        steps: [step(.init(.space, [.command]), .passthrough)],
        finalMode: .insert
    ),
    KeySequenceFixture(
        "a non-escape modifier combo in Visual passes through, mode kept (preserving system shortcuts)",
        startMode: .visualChar,
        steps: [step(.char("c", [.control]), .passthrough)],
        finalMode: .visualChar
    ),
    KeySequenceFixture(
        "an unmapped bare key in Visual is swallowed, mode kept",
        startMode: .visualChar,
        steps: [step(.char("q"), .swallow)],
        finalMode: .visualChar
    ),
    KeySequenceFixture(
        "i in Visual is unmapped — swallowed (v1 has no text object selection)",
        startMode: .visualChar,
        steps: [step(.char("i"), .swallow)],
        finalMode: .visualChar
    ),
]

@Test(arguments: visualFixtures)
func visual(_ fixture: KeySequenceFixture) {
    expectFixture(fixture)
}
