---
last-verified: 2026-12-14
paths:
  - VimAction/AXTrustProber.swift
  - VimAction/AXTrustVerdict.swift
  - VimAction/FailureBurstCounter.swift
  - VimAction/BundledConfig
---

# auto strategy probe

## Flow

```mermaid
flowchart TD
    R[".replace dispatch for that app<br/>(callback: noteReplaceDispatch — bookkeeping + enqueue only)"] --> D{"probeDecision"}
    D -->|"explicit accessibility + layer 1"| O["override .notice once (per pid)"]
    D -->|"auto + layer 1"| L1["untrusted immediately<br/>.denyList / .browser (terminal)"]
    D -->|"auto + pending or re-armed untrusted"| Q["Probe-only serial queue"]
    Q --> E{"Element proof"}
    E -->|pass| G{"Geometry proof"}
    G -->|pass| W{"Read and settable proof"}
    E -.->|"cold-form failure"| WK["AXManualAccessibility wake (once per pid)<br/>+ backoff retry"]
    W -.->|"read failure"| WK
    WK -.-> E
    W -->|pass| T["trusted"]
    E & G & W -->|fail| U["untrusted"]
    T & U --> C["@MainActor verdict cache (key = pid)"]
    C --> F["callback: effectiveStrategy(profile.strategy, verdict[pid])<br/>→ DispatchContext"]
    A[".axUnavailable (auto-routed execution)<br/>time captured on the post queue → main hop"] --> N["noteAutoAXUnavailable<br/>3 times within a 10-second window → .runtime demotion (terminal)"]
    N --> C
```

- The only collaborator is `AXTrustProber`. It is a separate type outside the resolver and uses its own dedicated serial queue, distinct from the resolver queue. AX reads inherit the 50ms of `AXRead`
- The callback only looks up the cache (one dictionary lookup), folds it into the effective strategy and carries it in `DispatchContext`. `usesAXWrite` sees only the folded strategy — `.auto` never reaches the execution layer
- The pid used for the verdict lookup is the resolver's `observedProcessID`. Looking up from the same source closes the mismatch window that arises because the gate (bundle ID) and the resolver (pid) are separate observers
- With the master toggle off, or for an app that is off in `config.yaml`, there is no `.replace` and therefore no probe. A config reload empties the cache with `clearVerdicts`, and a generation token discards results queued before it

> **why:** The reasons for the verdict structure (separate collaborator, pid lifetime, first-dispatch trigger, monotonicity, runtime demotion) and the rejected alternatives: [20260813_auto-verdict-pid-lifetime-and-runtime-demotion.md](../../decisions/references/20260813_auto-verdict-pid-lifetime-and-runtime-demotion.md)

## Verdict layers

It is default-deny. Only passing every layer gives trusted, and the failing layer (`AXTrustProbeLayer`) is carried in the observation log.

| Layer | Case | Check | Retry and wake |
|---|---|---|---|
| 1 ⓐ deny list | `.denyList` | Code constant `axTrustDenyList` = `{notion.id}`. No AX contact | None, terminal |
| 1 ⓑ browser class | `.browser` | An app registered as an https URL handler (`NSWorkspace.urlsForApplications(toOpen:)`). No AX contact | None, terminal |
| 2 element | `.element` | A focused element exists + `AXSelectedTextRange` is in its attribute name list | Cold form → wake + retry |
| 3 geometry | `.geometry` | `AXSize` once; fails if the short side is under 4pt or it is not exposed | None (a definite answer) |
| 4 read/write | `.readWrite` | `FocusedTextReader.read` (radius 4096 — the same three reads as the execution path) + `AXUIElementIsAttributeSettable(AXSelectedTextRange)` | Only a read failure is cold form. settable=false alone is a definite answer |

- Layer 1 applies only to auto. An explicit `strategy: accessibility` wins, and the override logs `.notice` once per pid
- The browser set is computed once at app start and injected through the initializer. The initializer's default is an empty set, and the only live lookup is the production branch of `forCurrentEnvironment()` — tests do not inherit the development machine's browser list
- The element proof does not reuse the resolver's family value; it runs the same check again. The resolver is not modified
- There is no value-changing write round trip and no visible consistency check. The signals (`AXTrustProbeSignals`) carry only Bools — the path for window text to leak into logs is closed at the type level
- Cold form (`isColdFormFailure`) = no element, not exposed, or read failure. A run that used the wake retries 4 times (`postWakeRetryCount`) with waits of `coldRetryDelay << n` (200, 400, 800, 1600ms); an app already woken retries 2 times (`coldRetryCount`). The verdict is given from the signals of the last collection
- Slack and Heynote fail at layer 4 even after the wake — they reject an `AXStringForRange` window that includes the end of the document with `noValue`. Google Docs, also Chromium, does not reject it, so this is a matter of those elements and not a common Chromium property (measured)
- A per-element verdict that checks whether the element is under an https `AXWebArea` (planned — together with the `per_element` schema)

