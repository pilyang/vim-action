//
//  KeyTranslator.swift
//  VimAction
//

import Carbon.HIToolbox
import CoreGraphics
import Foundation
import os
import VimEngine

/// Translator that normalizes a `CGEvent` into `Key`, the engine's input contract.
///
/// Contract: when translation is impossible (`nil`), the caller passes the event through unconditionally.
/// Only keyDown is translatable; every other type is defined as untranslatable —
/// a total function with a defined answer for any `CGEvent`.
/// The TIS API requires the main thread, so it is pinned to `@MainActor` —
/// the tap callback runs on the main run loop, so the runtime constraints do not change.
///
/// Character keys are translated with the ASCII-capable layout, not the current input source — using
/// `keyboardGetUnicodeString` under the Korean input source turns `w` into `ㅈ` and kills every Normal key.
/// A fixed keycode → character table was rejected because it breaks Dvorak users. ASCII-capable
/// translation respects alternative ASCII layouts and makes tests independent of the local input source.
@MainActor
enum KeyTranslator {
    static func translate(_ event: CGEvent) -> Key? {
        registerLayoutChangeObserverIfNeeded()

        // Types other than keyDown risk misreading the keycode field (non-keyboard events give 0 → "a").
        guard event.type == .keyDown else { return nil }

        let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
        let modifiers = modifiers(from: event.flags)

        if let special = specialBase(for: keyCode) {
            return Key(special, modifiers)
        }

        // Events synthesized by other processes also flow into the tap — if the keycode field is
        // outside the UInt16 range, treat it as untranslatable (pass-through) instead of crashing.
        guard let virtualKey = UInt16(exactly: keyCode) else { return nil }
        guard let character = character(
            for: virtualKey,
            shifted: event.flags.contains(.maskShift)
        ) else {
            return nil
        }
        return Key(.char(character), modifiers)
    }

    /// Special keys that have no character representation are identified by keycode first.
    private static func specialBase(for keyCode: Int64) -> Key.Base? {
        switch Int(keyCode) {
        case kVK_Escape: return .escape
        case kVK_Return: return .enter
        case kVK_Tab: return .tab
        case kVK_Space: return .space
        default: return nil
        }
    }

    /// shift/capsLock/fn are ignored — see the normalization rule that shift is absorbed into the character.
    private static func modifiers(from flags: CGEventFlags) -> Set<Key.Modifier> {
        var result: Set<Key.Modifier> = []
        if flags.contains(.maskControl) { result.insert(.control) }
        if flags.contains(.maskAlternate) { result.insert(.option) }
        if flags.contains(.maskCommand) { result.insert(.command) }
        return result
    }

    /// Cache of the current ASCII-capable layout data. It avoids repeating the TIS lookup on every key
    /// press, and input source change notifications invalidate it (clear → look up again on the next key).
    /// Lookup failures are not cached — the next key retries. Reading is open for test verification.
    private(set) static var cachedLayoutData: Data?

    /// Invalidation path for input source change notifications — shared by the observer callback and tests.
    static func invalidateLayoutCache() {
        cachedLayoutData = nil
    }

    /// Registers the layout cache invalidation observer once, on the first translate (`@MainActor`, so no
    /// race). It lives for the app's lifetime and is never removed.
    ///
    /// Selector-based registration + `.deliverImmediately` is required: the block-based API cannot
    /// specify suspensionBehavior, and the default (coalesce) behavior defers delivery while the app is
    /// inactive — an LSUIElement menu-bar app is effectively always inactive, so notifications never
    /// arrive and the cache quietly goes stale. Besides selected-source changes it also observes changes
    /// to the enabled source list — the cached target (the ASCII-capable layout) can change through a list
    /// change even when the selected source stays the same.
    private static var observerRegistered = false
    private static func registerLayoutChangeObserverIfNeeded() {
        guard !observerRegistered else { return }
        observerRegistered = true
        let names = [
            kTISNotifySelectedKeyboardInputSourceChanged as String,
            kTISNotifyEnabledKeyboardInputSourcesChanged as String,
        ]
        for name in names {
            DistributedNotificationCenter.default().addObserver(
                LayoutCacheInvalidator.shared,
                selector: #selector(LayoutCacheInvalidator.inputSourcesChanged(_:)),
                name: Notification.Name(name),
                object: nil,
                suspensionBehavior: .deliverImmediately
            )
        }
    }

    /// Current ASCII-capable layout data — cache first; otherwise look up via TIS and store.
    private static func currentLayoutData() -> Data? {
        if let cached = cachedLayoutData { return cached }
        guard
            let inputSource = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?
                .takeRetainedValue(),
            let layoutDataRef = TISGetInputSourceProperty(
                inputSource, kTISPropertyUnicodeKeyLayoutData
            )
        else {
            logSetupFailureOnce("failed to get ASCII-capable keyboard layout data — cannot translate character keys")
            return nil
        }
        let data = Unmanaged<CFData>.fromOpaque(layoutDataRef).takeUnretainedValue() as Data
        cachedLayoutData = data
        refreshQwertyCommandKeys()
        return data
    }

