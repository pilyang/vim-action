import Testing

@testable import VimEngine

/// Linewise TextRange fixtures — covers linewise motions after an operator (`dj`/`dk`/`dG`/`dgg`).
/// Only relative motions (j/k) take a count; an absolute motion (G/gg) with any count at all
/// is invalid (Vim's d3G has the absolute meaning "up to line 3", which cannot be
/// expressed, and it is a destructive edit, so it is deferred rather than misread).

// Basic completion — all relative (j/k) and absolute (G/gg) ones, based on delete.
let linewiseBasicFixtures: [KeySequenceFixture] = [
    KeySequenceFixture(
        "dj → delete linewise lineDown",
        startMode: .normal,
        steps: [
            step(.char("d"), .swallow),
            step(.char("j"), .replace([.edit(.delete, .linewiseMotion(.lineDown, count: 1))])),
        ],
        finalMode: .normal
    ),
    KeySequenceFixture(
        "dk → delete linewise lineUp",
        startMode: .normal,
        steps: [
            step(.char("d"), .swallow),
            step(.char("k"), .replace([.edit(.delete, .linewiseMotion(.lineUp, count: 1))])),
        ],
        finalMode: .normal
    ),
    KeySequenceFixture(
        "dG → delete linewise documentEnd",
        startMode: .normal,
        steps: [
            step(.char("d"), .swallow),
            step(.char("G"), .replace([.edit(.delete, .linewiseMotion(.documentEnd, count: 1))])),
        ],
        finalMode: .normal
    ),
    KeySequenceFixture(
        "dgg → delete linewise documentStart (g is an extend in op-pending)",
        startMode: .normal,
        steps: [
            step(.char("d"), .swallow),
            step(.char("g"), .swallow),
            step(.char("g"), .replace([.edit(.delete, .linewiseMotion(.documentStart, count: 1))])),
        ],
        finalMode: .normal
    ),
]

@Test(arguments: linewiseBasicFixtures)
func linewiseBasics(_ fixture: KeySequenceFixture) {
    expectFixture(fixture)
}

// Mode transition per operator — change goes to Insert, yank keeps Normal.
let linewiseModeTransitionFixtures: [KeySequenceFixture] = [
    KeySequenceFixture(
        "cj → change linewise, transition to Insert — the following key passes through",
        startMode: .normal,
        steps: [
            step(.char("c"), .swallow),
            step(.char("j"), .replace([.edit(.change, .linewiseMotion(.lineDown, count: 1))])),
            step(.char("w"), .passthrough),
        ],
        finalMode: .insert
    ),
    KeySequenceFixture(
        "cgg → change linewise documentStart, transition to Insert",
        startMode: .normal,
        steps: [
            step(.char("c"), .swallow),
            step(.char("g"), .swallow),
            step(.char("g"), .replace([.edit(.change, .linewiseMotion(.documentStart, count: 1))])),
        ],
        finalMode: .insert
    ),
    KeySequenceFixture(
        "yk → yank linewise, Normal kept — the following j is a single motion",
        startMode: .normal,
        steps: [
            step(.char("y"), .swallow),
            step(.char("k"), .replace([.edit(.yank, .linewiseMotion(.lineUp, count: 1))])),
            step(.char("j"), .replace([.move(.lineDown)])),
        ],
        finalMode: .normal
    ),
    KeySequenceFixture(
        "ygg → yank linewise documentStart, Normal kept",
        startMode: .normal,
        steps: [
            step(.char("y"), .swallow),
            step(.char("g"), .swallow),
            step(.char("g"), .replace([.edit(.yank, .linewiseMotion(.documentStart, count: 1))])),
        ],
        finalMode: .normal
    ),
]

@Test(arguments: linewiseModeTransitionFixtures)
func linewiseModeTransitions(_ fixture: KeySequenceFixture) {
    expectFixture(fixture)
}

