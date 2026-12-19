import Testing

@testable import VimEngine

/// A helper for single fixtures: one movement key in Normal mode → `.replace([.move(...)])`.
private func motion(_ name: String, _ key: Key, _ motion: Motion) -> KeySequenceFixture {
    KeySequenceFixture(
        name,
        startMode: .normal,
        steps: [step(key, .replace([.move(motion)]))],
        finalMode: .normal
    )
}

let charMotionFixtures: [KeySequenceFixture] = [
    motion("h → charLeft", .char("h"), .charLeft),
    motion("l → charRight", .char("l"), .charRight),
    motion("j → lineDown", .char("j"), .lineDown),
    motion("k → lineUp", .char("k"), .lineUp),
]

@Test(arguments: charMotionFixtures)
func charMotions(_ fixture: KeySequenceFixture) {
    expectFixture(fixture)
}

let wordMotionFixtures: [KeySequenceFixture] = [
    motion("w → wordForward", .char("w"), .wordForward),
    motion("b → wordBackward", .char("b"), .wordBackward),
    motion("e → wordEndForward", .char("e"), .wordEndForward),
]

@Test(arguments: wordMotionFixtures)
func wordMotions(_ fixture: KeySequenceFixture) {
    expectFixture(fixture)
}

// Also checks that `^` and `$` match as the Character itself, per the shift normalization rule
// (shift absorbed into the character is not in modifiers).
let lineMotionFixtures: [KeySequenceFixture] = [
    motion("0 → lineStart", .char("0"), .lineStart),
    motion("^ → lineFirstNonBlank", .char("^"), .lineFirstNonBlank),
    motion("$ → lineEnd", .char("$"), .lineEnd),
]

@Test(arguments: lineMotionFixtures)
func lineMotions(_ fixture: KeySequenceFixture) {
    expectFixture(fixture)
}

// gg multi-key and g-pending edge cases. Rule: only the valid continuation (g) works after g;
// an invalid key is a no-op discarding pending together with the new key (Vim's invalid command behavior).
let documentMotionFixtures: [KeySequenceFixture] = [
    motion("G → documentEnd", .char("G"), .documentEnd),
    KeySequenceFixture(
        "gg → documentStart (the first g is swallowed as pending)",
        startMode: .normal,
        steps: [
            step(.char("g"), .swallow),
            step(.char("g"), .replace([.move(.documentStart)])),
        ],
        finalMode: .normal
    ),
    KeySequenceFixture(
        "an invalid key (h) after g makes both a no-op — after pending clears, h works normally",
        startMode: .normal,
        steps: [
            step(.char("g"), .swallow),
            step(.char("h"), .swallow),
            step(.char("h"), .replace([.move(.charLeft)])),
        ],
        finalMode: .normal
    ),
    KeySequenceFixture(
        "Esc after g cancels pending — the following gg works normally",
        startMode: .normal,
        steps: [
            step(.char("g"), .swallow),
            step(.escape, .swallow),
            step(.char("g"), .swallow),
            step(.char("g"), .replace([.move(.documentStart)])),
        ],
        finalMode: .normal
    ),
    // gi is a real Vim command (enter insert at the last insert position), so it is a no-op until supported.
    // Once supported, this fixture becomes a valid continuation like documentStart.
    KeySequenceFixture(
        "i after g is a no-op — does not switch to Insert",
        startMode: .normal,
        steps: [
            step(.char("g"), .swallow),
            step(.char("i"), .swallow),
        ],
        finalMode: .normal
    ),
]

@Test(arguments: documentMotionFixtures)
func documentMotions(_ fixture: KeySequenceFixture) {
    expectFixture(fixture)
}

// Unmapped modifier combinations pass through to preserve system shortcuts.
let modifierGuardFixtures: [KeySequenceFixture] = [
    KeySequenceFixture(
        "Ctrl+h passes through without being mistaken for charLeft",
        startMode: .normal,
        steps: [step(.char("h", [.control]), .passthrough)],
        finalMode: .normal
    ),
    KeySequenceFixture(
        "Cmd+c is a system shortcut, so it passes through",
        startMode: .normal,
        steps: [step(.char("c", [.command]), .passthrough)],
        finalMode: .normal
    ),
]

@Test(arguments: modifierGuardFixtures)
func modifierGuards(_ fixture: KeySequenceFixture) {
    expectFixture(fixture)
}

let insertMotionKeyFixtures: [KeySequenceFixture] = [
    KeySequenceFixture(
        "a motion key (j) in Insert passes through as plain typing",
        steps: [step(.char("j"), .passthrough)],
        finalMode: .insert
    )
]

@Test(arguments: insertMotionKeyFixtures)
func insertMotionKeys(_ fixture: KeySequenceFixture) {
    expectFixture(fixture)
}