> **why:** The reasons for the signal set (the geometry axis, settable, excluding round trips and visible): [20260818_auto-probe-default-deny-signals.md](../../decisions/references/20260818_auto-probe-default-deny-signals.md). The two axes of layer 1: [20260818_auto-probe-layer1-deny-list-and-browser-class.md](../../decisions/references/20260818_auto-probe-layer1-deny-list-and-browser-class.md). The wake trigger and backoff: [20260814_probe-electron-tree-wake.md](../../decisions/references/20260814_probe-electron-tree-wake.md)

## Verdict lifetime and demotion

| Verdict | Routing | How it changes |
|---|---|---|
| pending (not in cache) | keyboard | Probe completes |
| untrusted (layers 2–4) | keyboard | App activation re-arms re-probe eligibility (not an immediate probe); the next `.replace` re-probes. `reProbeAttemptCap` (3) times per pid |
| untrusted (`.denyList`, `.browser`, `.runtime`) | keyboard | None — `Entry.isTerminal`. Only relaunching the app resets it |
| trusted | same as accessibility | Runtime demotion only |

- The cache key and lifetime are the pid. `didTerminateApplication` reclaims the entry — without reclaiming, pid reuse would pass a stale verdict on to an unrelated app
- `update` (for probe completion only) has a monotonicity guard: it does not lower trusted and does not overwrite a terminal verdict
- The demotion entry point `noteAutoAXUnavailable` is a separate edge alongside `update`, and the only path that lowers trusted. Its window reuses `FailureBurstCounter` as is (`demotionWindow` 10 seconds, `demotionThreshold` 3)
- The signal is emitted only when the adapter's `.axUnavailable` branch is under auto routing. The time is captured on the post queue (the same wiring as `reportFailure` — [reentrancy-and-safety.md](reentrancy-and-safety.md))
- The action that failed is folded, and the next key's callback fold reads untrusted. A read-back verification mismatch is not a demotion signal (observation bucket only)
- During a Visual session entered via keyboard, the session path pin keeps a verdict from landing. A session pinned to AX × demotion is an open question ([strategy-dispatch.md](strategy-dispatch.md)) — that session's destructive axis `.edit(op, .selection)` is still caught after demotion by the re-check guard right before delegation (its basis is `sessionPath` — [ax-adapter.md](ax-adapter.md))
- The probe cannot see whether selection reports are truthful (there is no live selection at probe time). The detectors are the runtime Visual self-verification and the re-check right before delegation

## Observation

These are for after-the-fact reading, so all of them are `.notice` (persisted to disk, retrieved with `log show`). The level policy is in [reentrancy-and-safety.md](reentrancy-and-safety.md).

| Log | Content |
|---|---|
| Verdict transition | Bundle ID + verdict + failing layer. Only on an actual transition |
| Summary of auto-originated `.axUnavailable` | Includes the source label. The same skip under explicit accessibility is DEBUG, so they do not mix |
| Demotion | One line serves as both the verdict transition and the demotion event |
| untrusted probe completed | The five signal Bools (element, exposed, geometry, read, settable) + whether woken + re-probe count. An untrusted → untrusted re-probe is not caught by the transition log |
| Layer 1 override | An explicit accessibility won over layer 1. Once per pid |

The menu bar draws one line, `Strategy: AX / Keyboard / probing…`, below the "Frontmost:" line.

- The wording is the pure function `strategyStatusText(declared:verdict:)`. The effective strategy fold cannot be used, because it folds both pending and untrusted into keyboard
- The pid it looks up is the gate's non-self counterpart `lastNonSelfProcessID` (the dispatch path keeps using the resolver pid). Opening the menu can make VimAction frontmost, so the resolver pid would show VimAction's own pending
- `AXTrustProber` is `@Observable`, and it only fires on actual entry mutations

## Bundled default strategy

- `AppProfile.defaultStrategy` = `auto`, a single constant. Both the parser default (field absent) and the no-profile path (`ResolvedProfile.noProfile`) consume it
- `ResolvedProfile.empty` is the builtIn re-lookup sentinel and stays keyboard. The mappers do not look at the strategy, so there is no behavioural difference
- The only global off switches are an explicit per-app profile and the master toggle. There is no global strategy key in `config.yaml` ([profiles-and-config.md](profiles-and-config.md))

> **why:** auto belongs as the default. Per-app opt-in auto has little value — if you trust AX you can state `accessibility`, and the place that needs "I don't know, figure it out" is precisely the default. The keyboard default was a transition during the validation period.

## Invariants and constraints

- Probes only move the verdict cache in the trusted direction. The only disproof is runtime demotion, which is terminal, so there is no path for a verdict to flip back and forth
- The probe's AX calls happen only on the probe-only queue — it inherits the invariant of no AX contact in the callback or on the main thread. Wake writes also go through the single `AXWriter` path
- Layer 1 applies only to auto. An explicit strategy does not look at the verdict
- The price of a failed verdict is keyboard, which is fully functional. auto is progressive enhancement, not "do nothing on failure"
- In unit tests (XCTest), `forCurrentEnvironment()` uses an isolated `NotificationCenter` and a dropping schedule — no live AX contact and no wake writes. Tests that verify probe behaviour inject the seams explicitly
