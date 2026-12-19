import Testing
@testable import VimEngine

/// Skeleton mode transition fixtures. Later movement key set fixtures are added in per-group files with the same pattern.
let modeTransitionFixtures: [KeySequenceFixture] = [
    KeySequenceFixture(
        "Esc in Insert → enter Normal, swallowed",
        steps: [step(.escape, .swallow)],
        finalMode: .normal
    ),
    KeySequenceFixture(
        "i in Normal → enter Insert, swallowed",
        startMode: .normal,
        steps: [step(.char("i"), .swallow)],
        finalMode: .insert
    ),
    KeySequenceFixture(
        "ordinary characters in Insert pass through, mode kept",
        steps: [step(.char("h"), .passthrough)],
        finalMode: .insert
    ),
    KeySequenceFixture(
        "unmapped keys in Normal are swallowed, Normal kept",
        startMode: .normal,
        steps: [step(.char("q"), .swallow)],
        finalMode: .normal
    ),
    KeySequenceFixture(
        "an Esc → i round trip returns to Insert",
        steps: [
            step(.escape, .swallow),
            step(.char("i"), .swallow),
        ],
        finalMode: .insert
    ),
    KeySequenceFixture(
        "a in Normal → move the cursor one to the right and enter Insert",
        startMode: .normal,
        steps: [step(.char("a"), .replace([.move(.charRightForAppend)]))],
        finalMode: .insert
    ),
    KeySequenceFixture(
        "I in Normal → move to the first non-blank of the line and enter Insert",
        startMode: .normal,
        steps: [step(.char("I"), .replace([.move(.lineFirstNonBlank)]))],
        finalMode: .insert
    ),
    KeySequenceFixture(
        "A in Normal → move to the line end (after the last character) and enter Insert",
        startMode: .normal,
        steps: [step(.char("A"), .replace([.move(.lineEndForAppend)]))],
        finalMode: .insert
    ),
    // Visual entry, exit and switch — entry emits beginSelection (always resets the anchor), a switch
    // emits switchSelectionWise (anchor kept), and exit emits clearSelection explicitly
    // (V's "select the current line immediately" and Esc's clearing of the on-screen selection are real behavior).
    KeySequenceFixture(
        "v in Normal → enter Visual-char, beginSelection(charwise)",
        startMode: .normal,
        steps: [step(.char("v"), .replace([.beginSelection(linewise: false)]))],
        finalMode: .visualChar
    ),
    KeySequenceFixture(
        "V in Normal → enter Visual-line, beginSelection(linewise)",
        startMode: .normal,
        steps: [step(.char("V"), .replace([.beginSelection(linewise: true)]))],
        finalMode: .visualLine
    ),
    KeySequenceFixture(
        "Esc in Visual-char → clears the selection and returns to Normal",
        startMode: .visualChar,
        steps: [step(.escape, .replace([.clearSelection]))],
        finalMode: .normal
    ),
    KeySequenceFixture(
        "Esc in Visual-line → clears the selection and returns to Normal",
        startMode: .visualLine,
        steps: [step(.escape, .replace([.clearSelection]))],
        finalMode: .normal
    ),
    KeySequenceFixture(
        "v again in Visual-char → clears the selection and returns to Normal",
        startMode: .visualChar,
        steps: [step(.char("v"), .replace([.clearSelection]))],
        finalMode: .normal
    ),
    KeySequenceFixture(
        "V again in Visual-line → clears the selection and returns to Normal",
        startMode: .visualLine,
        steps: [step(.char("V"), .replace([.clearSelection]))],
        finalMode: .normal
    ),
    KeySequenceFixture(
        "V in Visual-char → switch to line, switchSelectionWise (anchor kept, wise swapped)",
        startMode: .visualChar,
        steps: [step(.char("V"), .replace([.switchSelectionWise(linewise: true)]))],
        finalMode: .visualLine
    ),
    KeySequenceFixture(
        "v in Visual-line → switch to char, emits switchSelectionWise",
        startMode: .visualLine,
        steps: [step(.char("v"), .replace([.switchSelectionWise(linewise: false)]))],
        finalMode: .visualChar
    ),
    KeySequenceFixture(
        "v in Insert is an ordinary character — passes through, mode kept",
        steps: [step(.char("v"), .passthrough)],
        finalMode: .insert
    ),
]

@Test(arguments: modeTransitionFixtures)
func modeTransition(_ fixture: KeySequenceFixture) {
    expectFixture(fixture)
}
