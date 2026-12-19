---
last-verified: 2026-12-14
paths:
  - VimAction/
  - Packages/VimActionCore/Sources/
---

# System overview

## Flow

```mermaid
graph LR
    KB[Keyboard] --> Tap[CGEventTap<br/>kCGSessionEventTap]
    Tap --> Engine["Mode engine<br/>(Insert/Normal/Visual)"]
    Engine -->|VimAction| Dispatcher[Strategy dispatcher]
    Dispatcher --> AX["Accessibility adapter<br/>(AXUIElement)"]
    Dispatcher --> KBD["Keyboard adapter<br/>(CGEvent synthesis)"]
    AX --> Exec[ActionExecutor]
    KBD --> Exec
    Exec -->|"synthetic event (with marker)"| Tap

    Resolver["Focus/context resolver<br/>NSWorkspace + AXObserver"] -.-> Dispatcher
    Profile["Profile loader<br/>~/.config/vim-action/*.yaml"] -.-> Dispatcher
    Failsafe["Failsafe kill switch<br/>separate CGEventTap (HID)<br/>dedicated-thread run loop"] -.->|bypasses everything| Tap
```

Key input enters only through a single `CGEventTap` (kCGSessionEventTap). The pure Swift mode engine interprets it as an abstract `VimAction`, and the strategy dispatcher picks, per app/element, either Accessibility execution or Keyboard (synthetic event) execution.

> **why:** Fixing a single entry point keeps everything below it in pure Swift, so it can be unit-tested. Separating interpretation from execution leaves one producer of `VimAction` (the engine) and two replaceable consumers (the adapters), which makes the two strategies easy to handle.

## Components

| Component | Responsibility | Detailed reference |
|---|---|---|
| Event tap | The only key input entry point. Checks the marker, applies the engine's decision (swallow/pass-through/replace), translates `CGEvent` → `Key` | [event-tap-and-translation.md](event-tap-and-translation.md), [reentrancy-and-safety.md](reentrancy-and-safety.md) |
| Kill switch tap | A separate tap only for the failsafe combo. HID top priority plus a dedicated-thread run loop, so it fires even when main stalls | [reentrancy-and-safety.md](reentrancy-and-safety.md) |
| Mode engine | Interprets `Key` → `VimAction`. Knows nothing about how it is executed | [mode-engine.md](mode-engine.md) |
| Focus/context resolver | Caches the focused element's family + window reads on the dispatch path | [focus-and-dispatch-reads.md](focus-and-dispatch-reads.md) |
| Strategy dispatcher | Picks AX vs Keyboard per `VimAction` (auto is decided by a probe verdict) | [strategy-dispatch.md](strategy-dispatch.md), [auto-strategy-probe.md](auto-strategy-probe.md) |
| Two adapters | Execute the selected strategy | [ax-adapter.md](ax-adapter.md), [keyboard-adapter.md](keyboard-adapter.md) |
| ActionExecutor | The single path for every event post. Enforces the reentrancy marker | [reentrancy-and-safety.md](reentrancy-and-safety.md) |
| Profile loader | Loads/manually reloads the YAML config | [profiles-and-config.md](profiles-and-config.md) |
| App shell | Menu bar, settings window, Dock icon, launch at login, Sparkle, onboarding | [app-shell.md](app-shell.md) |
| On-screen indicator | Mode label overlay | [mode-indicator-overlay.md](mode-indicator-overlay.md) |

## Invariants and constraints

- The main `CGEventTap` is the only key input entry point (the failsafe tap is the exception — it is for the kill switch only, not for interception)
- Interpretation (engine) and execution (adapters) are separate, and the engine is the only producer of `VimAction`
- The synchronous part of the callback is limited to translation + the pure engine step + cache reads. AX calls and posting happen outside the callback ([reentrancy-and-safety.md](reentrancy-and-safety.md))
