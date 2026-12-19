---
last-verified: 2026-12-13
paths:
  - VimAction/DispatchContext.swift
  - VimAction/FrontmostAppGate.swift
  - VimAction/ResolvedProfile.swift
  - VimAction/KeyboardAdapter.swift
---

# Strategy dispatch

For every `VimAction` the engine emits, the per-app profile and the auto verdict pick either the **Accessibility adapter** or the **Keyboard adapter**. The Keyboard adapter has two families: `key-mapping` (element-aware, the default) and `force-text` (bypasses element detection, a last resort).

> **why:** A single strategy was rejected. AX alone does not work in apps that lie about their AX support, and Keyboard alone throws away the precision of apps that implement AX correctly. `force-text` is for apps that lie even about `AXRole`, and since giving up element detection costs a lot, it is only chosen explicitly.

| Topic | Document |
|---|---|
| auto probe — verdict layers, lifetime, demotion, observation | [auto-strategy-probe.md](auto-strategy-probe.md) |
| Accessibility adapter — writes, hybrid, offsets, pinning the Visual path | [ax-adapter.md](ax-adapter.md) |
| Keyboard adapter — filtering, the four mappers, refinement | [keyboard-adapter.md](keyboard-adapter.md) |
| Focus resolver and AX reads on the dispatch path | [focus-and-dispatch-reads.md](focus-and-dispatch-reads.md) |
| Profile schema | [profiles-and-config.md](profiles-and-config.md) |
| Execution and reentrancy | [reentrancy-and-safety.md](reentrancy-and-safety.md) |

## App-level gate

- The check happens in the tap callback **before entering the engine**. Its position is after the marker guard and the master toggle guard, before translation
- If the frontmost app is in the per-app off list of `config.yaml`, the original key passes through without translation or the engine. The engine mode is frozen (no reset)
- The frontmost bundleID lives in a `@MainActor` cache (`FrontmostAppGate`) refreshed by `NSWorkspace` app activation notifications; the callback only reads the cache

> **why:** A gate at dispatch time would swallow the key and then only block execution, turning it into a "dead key". Related decision: [20260802_config-files-user-owned-yaml.md](../../decisions/references/20260802_config-files-user-owned-yaml.md)

## Selection flow (per VimAction)

```mermaid
flowchart TD
    VA[VimAction received] --> P{"Config lookup<br/>(per-app on/off in config.yaml,<br/>strategy in the profile)"}
    P -->|"app off"| Pass[Pass through, then stop]
    P -->|"strategy: accessibility"| AX[Accessibility adapter]
    P -->|"strategy: keyboard"| KB[Keyboard adapter]
    P -->|"strategy: auto"| Probe{"Verdict cache lookup<br/>(async probe)"}
    Probe -->|trusted| AX
    Probe -->|"pending / untrusted"| KM["Keyboard adapter<br/>family = key-mapping"]
    AX --> Override{"Per-element override? (planned)"}
    KB --> Override
    KM --> Override
    Override -->|"per_element match"| Re[Replace with the overriding strategy]
    Override -->|none| Exec[Execute through ActionExecutor]
    Re --> Exec
```

- The `per_element` per-element override is (planned) — the schema is undecided ([profiles-and-config.md](profiles-and-config.md))
- The callback folds the declared strategy and the auto verdict into an effective strategy and carries it in `DispatchContext`. `.auto` never reaches the execution layer

## Deciding the AX execution plan — a single point

The decision is made in one place, `usesAXWrite(_:family:strategy:profile:)` (`strategy:` is the folded effective strategy). If any one of the four applies, it is the keyboard path:

| # | Condition | Reason |
|---|---|---|
| 1 | The effective strategy is not accessibility | auto is judged by the folded verdict ([auto-strategy-probe.md](auto-strategy-probe.md)) |
| 2 | The family is `.nonText` or `.unresolved` | Based on the original family — the force-text substitution only affects the keyboard side |
| 3 | `j` or `k` | Assigning an offset loses the desired column ([ax-adapter.md](ax-adapter.md) delegation table) |
| 4 | The profile's `motions:` has an entry for the motion the action names | Whether a strokes override or a disable, it is a user instruction, so AX does not overwrite it (the same priority as the scroll ladder) |

- The fourth guard covers only "the motion the range names" — the `w` of `dw`, the retargeted `e` of `cw`, the `k` of `dk`
- The combinations that `dd` and `diw` use internally (`lineStart` and so on) are not covered. Covering them would copy `EditKeyMapper`'s assembly table into the adapter and the two places would diverge
- `.openLine` and `.paste` have nothing for the fourth guard to cover. The internal decomposition of the prefix is not a named motion, and the `open_line` and `paste` strokes that can be instructed stay in the delegated part and go through the mapper as they are
- An `actions:` disable is at the very top of `mapping`, so it comes before this decision

> **why:** If AX silently overwrote a user override, the user could not disprove whether that instruction took effect.

## Invariants and constraints

- AX calls never enter the callback or the main thread — the resolver uses a dedicated queue, dispatch-path reads use the post queue, and the probe uses its own probe queue. The timeout is a single 50ms constant regardless of path ([focus-and-dispatch-reads.md](focus-and-dispatch-reads.md))
- A read is grounds for a branch, not grounds for a stroke count — **keyboard path only**. It does not apply to the AX path, where reads and writes are synchronous on the same queue and the offset is the execution means itself ([keyboard-adapter.md](keyboard-adapter.md), [ax-adapter.md](ax-adapter.md))
- `force-text` is only ever selected explicitly in a profile. Auto detection never picks it, and the substitution only affects the keyboard execution side
- Probes only move the auto verdict cache in the trusted direction. Only runtime evidence disproves it, and demotion is sticky for the pid's lifetime, with no round trip ([auto-strategy-probe.md](auto-strategy-probe.md))

## Open questions

Once decided, record it in decisions and update this document.

- A one-shot Accessibility → Keyboard downgrade modifier key (kindaVim's `fn` approach) — whether to adopt it and which key
- Does the keyboard-mixed refinement (dispatch-path reads) also come alive in Slack in the wake state? The premise "Slack always falls back on read failure" was measured in the sleep state. Observe it together during auto dogfooding, then judge
- A Visual session pinned to AX × runtime demotion: even after demotion the pin lasts for the session, so that session's extensions and switches stay `.skipped` (DEBUG only) until re-entry (`Esc` → `v`) — at this edge, "keyboard from the next action on" does not hold
  - There is no path to drop down without conflicting with the stateless fallback ban and the pin lifetime, so the code change is on hold. The direction is "accept the current behaviour + observe the real frequency in auto dogfooding, then judge" (confirmed by the user). The skip is not promoted to `.info` without proof
  - The only destructive axis (`.edit(op, .selection)`) is closed by the guard right before delegation regardless of demotion, so what remains is only harmless no-op skips ([ax-adapter.md](ax-adapter.md))
