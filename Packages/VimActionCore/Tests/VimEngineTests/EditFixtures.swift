import Testing

@testable import VimEngine

/// Edit command (`.edit` output) fixtures — `x`, `d` + motion, `dd`, text objects.

// `x` is not a dedicated case but a reuse of delete-over-motion —
// `.edit(.delete, .motion(.charRight, count:))`. Edges such as deleting the last character of a line
// are the adapter's job (same principle as the charRight/charRightForAppend split).
let deleteCharFixtures: [KeySequenceFixture] = [
    KeySequenceFixture(
        "x → delete over charRight ×1",
        startMode: .normal,
        steps: [step(.char("x"), .replace([.edit(.delete, .motion(.charRight, count: 1))]))],
        finalMode: .normal
    ),
    KeySequenceFixture(
        "3x → delete over charRight ×3 (one edit unit)",
        startMode: .normal,
        steps: [
            step(.char("3"), .swallow),
            step(.char("x"), .replace([.edit(.delete, .motion(.charRight, count: 3))])),
        ],
        finalMode: .normal
    ),
    // Normal is kept after the edit too — also checks that the following key works normally.
    KeySequenceFixture(
        "j after x is a single motion — the edit leaves no pending state",
        startMode: .normal,
        steps: [
            step(.char("x"), .replace([.edit(.delete, .motion(.charRight, count: 1))])),
            step(.char("j"), .replace([.move(.lineDown)])),
        ],
        finalMode: .normal
    ),
]

@Test(arguments: deleteCharFixtures)
func deleteChar(_ fixture: KeySequenceFixture) {
    expectFixture(fixture)
}

// `d` + motion — charwise motions after an operator are only the charwise-safe set (w e $ 0 h l b ^).
// j/k/G/gg are linewise ranges handled by a separate case (`LinewiseFixtures.swift`).
// All eight in the whitelist. A 0 after d is motion d0, since the count slot (opCount)
// is empty (the 0 rule).
let deleteMotionFixtures: [KeySequenceFixture] = [
    (Character("w"), Motion.wordForward),
    (Character("b"), Motion.wordBackward),
    (Character("e"), Motion.wordEndForward),
    (Character("h"), Motion.charLeft),
    (Character("l"), Motion.charRight),
    (Character("0"), Motion.lineStart),
    (Character("^"), Motion.lineFirstNonBlank),
    (Character("$"), Motion.lineEnd),
].map { key, motion in
    KeySequenceFixture(
        "d\(key) → delete over \(motion)",
        startMode: .normal,
        steps: [
            step(.char("d"), .swallow),
            step(.char(key), .replace([.edit(.delete, .motion(motion, count: 1))])),
        ],
        finalMode: .normal
    )
}

@Test(arguments: deleteMotionFixtures)
func deleteMotions(_ fixture: KeySequenceFixture) {
    expectFixture(fixture)
}

// `D`/`C`/`Y` are shorthands for d$/c$/y$ — same output, so no extra adapter rule.
// A count (3D/3C/3Y) has a Vim meaning (line end + the next N-1 lines) that cannot be expressed, so it is invalid
// (same criterion as d3G).
let lineEndShorthandFixtures: [KeySequenceFixture] = [
    KeySequenceFixture(
        "D → delete over lineEnd (same output as d$), Normal kept",
        startMode: .normal,
        steps: [step(.char("D"), .replace([.edit(.delete, .motion(.lineEnd, count: 1))]))],
        finalMode: .normal
    ),
    KeySequenceFixture(
        "C → change over lineEnd (same output as c$), transition to Insert",
        startMode: .normal,
        steps: [step(.char("C"), .replace([.edit(.change, .motion(.lineEnd, count: 1))]))],
        finalMode: .insert
    ),
    // For yank, complete does not change the mode, so Normal is kept (like D, unlike C).
    KeySequenceFixture(
        "Y → yank over lineEnd (same output as y$), Normal kept",
        startMode: .normal,
        steps: [step(.char("Y"), .replace([.edit(.yank, .motion(.lineEnd, count: 1))]))],
        finalMode: .normal
    ),
    KeySequenceFixture(
        "3D → invalid no-op (the absolute meaning cannot be expressed) — the following w is a single motion",
        startMode: .normal,
        steps: [
            step(.char("3"), .swallow),
            step(.char("D"), .swallow),
            step(.char("w"), .replace([.move(.wordForward)])),
        ],
        finalMode: .normal
    ),
    KeySequenceFixture(
        "3C → invalid no-op — no Insert entry, the following w is a single motion",
        startMode: .normal,
        steps: [
            step(.char("3"), .swallow),
            step(.char("C"), .swallow),
            step(.char("w"), .replace([.move(.wordForward)])),
        ],
        finalMode: .normal
    ),
    KeySequenceFixture(
        "3Y → invalid no-op (deferred rather than polluting the clipboard) — the following w is a single motion",
        startMode: .normal,
        steps: [
            step(.char("3"), .swallow),
            step(.char("Y"), .swallow),
            step(.char("w"), .replace([.move(.wordForward)])),
        ],
        finalMode: .normal
    ),
    // D while an operator is pending is outside the whitelist — dD does not leak into dd or d$.
    KeySequenceFixture(
        "dD → invalid no-op (D cannot follow an operator) — the following w is a single motion",
        startMode: .normal,
        steps: [
            step(.char("d"), .swallow),
            step(.char("D"), .swallow),
            step(.char("w"), .replace([.move(.wordForward)])),
        ],
        finalMode: .normal
    ),
    KeySequenceFixture(
        "dY → invalid no-op (Y cannot follow an operator) — the following w is a single motion",
        startMode: .normal,
        steps: [
            step(.char("d"), .swallow),
            step(.char("Y"), .swallow),
            step(.char("w"), .replace([.move(.wordForward)])),
        ],
        finalMode: .normal
    ),
]