    /// Whether the physical positions of the synthetic command keys (`Cmd-Z/X/C/V`) match QWERTY — the
    /// check for skipping substitution **on the output side**. The ASCII-capable defense of input
    /// translation does not cover output: the mapper emits ANSI keycodes as logical keycodes and the target
    /// app reinterprets them with the active layout, so without substitution `u`'s `Cmd-Z` becomes `Cmd-W`
    /// (close window) on AZERTY (`20260806_non-qwerty-command-key-handling.md`). When true the adapter skips
    /// substitution — being byte-identical to the current behavior is the proof, and `commandKeyCodes`
    /// substitution is active only on non-QWERTY.
    ///
    /// The adapter on the post queue reads it, so it is a lock box. Why the initial value is true: the value
    /// is updated whenever the translate path (main) fills the layout cache, and actions only ever come from
    /// keys that went through translate, so when the adapter reads it, it is current for that key.
    private nonisolated static let qwertyCommandKeysBox = OSAllocatedUnfairLock(initialState: true)
    nonisolated static var hasQwertyCommandKeys: Bool { qwertyCommandKeysBox.withLock { $0 } }

    /// The check is a **behavior check**, not a whitelist of layout IDs — it actually translates the
    /// keycodes we synthesize to see whether they produce the expected characters in the current layout.
    /// Enumerating every QWERTY variant (ABC, British, Canadian, ...) is impossible, and the real risk is
    /// "a different character sits at that position", so that is what the check must test.
    private static var isRefreshingQwertyCommandKeys = false
    private static func refreshQwertyCommandKeys() {
        // Reentrancy guard — if a UCKeyTranslate failure during the check clears the cache, the next
        // pair's `character` re-queries `currentLayoutData` and comes back into this function.
        guard !isRefreshingQwertyCommandKeys else { return }
        isRefreshingQwertyCommandKeys = true
        defer { isRefreshingQwertyCommandKeys = false }
        let expected: [(UInt16, Character)] = [
            (UInt16(kVK_ANSI_Z), "z"), (UInt16(kVK_ANSI_X), "x"),
            (UInt16(kVK_ANSI_C), "c"), (UInt16(kVK_ANSI_V), "v"),
        ]
        let matches = expected.allSatisfy { character(for: $0.0, shifted: false) == $0.1 }
        qwertyCommandKeysBox.withLock { $0 = matches }
        // The reverse lookup is refreshed on the same trigger — the check and the table must share a
        // lifecycle to leave no window for divergence. If the behavior check above cleared the cache
        // (translation failure), the table is cleared too — an empty table holds everything back at the
        // adapter gate, which is the conservative direction.
        let codes = cachedLayoutData.map(commandKeyCodes(in:)) ?? [:]
        commandKeyCodesBox.withLock { $0 = codes }
    }

    /// Reverse lookup table of the keycodes that produce the synthetic command key characters (`z/x/c/v`)
    /// in the current layout — the input with which, on non-QWERTY, the adapter substitutes the logical
    /// ANSI keycodes (6/7/8/9) right before posting. The lock box, refresh timing and initial value all
    /// follow the same logic as `hasQwertyCommandKeys`
    /// (`20260806_non-qwerty-command-key-handling.md`).
    private nonisolated static let commandKeyCodesBox = OSAllocatedUnfairLock<
        [Character: CGKeyCode]
    >(initialState: [
        "z": CGKeyCode(kVK_ANSI_Z), "x": CGKeyCode(kVK_ANSI_X),
        "c": CGKeyCode(kVK_ANSI_C), "v": CGKeyCode(kVK_ANSI_V),
    ])
    nonisolated static var commandKeyCodes: [Character: CGKeyCode] {
        commandKeyCodesBox.withLock { $0 }
    }

    /// Finds the keycodes that produce `z/x/c/v` in the layout data — a single pass over keycodes 0–50
    /// (the ANSI character area), the first keycode per character, stopping early once all 4 are found
    /// (QWERTY finishes at keycode 9). A character that is not found has no entry — the adapter holds back
    /// only the actions that need that character. Shifted output is not checked — redo (`Shift-Cmd-Z`) just
    /// adds the Shift flag to the z keycode.
    ///
    /// `layoutData` is taken as a test seam — the reverse lookup is asserted on real layout data (French
    /// and Dvorak, obtained from the TIS list without switching).
    static func commandKeyCodes(in layoutData: Data) -> [Character: CGKeyCode] {
        let wanted: Set<Character> = ["z", "x", "c", "v"]
        var codes: [Character: CGKeyCode] = [:]
        for keyCode: UInt16 in 0...50 {
            guard
                let character = try? character(for: keyCode, shifted: false, layoutData: layoutData),
                wanted.contains(character), codes[character] == nil
            else { continue }
            codes[character] = CGKeyCode(keyCode)
            if codes.count == wanted.count { break }
        }
        return codes
    }

