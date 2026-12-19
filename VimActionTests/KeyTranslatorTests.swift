//
//  KeyTranslatorTests.swift
//  VimActionTests
//

import Carbon.HIToolbox
import CoreGraphics
import Testing
import VimEngine
@testable import VimAction

/// Fixture: synthetic CGEvent (virtualKey + flags) → expected `Key`.
struct KeyTranslationFixture: Sendable, CustomTestStringConvertible {
    var name: String
    var virtualKey: CGKeyCode
    var flags: CGEventFlags
    var expected: Key?

    init(_ name: String, _ virtualKey: Int, _ flags: CGEventFlags, _ expected: Key?) {
        self.name = name
        self.virtualKey = CGKeyCode(virtualKey)
        self.flags = flags
        self.expected = expected
    }

    var testDescription: String { name }
}

/// Cases that hold regardless of layout — special keys match directly by keycode, and
/// arrow/function keys produce no printable character on any layout, so they are nil.
let layoutInvariantFixtures: [KeyTranslationFixture] = [
    // 1. The 4 special keys — keycode-based, no modifiers
    .init("Esc → .escape", kVK_Escape, [], .escape),
    .init("Return → .enter", kVK_Return, [], .enter),
    .init("Tab → .tab", kVK_Tab, [], .tab),
    .init("Space → .space", kVK_Space, [], .space),

    // 2. Special key + modifier — the core input of the escape option scenarios
    .init("Cmd+Space → space+[command]", kVK_Space, [.maskCommand], Key(.space, [.command])),
    .init("Cmd+Esc → escape+[command]", kVK_Escape, [.maskCommand], Key(.escape, [.command])),

    // 3. Untranslatable → nil (the caller passes it through unconditionally)
    .init("Left arrow → nil", kVK_LeftArrow, [], nil),
    .init("Up arrow → nil", kVK_UpArrow, [], nil),
    .init("F1 → nil", kVK_F1, [], nil),
]

/// Character keys are translated through the current ASCII-capable layout, so the keycode↔character pairs
/// hold only on QWERTY-family layouts — on non-QWERTY machines the test is skipped.
let qwertyCharacterFixtures: [KeyTranslationFixture] = [
    // 1. Plain characters
    .init("h", kVK_ANSI_H, [], .char("h")),
    .init("j", kVK_ANSI_J, [], .char("j")),
    .init("k", kVK_ANSI_K, [], .char("k")),
    .init("l", kVK_ANSI_L, [], .char("l")),
    .init("w", kVK_ANSI_W, [], .char("w")),
    .init("g", kVK_ANSI_G, [], .char("g")),

    // 2. Shift absorbed — shift is reflected in the character and does not remain in modifiers
    .init("Shift+4 → $", kVK_ANSI_4, [.maskShift], .char("$")),
    .init("Shift+g → G", kVK_ANSI_G, [.maskShift], .char("G")),
    .init("Shift+6 → ^", kVK_ANSI_6, [.maskShift], .char("^")),

    // 3. Modifiers are stripped and the base character extracted
    .init("Ctrl+D → d+[control]", kVK_ANSI_D, [.maskControl], .char("d", [.control])),
    .init("Opt+A → a+[option]", kVK_ANSI_A, [.maskAlternate], .char("a", [.option])),
    .init(
        "Cmd+Opt+F → f+[command,option]",
        kVK_ANSI_F, [.maskCommand, .maskAlternate], .char("f", [.command, .option])
    ),

    // 4. Shift + modifier together — only shift goes into the character, the rest into modifiers
    .init(
        "Cmd+Shift+G → G+[command]",
        kVK_ANSI_G, [.maskCommand, .maskShift], .char("G", [.command])
    ),

    // 5. Caps lock ignored — only shift is reflected in the base character
    .init("CapsLock+j → j", kVK_ANSI_J, [.maskAlphaShift], .char("j")),
]

@MainActor
struct KeyTranslatorTests {
    @Test("CGEvent(keyDown) → Key translation — layout-invariant", arguments: layoutInvariantFixtures)
    func translateLayoutInvariant(_ fixture: KeyTranslationFixture) throws {
        try assertTranslation(fixture)
    }

    @Test(
        "CGEvent(keyDown) → Key translation — QWERTY characters",
        .enabled("the keycode↔character expectations hold only on QWERTY-family layouts") {
            await isQwertyLayout()
        },
        arguments: qwertyCharacterFixtures
    )
    func translateQwertyCharacter(_ fixture: KeyTranslationFixture) throws {
        try assertTranslation(fixture)
    }

    private func assertTranslation(_ fixture: KeyTranslationFixture) throws {
        let event = try #require(
            CGEvent(keyboardEventSource: nil, virtualKey: fixture.virtualKey, keyDown: true),
            "Failed to create a synthetic CGEvent: \(fixture.name)"
        )
        event.flags = fixture.flags