@Test(arguments: lineEndShorthandFixtures)
func lineEndShorthands(_ fixture: KeySequenceFixture) {
    expectFixture(fixture)
}

// `s`/`S` are shorthands for `cl`/`cc` — same output, so no extra adapter rule.
// Unlike D/C/Y, a count is valid: 3s = c3l and 3S = 3cc express the Vim meaning exactly,
// leaving no room for misinterpretation.
let substituteFixtures: [KeySequenceFixture] = [
    KeySequenceFixture(
        "s → change over charRight (same output as cl), transition to Insert",
        startMode: .normal,
        steps: [step(.char("s"), .replace([.edit(.change, .motion(.charRight, count: 1))]))],
        finalMode: .insert
    ),
    KeySequenceFixture(
        "3s → charRight ×3 as one edit unit (the 3x rule), transition to Insert",
        startMode: .normal,
        steps: [
            step(.char("3"), .swallow),
            step(.char("s"), .replace([.edit(.change, .motion(.charRight, count: 3))])),
        ],
        finalMode: .insert
    ),
    KeySequenceFixture(
        "S → change over line (same output as cc), transition to Insert",
        startMode: .normal,
        steps: [step(.char("S"), .replace([.edit(.change, .line(count: 1))]))],
        finalMode: .insert
    ),
    KeySequenceFixture(
        "3S → change 3 lines (same output as 3cc), transition to Insert",
        startMode: .normal,
        steps: [
            step(.char("3"), .swallow),
            step(.char("S"), .replace([.edit(.change, .line(count: 3))])),
        ],
        finalMode: .insert
    ),
    // s/S while an operator is pending are outside the whitelist — ds does not leak into dl or dd.
    KeySequenceFixture(
        "ds → invalid no-op (s cannot follow an operator) — the following w is a single motion",
        startMode: .normal,
        steps: [
            step(.char("d"), .swallow),
            step(.char("s"), .swallow),
            step(.char("w"), .replace([.move(.wordForward)])),
        ],
        finalMode: .normal
    ),
    KeySequenceFixture(
        "dS → invalid no-op (S cannot follow an operator) — the following w is a single motion",
        startMode: .normal,
        steps: [
            step(.char("d"), .swallow),
            step(.char("S"), .swallow),
            step(.char("w"), .replace([.move(.wordForward)])),
        ],
        finalMode: .normal
    ),
]

@Test(arguments: substituteFixtures)
func substitutes(_ fixture: KeySequenceFixture) {
    expectFixture(fixture)
}

let deleteLineFixtures: [KeySequenceFixture] = [
    KeySequenceFixture(
        "dd → delete the current line",
        startMode: .normal,
        steps: [
            step(.char("d"), .swallow),
            step(.char("d"), .replace([.edit(.delete, .line(count: 1))])),
        ],
        finalMode: .normal
    ),
    KeySequenceFixture(
        "2dd → delete 2 lines (leading count)",
        startMode: .normal,
        steps: [
            step(.char("2"), .swallow),
            step(.char("d"), .swallow),
            step(.char("d"), .replace([.edit(.delete, .line(count: 2))])),
        ],
        finalMode: .normal
    ),
]

@Test(arguments: deleteLineFixtures)
func deleteLines(_ fixture: KeySequenceFixture) {
    expectFixture(fixture)
}