// Relative motion counts — the existing product rule as is (leading × after op).
let linewiseCountFixtures: [KeySequenceFixture] = [
    KeySequenceFixture(
        "d2j → linewise lineDown count 2 (opCount)",
        startMode: .normal,
        steps: [
            step(.char("d"), .swallow),
            step(.char("2"), .swallow),
            step(.char("j"), .replace([.edit(.delete, .linewiseMotion(.lineDown, count: 2))])),
        ],
        finalMode: .normal
    ),
    KeySequenceFixture(
        "2dj → linewise lineDown count 2 (leading count)",
        startMode: .normal,
        steps: [
            step(.char("2"), .swallow),
            step(.char("d"), .swallow),
            step(.char("j"), .replace([.edit(.delete, .linewiseMotion(.lineDown, count: 2))])),
        ],
        finalMode: .normal
    ),
    KeySequenceFixture(
        "2d3j → count product 6",
        startMode: .normal,
        steps: [
            step(.char("2"), .swallow),
            step(.char("d"), .swallow),
            step(.char("3"), .swallow),
            step(.char("j"), .replace([.edit(.delete, .linewiseMotion(.lineDown, count: 6))])),
        ],
        finalMode: .normal
    ),
]

@Test(arguments: linewiseCountFixtures)
func linewiseCounts(_ fixture: KeySequenceFixture) {
    expectFixture(fixture)
}

// An absolute motion + a count is invalid — whether leading or after op. When change ends
// invalid, there is no Insert transition either.
let linewiseAbsoluteCountFixtures: [KeySequenceFixture] = [
    KeySequenceFixture(
        "d3G → no-op — the following w is a single motion",
        startMode: .normal,
        steps: [
            step(.char("d"), .swallow),
            step(.char("3"), .swallow),
            step(.char("G"), .swallow),
            step(.char("w"), .replace([.move(.wordForward)])),
        ],
        finalMode: .normal
    ),
    KeySequenceFixture(
        "3dG → no-op — the following w is a single motion",
        startMode: .normal,
        steps: [
            step(.char("3"), .swallow),
            step(.char("d"), .swallow),
            step(.char("G"), .swallow),
            step(.char("w"), .replace([.move(.wordForward)])),
        ],
        finalMode: .normal
    ),
    KeySequenceFixture(
        "d3gg → no-op (checked at completion) — the following w is a single motion",
        startMode: .normal,
        steps: [
            step(.char("d"), .swallow),
            step(.char("3"), .swallow),
            step(.char("g"), .swallow),
            step(.char("g"), .swallow),
            step(.char("w"), .replace([.move(.wordForward)])),
        ],
        finalMode: .normal
    ),
    KeySequenceFixture(
        "3dgg → no-op — the following w is a single motion",
        startMode: .normal,
        steps: [
            step(.char("3"), .swallow),
            step(.char("d"), .swallow),
            step(.char("g"), .swallow),
            step(.char("g"), .swallow),
            step(.char("w"), .replace([.move(.wordForward)])),
        ],
        finalMode: .normal
    ),
    KeySequenceFixture(
        "c3gg → no-op — no Insert entry",
        startMode: .normal,
        steps: [
            step(.char("c"), .swallow),
            step(.char("3"), .swallow),
            step(.char("g"), .swallow),
            step(.char("g"), .swallow),
        ],
        finalMode: .normal
    ),
]

@Test(arguments: linewiseAbsoluteCountFixtures)
func linewiseAbsoluteCounts(_ fixture: KeySequenceFixture) {
    expectFixture(fixture)
}

// Invalid completion of the op-pending g prefix — the only valid continuation after g is g; an invalid key
// is discarded together with pending (the first key after dg is swallowed, keys work normally from the next one).
let linewiseGPrefixInvalidFixtures: [KeySequenceFixture] = [
    KeySequenceFixture(
        "an invalid key (w) after dg is discarded — single motion from the next w on",
        startMode: .normal,
        steps: [
            step(.char("d"), .swallow),
            step(.char("g"), .swallow),
            step(.char("w"), .swallow),
            step(.char("w"), .replace([.move(.wordForward)])),
        ],
        finalMode: .normal
    ),
    KeySequenceFixture(
        "Esc after dg cancels — the following w is a single motion",
        startMode: .normal,
        steps: [
            step(.char("d"), .swallow),
            step(.char("g"), .swallow),
            step(.escape, .swallow),
            step(.char("w"), .replace([.move(.wordForward)])),
        ],
        finalMode: .normal
    ),
]

@Test(arguments: linewiseGPrefixInvalidFixtures)
func linewiseGPrefixInvalids(_ fixture: KeySequenceFixture) {
    expectFixture(fixture)
}