    /// keycode → character translation with the current ASCII-capable layout.
    private static func character(for keyCode: UInt16, shifted: Bool) -> Character? {
        guard let layoutData = currentLayoutData() else { return nil }
        do {
            return try character(for: keyCode, shifted: shifted, layoutData: layoutData)
        } catch let error as TranslationFailure {
            // An API failure is a setup problem — the cached data may be the cause. Keeping it would mean
            // never translating again, so drop it and let the next key look it up fresh (restoring the
            // per-key re-lookup self-healing from before the cache was introduced).
            cachedLayoutData = nil
            logSetupFailureOnce("UCKeyTranslate failed status=\(error.status)")
            return nil
        } catch {
            return nil  // Unreachable — the only error thrown is TranslationFailure.
        }
    }

    /// An API-level failure of UCKeyTranslate — thrown to distinguish it from a normal untranslatable
    /// result (`nil`), because only the live path should self-heal by dropping the cache (injected data has
    /// nothing to do with the cache).
    private struct TranslationFailure: Error {
        let status: OSStatus
    }

    /// keycode → character translation with the given layout data — the live path, the reverse lookup and
    /// tests share the same translation body.
    ///
    /// Only shift is applied when deriving the base character — mixing in ctrl/opt/cmd/capsLock yields a
    /// control character for combinations like `Ctrl-d` and loses the base.
    private static func character(
        for keyCode: UInt16, shifted: Bool, layoutData: Data
    ) throws -> Character? {
        let modifierKeyState: UInt32 = shifted ? UInt32((shiftKey >> 8) & 0xFF) : 0
        var deadKeyState: UInt32 = 0
        var chars = [UniChar](repeating: 0, count: 4)
        var length = 0

        let status = layoutData.withUnsafeBytes { buffer -> OSStatus in
            guard let layout = buffer.bindMemory(to: UCKeyboardLayout.self).baseAddress else {
                return OSStatus(paramErr)
            }
            return UCKeyTranslate(
                layout,
                keyCode,
                UInt16(kUCKeyActionDown),
                modifierKeyState,
                UInt32(LMGetKbdType()),
                0,  // actually tracks dead key state (not NoDeadKeys)
                &deadKeyState,
                chars.count,
                &length,
                &chars
            )
        }

        // API failure is a setup problem (logged once by the caller); a dead key in progress or empty output is a normal untranslatable result.
        guard status == noErr else { throw TranslationFailure(status: status) }
        guard deadKeyState == 0, length > 0 else { return nil }

        let string = String(utf16CodeUnits: chars, count: Int(length))
        guard string.count == 1, let character = string.first else { return nil }
        guard isPrintable(character) else { return nil }
        return character
    }

    /// A setup failure (no layout data, a UCKeyTranslate error) is a failure mode that quietly passes every
    /// character key through, so it needs diagnosis, but it repeats on every key press, so only the first
    /// occurrence is logged — the cost after that is just a boolean check.
    private static var didLogSetupFailure = false
    private static func logSetupFailureOnce(_ message: String) {
        guard !didLogSetupFailure else { return }
        didLogSetupFailure = true
        Logger.eventTap.fault("\(message, privacy: .public)")
    }

    /// Rejects control and non-printing characters (including the PUA characters arrow and function keys produce).
    private static func isPrintable(_ character: Character) -> Bool {
        for scalar in character.unicodeScalars {
            let value = scalar.value
            if value < 0x20 || value == 0x7F { return false }
            if (0xF700...0xF8FF).contains(value) { return false }
        }
        return true
    }
}

/// Distributed notification observer shuttle — the only API that takes suspensionBehavior is
/// selector-based, so an NSObject is needed (`KeyTranslator` is an enum). For why it registers, see the
/// comment at the registration site.
private final class LayoutCacheInvalidator: NSObject {
    static let shared = LayoutCacheInvalidator()

    /// The delivery thread is not documented — instead of assuming, hop to the main actor to invalidate.
    /// The hop's delay is harmless: keys in between are translated with the previous cache, a window
    /// inherent to notification-based invalidation anyway.
    @objc nonisolated func inputSourcesChanged(_: Notification) {
        Task { @MainActor in
            KeyTranslator.invalidateLayoutCache()
        }
    }
}