// The effective count is the product of the leading count and the count after the operator — 2d3w = 6 words.
let deleteCountFixtures: [KeySequenceFixture] = [
    KeySequenceFixture(
        "d3w → delete over wordForward ×3 (opCount)",
        startMode: .normal,
        steps: [
            step(.char("d"), .swallow),
            step(.char("3"), .swallow),
            step(.char("w"), .replace([.edit(.delete, .motion(.wordForward, count: 3))])),
        ],
        finalMode: .normal
    ),
    KeySequenceFixture(
        "2d3w → count product 6",
        startMode: .normal,
        steps: [
            step(.char("2"), .swallow),
            step(.char("d"), .swallow),
            step(.char("3"), .swallow),
            step(.char("w"), .replace([.edit(.delete, .motion(.wordForward, count: 6))])),
        ],
        finalMode: .normal
    ),
    KeySequenceFixture(
        "3dd → the count product becomes the line count (delete 3 lines)",
        startMode: .normal,
        steps: [
            step(.char("3"), .swallow),
            step(.char("d"), .swallow),
            step(.char("d"), .replace([.edit(.delete, .line(count: 3))])),
        ],
        finalMode: .normal
    ),
    // The product can bypass the 1,000 clamp on each count (1000×1000 ≈ 1e6), so it is clamped again
    // to the same cap — both consumer paths, motion and dd, receive the clamped value.
    KeySequenceFixture(
        "9999d9999w → product clamped to 1,000",
        startMode: .normal,
        steps: [
            step(.char("9"), .swallow),
            step(.char("9"), .swallow),
            step(.char("9"), .swallow),
            step(.char("9"), .swallow),
            step(.char("d"), .swallow),
            step(.char("9"), .swallow),
            step(.char("9"), .swallow),
            step(.char("9"), .swallow),
            step(.char("9"), .swallow),
            step(.char("w"), .replace([.edit(.delete, .motion(.wordForward, count: 1_000))])),
        ],
        finalMode: .normal
    ),
    KeySequenceFixture(
        "9999d9999d → the dd product is clamped to 1,000 too",
        startMode: .normal,
        steps: [
            step(.char("9"), .swallow),
            step(.char("9"), .swallow),
            step(.char("9"), .swallow),
            step(.char("9"), .swallow),
            step(.char("d"), .swallow),
            step(.char("9"), .swallow),
            step(.char("9"), .swallow),
            step(.char("9"), .swallow),
            step(.char("9"), .swallow),
            step(.char("d"), .replace([.edit(.delete, .line(count: 1_000))])),
        ],
        finalMode: .normal
    ),
]

@Test(arguments: deleteCountFixtures)
func deleteCounts(_ fixture: KeySequenceFixture) {
    expectFixture(fixture)
}

let deleteInvalidFixtures: [KeySequenceFixture] = [
    KeySequenceFixture(
        "Esc after d cancels the operator — the following w is a single motion",
        startMode: .normal,
        steps: [
            step(.char("d"), .swallow),
            step(.escape, .swallow),
            step(.char("w"), .replace([.move(.wordForward)])),
        ],
        finalMode: .normal
    ),
    KeySequenceFixture(
        "an invalid key (q) after d is a no-op discarding both — the following w is a single motion",
        startMode: .normal,
        steps: [
            step(.char("d"), .swallow),
            step(.char("q"), .swallow),
            step(.char("w"), .replace([.move(.wordForward)])),
        ],
        finalMode: .normal
    ),
    // x after d is not in the operator grammar — invalid.
    KeySequenceFixture(
        "dx → no-op (x cannot follow an operator)",
        startMode: .normal,
        steps: [
            step(.char("d"), .swallow),
            step(.char("x"), .swallow),
        ],
        finalMode: .normal
    ),
    // g after d is an extend for dgg (linewise) — when an invalid completing key (w) arrives,
    // it is discarded at that point together with pending, and keys work normally from the next one.
    KeySequenceFixture(
        "dg is an extend — discarded on an invalid completing key (w); the next w is a single motion",
        startMode: .normal,
        steps: [
            step(.char("d"), .swallow),
            step(.char("g"), .swallow),
            step(.char("w"), .swallow),
            step(.char("w"), .replace([.move(.wordForward)])),
        ],
        finalMode: .normal
    ),
]

@Test(arguments: deleteInvalidFixtures)
func deleteInvalids(_ fixture: KeySequenceFixture) {
    expectFixture(fixture)
}

// Text objects — i/a after an operator are a scope prefix, not Insert entry.
// Only the word object and the scope path here — quote/pair are covered by `TextObjectFixtures.swift`.
let textObjectFixtures: [KeySequenceFixture] = [
    KeySequenceFixture(
        "diw → delete inner word",
        startMode: .normal,
        steps: [
            step(.char("d"), .swallow),
            step(.char("i"), .swallow),
            step(.char("w"), .replace([.edit(.delete, .textObject(.word(.inner)))])),
        ],
        finalMode: .normal
    ),
    KeySequenceFixture(
        "daw → delete around word",
        startMode: .normal,
        steps: [
            step(.char("d"), .swallow),
            step(.char("a"), .swallow),
            step(.char("w"), .replace([.edit(.delete, .textObject(.word(.around)))])),
        ],
        finalMode: .normal
    ),
    KeySequenceFixture(
        "Esc after di cancels — the following w is a single motion, no Insert entry",
        startMode: .normal,
        steps: [
            step(.char("d"), .swallow),
            step(.char("i"), .swallow),
            step(.escape, .swallow),
            step(.char("w"), .replace([.move(.wordForward)])),
        ],
        finalMode: .normal
    ),
    // An invalid key in the object position — a no-op discarding pending together with the key.
    KeySequenceFixture(
        "diq → no-op (invalid object key) — the following w is a single motion",
        startMode: .normal,
        steps: [
            step(.char("d"), .swallow),
            step(.char("i"), .swallow),
            step(.char("q"), .swallow),
            step(.char("w"), .replace([.move(.wordForward)])),
        ],
        finalMode: .normal
    ),
]

@Test(arguments: textObjectFixtures)
func textObjects(_ fixture: KeySequenceFixture) {
    expectFixture(fixture)
}
