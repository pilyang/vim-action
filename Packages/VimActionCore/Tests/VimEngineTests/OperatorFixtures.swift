import Testing

@testable import VimEngine

/// c/y operator fixtures — covers the generalized operator plumbing.
/// The d family is covered by `EditFixtures.swift`; this file pins change/yank-specific behavior
/// (change's transition to Insert, yank keeping Normal) and mixed-operator invalids.

// The whitelist of motions after an operator — the same eight charwise-safe ones as d.
private let operatorMotionKeys: [(Character, Motion)] = [
    ("w", .wordForward),
    ("b", .wordBackward),
    ("e", .wordEndForward),
    ("h", .charLeft),
    ("l", .charRight),
    ("0", .lineStart),
    ("^", .lineFirstNonBlank),
    ("$", .lineEnd),
]

// change transitions to Insert along with completion. The engine does not imitate the cw special case
// (Vim's ce behavior) — the condition (whether the cursor is on whitespace) needs buffer context the engine
// cannot judge. It emits the literal output, and restoring the meaning is the adapter's job.
let changeMotionFixtures: [KeySequenceFixture] = operatorMotionKeys.map { key, motion in
    KeySequenceFixture(
        "c\(key) → change over \(motion), transition to Insert",
        startMode: .normal,
        steps: [
            step(.char("c"), .swallow),
            step(.char(key), .replace([.edit(.change, .motion(motion, count: 1))])),
        ],
        finalMode: .insert
    )
}

@Test(arguments: changeMotionFixtures)
func changeMotions(_ fixture: KeySequenceFixture) {
    expectFixture(fixture)
}

let yankMotionFixtures: [KeySequenceFixture] = operatorMotionKeys.map { key, motion in
    KeySequenceFixture(
        "y\(key) → yank over \(motion), Normal kept",
        startMode: .normal,
        steps: [
            step(.char("y"), .swallow),
            step(.char(key), .replace([.edit(.yank, .motion(motion, count: 1))])),
        ],
        finalMode: .normal
    )
}

@Test(arguments: yankMotionFixtures)
func yankMotions(_ fixture: KeySequenceFixture) {
    expectFixture(fixture)
}

// A repeated operator key (cc/yy) is the same linewise range as dd — the count follows the same product rule too.
let operatorLineFixtures: [KeySequenceFixture] = [
    KeySequenceFixture(
        "cc → change the current line, transition to Insert — the following key passes through in Insert",
        startMode: .normal,
        steps: [
            step(.char("c"), .swallow),
            step(.char("c"), .replace([.edit(.change, .line(count: 1))])),
            step(.char("w"), .passthrough),
        ],
        finalMode: .insert
    ),
    KeySequenceFixture(
        "yy → yank the current line, Normal kept — the following j is a single motion",
        startMode: .normal,
        steps: [
            step(.char("y"), .swallow),
            step(.char("y"), .replace([.edit(.yank, .line(count: 1))])),
            step(.char("j"), .replace([.move(.lineDown)])),
        ],
        finalMode: .normal
    ),
    KeySequenceFixture(
        "2cc → change 2 lines (leading count)",
        startMode: .normal,
        steps: [
            step(.char("2"), .swallow),
            step(.char("c"), .swallow),
            step(.char("c"), .replace([.edit(.change, .line(count: 2))])),
        ],
        finalMode: .insert
    ),
    KeySequenceFixture(
        "c2c → change 2 lines (opCount)",
        startMode: .normal,
        steps: [
            step(.char("c"), .swallow),
            step(.char("2"), .swallow),
            step(.char("c"), .replace([.edit(.change, .line(count: 2))])),
        ],
        finalMode: .insert
    ),
    KeySequenceFixture(
        "2y3y → yank 6 lines, the count product",
        startMode: .normal,
        steps: [
            step(.char("2"), .swallow),
            step(.char("y"), .swallow),
            step(.char("3"), .swallow),
            step(.char("y"), .replace([.edit(.yank, .line(count: 6))])),
        ],
        finalMode: .normal
    ),
]

