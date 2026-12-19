import Testing

@testable import VimEngine

/// Normal mode Ctrl combo fixtures — `Ctrl-d`/`Ctrl-u` (half) and `Ctrl-f`/`Ctrl-b` (full)
/// scroll, `Ctrl-r` (delegated to native redo), `Ctrl-[` (a full alias of Esc).
///
/// Output contract: the count for scroll and redo is repeated output (the 3u rule), and mapped Ctrl combos
/// take precedence over the escape modifier check (a Normal-only exception — Visual has no mapping, so
/// escape wins there). Ctrl-[ is normalized to Esc at the engine entry and behaves exactly like Esc
/// in all three modes.
/// (decisions: 20260813_normal-cancel-escape-modifier-policy.md,
/// 20260902_count-policy-expressibility.md)

private let escapeOnCtrl = VimEngine.Configuration(normalModeEscapeModifiers: [.control])
private let escapeOnCmdOpt = VimEngine.Configuration(normalModeEscapeModifiers: [.command, .option])

private let ctrlD = Key.char("d", [.control])
private let ctrlU = Key.char("u", [.control])
private let ctrlF = Key.char("f", [.control])
private let ctrlB = Key.char("b", [.control])
private let ctrlR = Key.char("r", [.control])
private let ctrlT = Key.char("t", [.control])
private let ctrlBracket = Key.char("[", [.control])

private let halfDown = VimAction.scroll(.halfPage, forward: true)
private let halfUp = VimAction.scroll(.halfPage, forward: false)
private let fullDown = VimAction.scroll(.fullPage, forward: true)
private let fullUp = VimAction.scroll(.fullPage, forward: false)

