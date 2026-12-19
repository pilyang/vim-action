import Testing

@testable import VimEngine

/// Quote and pair text object fixtures — covers the completing key mapping (aliases included) and
/// the count + object invalid rule. The word object and the scope prefix (i/a)
/// path itself are covered by `EditFixtures`/`OperatorFixtures`.

// All completing keys — both the opening and closing keys and the Vim aliases (b = paren, B = brace) are accepted.
private let quoteObjectKeys: [(Character, VimAction.TextObject.Quote)] = [
    ("\"", .double),
    ("'", .single),
    ("`", .backtick),
]

private let pairObjectKeys: [(Character, VimAction.TextObject.Pair)] = [
    ("(", .paren), (")", .paren), ("b", .paren),
    ("[", .bracket), ("]", .bracket),
    ("{", .brace), ("}", .brace), ("B", .brace),
    ("<", .angle), (">", .angle),
]

private let scopes: [(Character, VimAction.TextObject.Scope)] = [
    ("i", .inner),
    ("a", .around),
]

// The full matrix (based on d): 3 quote keys × {i,a} + 10 pair keys × {i,a}.
let quoteObjectFixtures: [KeySequenceFixture] = scopes.flatMap { scopeKey, scope in
    quoteObjectKeys.map { key, quote in
        KeySequenceFixture(
            "d\(scopeKey)\(key) → delete \(scope) quote(\(quote))",
            startMode: .normal,
            steps: [
                step(.char("d"), .swallow),
                step(.char(scopeKey), .swallow),
                step(.char(key), .replace([.edit(.delete, .textObject(.quote(quote, scope)))])),
            ],
            finalMode: .normal
        )
    }
}

@Test(arguments: quoteObjectFixtures)
func quoteObjects(_ fixture: KeySequenceFixture) {
    expectFixture(fixture)
}

let pairObjectFixtures: [KeySequenceFixture] = scopes.flatMap { scopeKey, scope in
    pairObjectKeys.map { key, pair in
        KeySequenceFixture(
            "d\(scopeKey)\(key) → delete \(scope) pair(\(pair))",
            startMode: .normal,
            steps: [
                step(.char("d"), .swallow),
                step(.char(scopeKey), .swallow),
                step(.char(key), .replace([.edit(.delete, .textObject(.pair(pair, scope)))])),
            ],
            finalMode: .normal
        )
    }
}

@Test(arguments: pairObjectFixtures)
func pairObjects(_ fixture: KeySequenceFixture) {
    expectFixture(fixture)
}

// Mode transition per operator — change goes to Insert along with completion, yank keeps Normal.
let textObjectModeTransitionFixtures: [KeySequenceFixture] = [
    KeySequenceFixture(
        "ci\" → change inner double-quote, transition to Insert — the following key passes through",
        startMode: .normal,
        steps: [
            step(.char("c"), .swallow),
            step(.char("i"), .swallow),
            step(.char("\""), .replace([.edit(.change, .textObject(.quote(.double, .inner)))])),
            step(.char("w"), .passthrough),
        ],
        finalMode: .insert
    ),
    KeySequenceFixture(
        "ya( → yank around paren, Normal kept — the following j is a single motion",
        startMode: .normal,
        steps: [
            step(.char("y"), .swallow),
            step(.char("a"), .swallow),
            step(.char("("), .replace([.edit(.yank, .textObject(.pair(.paren, .around)))])),
            step(.char("j"), .replace([.move(.lineDown)])),
        ],
        finalMode: .normal
    ),
]

@Test(arguments: textObjectModeTransitionFixtures)
func textObjectModeTransitions(_ fixture: KeySequenceFixture) {
    expectFixture(fixture)
}

// Count + text object is invalid — Vim's d2i( (nesting level 2) and 3diw (3 words) have
// real meanings that cannot be expressed, and it is a destructive edit, so it is treated as invalid rather than
// misread (same criterion as d3G). Applies to both a leading count and a count after the operator.
let countedTextObjectFixtures: [KeySequenceFixture] = [
    KeySequenceFixture(
        "d3iw → no-op (count after op + object) — the following w is a single motion",
        startMode: .normal,
        steps: [
            step(.char("d"), .swallow),
            step(.char("3"), .swallow),
            step(.char("i"), .swallow),
            step(.char("w"), .swallow),
            step(.char("w"), .replace([.move(.wordForward)])),
        ],
        finalMode: .normal
    ),
    KeySequenceFixture(
        "2diw → no-op (leading count + object) — the following w is a single motion",
        startMode: .normal,
        steps: [
            step(.char("2"), .swallow),
            step(.char("d"), .swallow),
            step(.char("i"), .swallow),
            step(.char("w"), .swallow),
            step(.char("w"), .replace([.move(.wordForward)])),
        ],
        finalMode: .normal
    ),
    KeySequenceFixture(
        "d2i( → no-op (count + pair object)",
        startMode: .normal,
        steps: [
            step(.char("d"), .swallow),
            step(.char("2"), .swallow),
            step(.char("i"), .swallow),
            step(.char("("), .swallow),
        ],
        finalMode: .normal
    ),
    KeySequenceFixture(
        "c2a\" → no-op — no Insert entry, the following w is a single motion",
        startMode: .normal,
        steps: [
            step(.char("c"), .swallow),
            step(.char("2"), .swallow),
            step(.char("a"), .swallow),
            step(.char("\""), .swallow),
            step(.char("w"), .replace([.move(.wordForward)])),
        ],
        finalMode: .normal
    ),
]

@Test(arguments: countedTextObjectFixtures)
func countedTextObjects(_ fixture: KeySequenceFixture) {
    expectFixture(fixture)
}

// An invalid key in the object position is a no-op discarding pending together with the key — even for change,
// there is no Insert entry (the change counterpart of the diq pin).
let textObjectInvalidFixtures: [KeySequenceFixture] = [
    KeySequenceFixture(
        "ciq → no-op (invalid object key) — no Insert entry, the following w is a single motion",
        startMode: .normal,
        steps: [
            step(.char("c"), .swallow),
            step(.char("i"), .swallow),
            step(.char("q"), .swallow),
            step(.char("w"), .replace([.move(.wordForward)])),
        ],
        finalMode: .normal
    )
]

@Test(arguments: textObjectInvalidFixtures)
func textObjectInvalids(_ fixture: KeySequenceFixture) {
    expectFixture(fixture)
}