@Test(arguments: operatorLineFixtures)
func operatorLines(_ fixture: KeySequenceFixture) {
    expectFixture(fixture)
}

// Text object combinations — the scope prefix (i/a) path is shared by all operators.
let operatorTextObjectFixtures: [KeySequenceFixture] = [
    KeySequenceFixture(
        "ciw → change inner word, transition to Insert",
        startMode: .normal,
        steps: [
            step(.char("c"), .swallow),
            step(.char("i"), .swallow),
            step(.char("w"), .replace([.edit(.change, .textObject(.word(.inner)))])),
        ],
        finalMode: .insert
    ),
    KeySequenceFixture(
        "caw → change around word, transition to Insert",
        startMode: .normal,
        steps: [
            step(.char("c"), .swallow),
            step(.char("a"), .swallow),
            step(.char("w"), .replace([.edit(.change, .textObject(.word(.around)))])),
        ],
        finalMode: .insert
    ),
    KeySequenceFixture(
        "yiw → yank inner word, Normal kept",
        startMode: .normal,
        steps: [
            step(.char("y"), .swallow),
            step(.char("i"), .swallow),
            step(.char("w"), .replace([.edit(.yank, .textObject(.word(.inner)))])),
        ],
        finalMode: .normal
    ),
    KeySequenceFixture(
        "yaw → yank around word, Normal kept",
        startMode: .normal,
        steps: [
            step(.char("y"), .swallow),
            step(.char("a"), .swallow),
            step(.char("w"), .replace([.edit(.yank, .textObject(.word(.around)))])),
        ],
        finalMode: .normal
    ),
]

@Test(arguments: operatorTextObjectFixtures)
func operatorTextObjects(_ fixture: KeySequenceFixture) {
    expectFixture(fixture)
}

// Mixed operators (dc, yd, etc.) are not in the grammar — an invalid no-op discarding pending
// together with the key. When change ends invalid, there is no Insert transition either.
private let mixedOperatorPairs: [(Character, Character)] = [
    ("d", "c"), ("d", "y"),
    ("c", "d"), ("c", "y"),
    ("y", "d"), ("y", "c"),
]

let mixedOperatorFixtures: [KeySequenceFixture] = mixedOperatorPairs.map { first, second in
    KeySequenceFixture(
        "\(first)\(second) → no-op (mixed operators) — the following w is a single motion",
        startMode: .normal,
        steps: [
            step(.char(first), .swallow),
            step(.char(second), .swallow),
            step(.char("w"), .replace([.move(.wordForward)])),
        ],
        finalMode: .normal
    )
}

@Test(arguments: mixedOperatorFixtures)
func mixedOperators(_ fixture: KeySequenceFixture) {
    expectFixture(fixture)
}

// Invalid key after c pin — the change counterpart of the dq pin (EditFixtures). When change ends
// invalid, there is no Insert transition either. cj (linewise completion) is covered by LinewiseFixtures.
let changeInvalidFixtures: [KeySequenceFixture] = [
    KeySequenceFixture(
        "cq → no-op (invalid key) — the following w is a single motion, no Insert entry",
        startMode: .normal,
        steps: [
            step(.char("c"), .swallow),
            step(.char("q"), .swallow),
            step(.char("w"), .replace([.move(.wordForward)])),
        ],
        finalMode: .normal
    ),
    KeySequenceFixture(
        "cg is an extend — discarded on an invalid completing key (w); with no Insert entry, the next w is a single motion",
        startMode: .normal,
        steps: [
            step(.char("c"), .swallow),
            step(.char("g"), .swallow),
            step(.char("w"), .swallow),
            step(.char("w"), .replace([.move(.wordForward)])),
        ],
        finalMode: .normal
    ),
]

@Test(arguments: changeInvalidFixtures)
func changeInvalids(_ fixture: KeySequenceFixture) {
    expectFixture(fixture)
}
