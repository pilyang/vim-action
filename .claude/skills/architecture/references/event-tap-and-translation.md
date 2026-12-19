---
last-verified: 2026-12-14
paths:
  - VimAction/EventTapController.swift
  - VimAction/KeyTranslator.swift
  - VimAction/TapPortBox.swift
---

# Event tap wiring and key translation

Covers the wiring from the main `CGEventTap` receiving key input to handing it to the engine, and `KeyTranslator`, which normalizes a `CGEvent` into the engine's `Key`. Its place in the whole pipeline is in [system-overview.md](system-overview.md).

## Tap wiring

- The main tap is an active tap (`.defaultTap`) from the start, and its mask is keyDown + flagsChanged. flagsChanged passes through unmodified — modifiers already reach the engine through the keyDown flags
- The run-loop source is attached to the main run loop. The callback therefore assumes main isolation with `MainActor.assumeIsolated`
- The check order in `EventTapController.handleKeyDown`: marker pass-through → invalidate the execution abort latch → pass-through when the master toggle is off → app gate pass-through → `KeyTranslator` (pass-through on nil) → `VimEngine.handle` → apply the decision
- Applying the decision: passthrough = pass the original through, swallow = `nil`, replace = swallow the original and hand the actions to the injected **execution sink**. The sink calls the adapters on the serial post queue
- The app-level gate (the config.yaml off list) comes before entering the engine ([strategy-dispatch.md](strategy-dispatch.md))
- The menu bar master toggle (`isInterceptionEnabled`) governs interception on/off, and a background watchdog polls for and recovers a tap that died silently ([reentrancy-and-safety.md](reentrancy-and-safety.md))
- The main tap's port lives in `TapPortBox` (a locked box) — the kill tap thread reads the same port when it fires and disables it immediately

> **why:** The tap is not moved to a dedicated thread. The OS tap timeout fires regardless of the callback's thread, so tap survival is protected by the lightweight-callback invariant. Conditions for revisiting: [20260725_tap-main-runloop-and-callback-light.md](../../decisions/references/20260725_tap-main-runloop-and-callback-light.md)

## CGEvent → `Key` translation

`KeyTranslator` (app target, `@MainActor`) handles normalization at the tap layer.

| Input | Handling |
|---|---|
| Types other than keyDown | `nil` — the keycode field of a non-keyboard event reads as 0 (= `a`) and would be mistranslated |
| Special keys (Esc, Return, Tab, Space) | Identified by keycode first |
| Character keys | `UCKeyTranslate` + an ASCII-capable layout. Only shift is applied when deriving the base; ctrl, opt and cmd are carried separately in `modifiers` (capsLock and fn are ignored) |
| Untranslatable (empty output, dead-key in progress, control characters, PUA, multiple characters, keycode outside UInt16) | `nil` |

- Contract: on `nil`, the caller always passes the event through. It is a total function with a defined answer for any `CGEvent`
- The layout `Data` is cached and invalidated by input source change distributed notifications (two axes: the selected source and the enabled list). The cache is dropped when `UCKeyTranslate` fails
- The output-side check for non-QWERTY (`hasQwertyCommandKeys`) and the reverse lookup table also live here. They are refreshed every time the layout cache is filled, and the adapters on the post queue read them ([keyboard-adapter.md](keyboard-adapter.md))

> **why:** An ASCII-capable layout keeps Normal keys alive even under a Korean input source, and respects alternative layouts such as Dvorak. The reasons and the rejected alternatives are in the `KeyTranslator` type comment. Why the notifications are received with a selector + `.deliverImmediately` (an LSUIElement app is effectively always inactive) is also in the comment at the registration site.

## Invariants and constraints

- Changing the run loop first breaks the callback's `assumeIsolated` assumption and `KeyTranslator`'s `@MainActor` pinning — this is left that way on purpose so the break shows up at compile time and run time