let ctrlComboFixtures: [KeySequenceFixture] = [
    // Basic behavior
    KeySequenceFixture(
        "Ctrl+d → scroll down a half page",
        startMode: .normal,
        steps: [step(ctrlD, .replace([halfDown]))],
        finalMode: .normal
    ),
    KeySequenceFixture(
        "Ctrl+u → scroll up a half page",
        startMode: .normal,
        steps: [step(ctrlU, .replace([halfUp]))],
        finalMode: .normal
    ),
    KeySequenceFixture(
        "Ctrl+f → scroll down a full page",
        startMode: .normal,
        steps: [step(ctrlF, .replace([fullDown]))],
        finalMode: .normal
    ),
    KeySequenceFixture(
        "Ctrl+b → scroll up a full page",
        startMode: .normal,
        steps: [step(ctrlB, .replace([fullUp]))],
        finalMode: .normal
    ),
    KeySequenceFixture(
        "Ctrl+r → delegate to native redo once",
        startMode: .normal,
        steps: [step(ctrlR, .replace([.redo]))],
        finalMode: .normal
    ),

    // Count — repeated output (the 3u rule)
    KeySequenceFixture(
        "3 Ctrl+d → scroll repeated output ×3",
        startMode: .normal,
        steps: [
            step(.char("3"), .swallow),
            step(ctrlD, .replace([halfDown, halfDown, halfDown])),
        ],
        finalMode: .normal
    ),
    KeySequenceFixture(
        "12 Ctrl+u → two-digit count accumulated, then repeated output ×12",
        startMode: .normal,
        steps: [
            step(.char("1"), .swallow),
            step(.char("2"), .swallow),
            step(ctrlU, .replace(Array(repeating: halfUp, count: 12))),
        ],
        finalMode: .normal
    ),
    KeySequenceFixture(
        "3 Ctrl+r → redo repeated output ×3 (symmetric with 3u)",
        startMode: .normal,
        steps: [
            step(.char("3"), .swallow),
            step(ctrlR, .replace([.redo, .redo, .redo])),
        ],
        finalMode: .normal
    ),
    // Scroll-only cap of 33 — it is the only repeated output where one action amplifies into dozens of keystrokes,
    // so maxCount (1,000) alone effectively bypasses the cap on the worst-case runaway total (999 Ctrl-f ≈ 30k strokes).
    KeySequenceFixture(
        "999 Ctrl+f → scroll repetition clamped to 33",
        startMode: .normal,
        steps: [
            step(.char("9"), .swallow),
            step(.char("9"), .swallow),
            step(.char("9"), .swallow),
            step(ctrlF, .replace(Array(repeating: fullDown, count: 33))),
        ],
        finalMode: .normal
    ),
    KeySequenceFixture(
        "999 Ctrl+r → redo is not subject to the scroll cap (only maxCount applies)",
        startMode: .normal,
        steps: [
            step(.char("9"), .swallow),
            step(.char("9"), .swallow),
            step(.char("9"), .swallow),
            step(ctrlR, .replace(Array(repeating: VimAction.redo, count: 999))),
        ],
        finalMode: .normal
    ),
    KeySequenceFixture(
        "Esc while accumulating a count, then Ctrl+d → count discarded, single output",
        startMode: .normal,
        steps: [
            step(.char("3"), .swallow),
            step(.escape, .swallow),
            step(ctrlD, .replace([halfDown])),
        ],
        finalMode: .normal
    ),

    // Invalid while an operator or prefix is pending — outside the whitelist (precedent: do/du), nothing left over
    KeySequenceFixture(
        "d Ctrl+d → invalid no-op, nothing left over (the following motion is normal)",
        startMode: .normal,
        steps: [
            step(.char("d"), .swallow),
            step(ctrlD, .swallow),
            step(.char("j"), .replace([.move(.lineDown)])),
        ],
        finalMode: .normal
    ),
    KeySequenceFixture(
        "d Ctrl+r → invalid no-op, nothing left over",
        startMode: .normal,
        steps: [
            step(.char("d"), .swallow),
            step(ctrlR, .swallow),
            step(.char("j"), .replace([.move(.lineDown)])),
        ],
        finalMode: .normal
    ),
    KeySequenceFixture(
        "g Ctrl+d → invalid no-op while the prefix is pending, nothing left over",
        startMode: .normal,
        steps: [
            step(.char("g"), .swallow),
            step(ctrlD, .swallow),
            step(.char("j"), .replace([.move(.lineDown)])),
        ],
        finalMode: .normal
    ),
    KeySequenceFixture(
        "di Ctrl+d → invalid no-op while the scope is pending, nothing left over",
        startMode: .normal,
        steps: [
            step(.char("d"), .swallow),
            step(.char("i"), .swallow),
            step(ctrlD, .swallow),
            step(.char("j"), .replace([.move(.lineDown)])),
        ],
        finalMode: .normal
    ),

    // With Ctrl set as an escape modifier — mapped combos are excluded from the escape check (a per-key exception)
    KeySequenceFixture(
        "even with the escape option (ctrl) on, a mapped Ctrl+d scrolls — the mapping beats escape",
        startMode: .normal,
        configuration: escapeOnCtrl,
        steps: [step(ctrlD, .replace([halfDown]))],
        finalMode: .normal
    ),
    KeySequenceFixture(
        "with the escape option (ctrl), an unmapped Ctrl+t passes through and escapes to Insert — escape still works",
        startMode: .normal,
        configuration: escapeOnCtrl,
        steps: [step(ctrlT, .passthrough)],
        finalMode: .insert
    ),
    KeySequenceFixture(
        "with the escape option (ctrl), Ctrl+d after d → an invalid no-op, not an escape (the exception is per key)",
        startMode: .normal,
        configuration: escapeOnCtrl,
        steps: [
            step(.char("d"), .swallow),
            step(ctrlD, .swallow),
            step(.char("j"), .replace([.move(.lineDown)])),
        ],
        finalMode: .normal
    ),
    KeySequenceFixture(
        "with the escape option (cmd/opt), Ctrl+d is not in the set, so it scrolls as usual",
        startMode: .normal,
        configuration: escapeOnCmdOpt,
        steps: [step(ctrlD, .replace([halfDown]))],
        finalMode: .normal
    ),

    // Ctrl-[ — normalized at the entry, a full alias of Esc in all three modes
    KeySequenceFixture(
        "Ctrl+[ in Insert → swallowed like Esc, enter Normal",
        startMode: .insert,
        steps: [step(ctrlBracket, .swallow)],
        finalMode: .normal
    ),
    KeySequenceFixture(
        "Ctrl+[ after d in Normal → Esc cancel — pending discarded, the following w is a single motion",
        startMode: .normal,
        steps: [
            step(.char("d"), .swallow),
            step(ctrlBracket, .swallow),
            step(.char("w"), .replace([.move(.wordForward)])),
        ],
        finalMode: .normal
    ),
    KeySequenceFixture(
        "Ctrl+[ in Visual → clears the selection like Esc and returns to Normal",
        startMode: .visualChar,
        steps: [step(ctrlBracket, .replace([.clearSelection]))],
        finalMode: .normal
    ),
    // Now that an Esc in the empty state is passthrough, the output alone cannot tell it apart from an escape combo —
    // the distinguishing signal is finalMode: if normalization precedes the escape check, it takes the Esc path and
    // Normal is kept; if it leaks into the escape combo, it transitions to Insert.
    KeySequenceFixture(
        "even with the escape option (ctrl) on, Ctrl+[ is Esc — Normal kept is proof that normalization comes first",
        startMode: .normal,
        configuration: escapeOnCtrl,
        steps: [step(ctrlBracket, .passthrough)],
        finalMode: .normal
    ),

    // Kept out of Visual scope — scroll and redo are Normal-only; Visual passes unmapped combos through
    KeySequenceFixture(
        "Ctrl+d in Visual is an unmapped combo — passes through, mode kept",
        startMode: .visualChar,
        steps: [step(ctrlD, .passthrough)],
        finalMode: .visualChar
    ),
    KeySequenceFixture(
        "Ctrl+r in Visual is an unmapped combo — passes through, mode kept",
        startMode: .visualChar,
        steps: [step(ctrlR, .passthrough)],
        finalMode: .visualChar
    ),
    KeySequenceFixture(
        "in Visual with the escape option (ctrl), Ctrl+d escapes — the mapping exception is scoped to Normal",
        startMode: .visualChar,
        configuration: escapeOnCtrl,
        steps: [step(ctrlD, .passthrough)],
        finalMode: .insert
    ),
]

@Test(arguments: ctrlComboFixtures)
func ctrlCombos(_ fixture: KeySequenceFixture) {
    expectFixture(fixture)
}