        #expect(KeyTranslator.translate(event) == fixture.expected, "\(fixture.name)")
    }

    @Test("Character translation caches the layout data and looks it up again after invalidation")
    func layoutCacheInvalidationRefetches() throws {
        // The physical J key translates to a printable character on any ASCII-capable layout —
        // no specific character is expected, so this holds without the QWERTY condition.
        let event = try #require(
            CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_ANSI_J), keyDown: true)
        )
        let before = try #require(KeyTranslator.translate(event))
        #expect(KeyTranslator.cachedLayoutData != nil)

        KeyTranslator.invalidateLayoutCache()
        #expect(KeyTranslator.cachedLayoutData == nil)

        let after = KeyTranslator.translate(event)
        #expect(after == before)
        #expect(KeyTranslator.cachedLayoutData != nil)
    }

    @Test("Types other than keyDown → nil (total function contract)")
    func nonKeyDownReturnsNil() throws {
        // j on keyUp — without the type guard this input would translate to .char("j") just like keyDown.
        let keyUp = try #require(
            CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_ANSI_J), keyDown: false)
        )
        #expect(KeyTranslator.translate(keyUp) == nil)

        // The modifier keycode form an actual flagsChanged carries (Shift pressed alone).
        let flagsChanged = try #require(
            CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_Shift), keyDown: true)
        )
        flagsChanged.type = .flagsChanged
        flagsChanged.flags = [.maskShift]
        #expect(KeyTranslator.translate(flagsChanged) == nil)
    }
}

/// Reverse lookup fixture — layout ID and the expected table. The expected values were measured by a probe early in the session
/// (`20260806_non-qwerty-command-key-handling.md`).
struct ReverseLookupFixture: Sendable, CustomTestStringConvertible {
    var name: String
    var inputSourceID: String
    var expected: [Character: CGKeyCode]

    var testDescription: String { name }
}

let reverseLookupFixtures: [ReverseLookupFixture] = [
    // Control group — must match the ANSI constants as is.
    .init(
        name: "US(QWERTY): 6/7/8/9 unchanged",
        inputSourceID: "com.apple.keylayout.US",
        expected: ["z": 6, "x": 7, "c": 8, "v": 9]),
    // AZERTY — only z moves to the W position; x/c/v are the same as QWERTY (the bottom row is w,x,c,v).
    .init(
        name: "French(AZERTY): z→13, the rest unchanged",
        inputSourceID: "com.apple.keylayout.French",
        expected: ["z": 13, "x": 7, "c": 8, "v": 9]),
    // Dvorak — all 4 keys rearranged.
    .init(
        name: "Dvorak: all 4 keys rearranged",
        inputSourceID: "com.apple.keylayout.Dvorak",
        expected: ["z": 44, "x": 11, "c": 34, "v": 47]),
]

/// Asserts the reverse lookup (`commandKeyCodes(in:)`) against **real layout data** — the data comes from
/// the TIS installed list **without switching** the input source, so it runs headless and independent of the
/// machine's active layout (confirmed by a probe early in the session — the list returned 251 bundled system layouts).
@MainActor
struct CommandKeyReverseLookupTests {
    @Test("Reverse lookup on real layout data", arguments: reverseLookupFixtures)
    func reverseLookupAgainstInstalledLayout(_ fixture: ReverseLookupFixture) {
        // Bundled system layouts, so practically always present — only absence (if a future macOS drops one)
        // is defensively skipped. A minimal guard so the assertion itself does not become conditional.
        guard let layoutData = Self.installedLayoutData(inputSourceID: fixture.inputSourceID)
        else { return }

        #expect(
            KeyTranslator.commandKeyCodes(in: layoutData) == fixture.expected, "\(fixture.name)")
    }

    /// Finds layout data by ID in the TIS installed list (keyboard layouts only).
    private static func installedLayoutData(inputSourceID: String) -> Data? {
        let filter =
            [kTISPropertyInputSourceType as String: kTISTypeKeyboardLayout as String]
            as CFDictionary
        guard
            let list = TISCreateInputSourceList(filter, true)?.takeRetainedValue()
                as? [TISInputSource]
        else { return nil }
        for source in list {
            guard
                let idPointer = TISGetInputSourceProperty(source, kTISPropertyInputSourceID),
                Unmanaged<CFString>.fromOpaque(idPointer).takeUnretainedValue() as String
                    == inputSourceID,
                let dataPointer = TISGetInputSourceProperty(
                    source, kTISPropertyUnicodeKeyLayoutData)
            else { continue }
            return Unmanaged<CFData>.fromOpaque(dataPointer).takeUnretainedValue() as Data
        }
        return nil
    }
}
