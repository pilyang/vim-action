---
last-verified: 2026-12-13
paths:
  - VimAction/ActionExecutor.swift
  - VimAction/KillSwitchTap.swift
  - VimAction/ExecutionAbortLatch.swift
  - VimAction/TapPortBox.swift
  - VimAction/MenuBarIndicator.swift
---

# Reentrancy and safety mechanisms

Its place in the system is in [system-overview.md](system-overview.md), synthetic sequence generation in [keyboard-adapter.md](keyboard-adapter.md), and AX failure classification and effects in [ax-adapter.md](ax-adapter.md).

## Flow

```mermaid
sequenceDiagram
    participant KBD as Keyboard adapter
    participant EX as ActionExecutor
    participant TAP as CGEventTap

    KBD->>EX: CGEvent sequence
    EX->>EX: stamp the userData marker
    EX->>TAP: CGEvent.post(.cgSessionEventTap)
    TAP->>TAP: check the marker → pass through without reinterpreting
    Note over TAP: Without the marker, an infinite loop!
```

## Output paths

| Primitive | Single path | Marker |
|---|---|---|
| Posting a synthetic `CGEvent` | `ActionExecutor` | Stamped with `setIntegerValueField(.eventSourceUserData, …)` before posting. The marker is this path's responsibility alone |
| Writing an AX attribute | `AXWriter` (the element comes from `AXRead.focusedElement` — the 50ms constant is inherited by writes too) | None — AX writes do not come back to the tap |
| `NSPasteboard` | `PasteWiseResolver` / `Clipboard` seam | None |

- The rule that a bypass path cannot be audited is the same for every path. Failure reports converge on the adapter, not on the path

## Mitigations

The eight below are in dependency order and are all kept. Permission is checked on every run with `AXIsProcessTrustedWithOptions`; without it, installing the event tap is refused.

> **why:** A buggy global key tap can lock the user out of the keyboard entirely, so the safety mechanisms are non-negotiable. Detecting inside the main tap would let the kill switch die with the bug, so it is a separate tap. A kill switch that only blocks new key interception and cannot stop output already posted works only halfway — a burst can be a destructive runaway that ends in `Cmd-X`, so the abort mechanism (#7) has the same rank as the kill switch.

### 1. Kill switch

```mermaid
flowchart LR
    K["Ctrl-Opt-Cmd-Esc keyDown"] --> CB["KillSwitchTap callback<br/>(dedicated thread)"]
    CB -->|shouldSwallow| T["triggerKillSwitch"]
    T --> A["executionAbort.invalidate()<br/>(before dedupe, unconditional)"]
    A --> L["kill request latch test-and-set<br/>(return if already set)"]
    L --> D["① main tap port tapEnable(false)"]
    D --> H["② main.async → isInterceptionEnabled = false"]
    H --> P["③ persistInterceptionEnabled(false)"]
```

- It is installed as an active `.headInsertEventTap` tap on `kCGHIDEventTap`; if creation fails, it falls back once to `.cgSessionEventTap`. The source is attached to the own `CFRunLoop` of a dedicated `Thread`, so it is delivered even while main stalls
- In the session fallback, the tap inserted later receives first — the `EventTapController.onTapInstalled` hook chains the kill tap installation after every (re)installation of the main tap
- Firing is a one-way off, and the only way back is the menu bar toggle. The didSet of ② takes care of the engine reset, stopping the watchdog and the glyph; there is no kill-only off path
- Only the ③ persistence is done directly by the kill path, with the same function as didSet (while main stalls, ② does not land). Being at the end of the function is the contract — it is `cfprefsd` XPC, the only thing that can block
- The kill request latch is set right before ① and is lowered only when the toggle returns to on. Callback re-enabling and watchdog ticks are gated by it
- The combo check is an exact match of keycode 53 + the five intended modifiers, ignoring state bits. A partial combo leaks through to the system (accepted)
- There is a single predicate, `shouldSwallow` (not a marker + the combo). Every swallowed combo, auto-repeat included, goes down the firing path, and the test-and-set of the latch guarantees it happens once
- The kill tap has no watchdog of its own. If either of the two enable checks (`tapIsEnabled`) fails, it demotes to `fault` + `Installation.failed`
- The read-only "Kill Switch" row in Settings shows the installation point (HID / session fallback / enable failed / not installed), and its footnote shows the combo. There is no UI to customize the shortcut

> **why:** The safety mechanism being silently absent is this feature's most dangerous failure mode, so the installation point is exposed in the UI. Firing semantics: [20260801_kill-switch-trigger-semantics.md](../../decisions/references/20260801_kill-switch-trigger-semantics.md). Installation, threading and verification: [20260726_kill-switch-tap-installation-lifecycle.md](../../decisions/references/20260726_kill-switch-tap-installation-lifecycle.md)

### 2. Failure burst auto-off

- Every failure of the execution layer converges on `EventTapController.reportExecutionFailure`. The only reporters are the adapters; the engine does not throw
- The check is the pure, time-injected type `FailureBurstCounter`. 5 or more within the sliding window (1 second by default) trips it and empties the window. The trip's only effect is assigning `isInterceptionEnabled = false`, and the notification is the glyph change + one `fault`
- Reports are at most once per causing key input. The report's meaning is limited to "execution was attempted and broke". An unimplemented action is not a failure but a skip + DEBUG log

> **why:** Counts expand into repeated actions, so reporting per action would count one root cause as many times as the number the user typed. Counting unsupported actions as failures would let normal rapid typing trip the auto-off. Two unverified points (auto-repeat keyDown, whether a trip persists across restarts) are in the `FailureBurstCounter` constant comment.

### 3. AX placement and timeout

- AX calls never enter the callback or the main thread. The resolver runs on a dedicated queue, dispatch reads on the post queue. The timeout is a single 50ms constant regardless of path. Tap survival is protected by the placement, not by the cap value ([20260802_ax-reads-off-main-50ms-timeout.md](../../decisions/references/20260802_ax-reads-off-main-50ms-timeout.md), [focus-and-dispatch-reads.md](focus-and-dispatch-reads.md))

### 4. SIGTERM cleanup

- Taps are removed before exit. The main tap and the kill tap each clean up only their own tap with their own `willTerminate` observer (no shared lifecycle). The kill tap does not remove its run-loop source separately. Invalidating the port invalidates the source, and the dedicated thread's `CFRunLoopRun` returns on its own

### 5. Secure input awareness

- Secure Event Input only suppresses event delivery and has nothing to do with tap enablement (measured)
- The watchdog first tries re-enabling regardless of SEI, and looks at `IsSecureEventInputEnabled()` only after that fails
- `Status.secureInput` means "re-enable failed + SEI observed at the same time", and is a display subdivision of `.failed` (menu bar `lock.square`). It is not a judgement of the cause but a less alarming display ([20260726_secure-input-delivery-only-revive-first.md](../../decisions/references/20260726_secure-input-delivery-only-revive-first.md))

Menu bar glyph priority (`AppState.menuBarGlyph`; derived values follow the same ladder):

| Rank | State | Glyph |
|---|---|---|
| 1 | Tap broken | `square.dashed` |
| 2 | Master toggle off | `square.slash` |
| 3 | Disabled for the app | `minus.square` |
| 4 | Secure Input | `lock.square` |
| 5 | Otherwise | Mode glyph |

- A broader state beats a narrower one, and user intent (permanent) beats the OS's temporary suppression
- The display check for per-app disabled uses `FrontmostAppGate.lastNonSelfBundleID`, and the gate check uses `frontmostBundleID` — separate axes ([profiles-and-config.md](profiles-and-config.md))
- Fill is the "are keys blocked" axis, so `minus.square`, a pass-through state, is unfilled

> **why:** `square.slash` is not reused for per-app off. Global off (the menu bar toggle) and off for this app (`config.yaml`, 'Disable for This App') are undone differently.

### 6. Tap auto-recovery watchdog

- The callback's `tapDisabledBy*` re-enabling is powerless against a full stop or a long stall. A background timer polls `CGEventTapIsEnabled()` every 2 seconds and turns back on a tap left dead after the stop or stall clears
- Re-enabling is held off "during" a stall (stall gate — the tick is skipped when the previous status hop has not been consumed). A tap revived during a stall only holds keys without being able to handle them
- The status hop is FIFO (`main.async`). The final disable on toggle off is posted behind the watchdog serial queue, sealing off contention with an in-flight tick

### 7. Execution abort latch

```mermaid
flowchart LR
    U["New user input<br/>handleKeyDown"] -->|invalidate| L["ExecutionAbortLatch<br/>(generation counter)"]
    O["Master toggle off<br/>start of didSet"] -->|invalidate| L
    K["Kill switch<br/>start of triggerKillSwitch"] -->|invalidate| L
    S["sink: beginRun() at dispatch time<br/>(tap callback thread)"] -->|take generation| L
    A["Adapter chunk loop<br/>(post queue)"] -.->|"isCurrent(run)"| L
```

- Invalidation only raises the generation, and there is no release API — a new run pushes out the previous one, so there is structurally no failure where a missed release holds things forever. The owner is the controller, and it is injected into the post sink factory
- `beginRun()` must be called outside the post queue (on the tap callback thread). Inside the queue, the generation would only rise after the burst already running had finished
- It is consumed by the adapter's chunked posting: it posts 8 keystrokes (16 events) at a time and also defers `CGEvent` creation per chunk. The first chunk goes out without delay, and from the second chunk on there is a 2ms gap. Both values are dogfooding tuning values
- The abort re-check comes after each chunk's pacing, right before posting. Before the pacing, an invalidation arriving during the pacing sleep would be missed, causing an ordering inversion one chunk wide. What remains is only the in-flight tail (≤1 stroke) already being posted at the moment of invalidation (accepted)

> **why:** The delay is what makes aborting possible. `CGEvent.post` only queues delivery and returns immediately, so without the gap nothing remains to cut. Why a generation counter was chosen and a Bool latch and `DispatchWorkItem.cancel()` were rejected is in the `ExecutionAbortLatch` comment.

### 8. Interception master toggle

- It is the menu bar's `isInterceptionEnabled`. Off releases the stream with `tapEnable(false)` (keeping the port) and also does the engine Insert reset + stopping the watchdog + the callback re-enable gate
- Returning to on is one pre-emptive `tapEnable(true)`. `Status.running` means "tap installed and healthy" and is orthogonal to on/off

> **why:** Merely passing through would still make every key round-trip through the callback even when the app misbehaves. Off actually cuts that round trip.

## Execution wiring and failure reporting

```mermaid
flowchart LR
    CB["Tap callback<br/>.replace — swallow the original"] --> SK["Execution sink<br/>(reportFailure:)"]
    SK --> KA["KeyboardAdapter<br/>(reportExecutionFailure:now:)<br/>serial post queue"]
    KA --> EX["ActionExecutor"]
    KA --> AW["AXWriter"]
    KA -->|AX write result| FX["axWriteEffects(bundleID:)<br/>lives for one execute"]
    FX -->|"report(at:)"| H["Controller closure<br/>main.async hop"]
    H --> R["reportExecutionFailure(at:)"]
```

- Creating and posting a `CGEvent` must happen in the same context (the serial post queue). The controller only knows the single sink closure, and that closure is the owner and lifetime of the queue
- Only the execution abort latch is owned by the controller and injected into the sink factory. The sink takes a generation on every dispatch and passes it to the adapter as an abort query closure, so the `dispatchActions` signature stays the same
- The default sink and the app gate are swapped for harmless ones under XCTest. Left as they are, tests would inject real keys into the machine, or in a terminal of a disabled app (Ghostty) the gate would turn on and flip the decision tests
- The execution scope is the whole v1 vocabulary. Only what the mappers return `nil` for (aw, quote and bracket-pair objects — common to both paths, and the `V`→`v` switch when its condition is not met) is an unsupported skip + DEBUG log. The gate before posting has two axes: element filtering and the non-QWERTY layout guard ([keyboard-adapter.md](keyboard-adapter.md))
- Scroll repetition is clamped to 33 by the engine. It is the only vocabulary that amplifies into dozens of strokes per action, and so it would get around the 1,000 clamp (reasons in the engine's `maxScrollCount` comment)
- The first real-call report path is on the `AXWriter` side. The Keyboard post path returns no errors, so it does not report. Classification is a default-deny whitelist. Only `.failure` is actually reported; `.illegalArgument` and `.cannotComplete` are settled as observation and contention skips ([ax-adapter.md](ax-adapter.md))
- There is no keyboard fallback on failure, and the first failure skips the rest of the execute entirely (a structural guarantee of a single report). `AXWriteEffects` is the only place that turns classification results into reports, summary logs and dedicated buckets. Reports fold to once per instance
- The failure time is captured on the post queue and passed as `at:`. The auto demotion signal (`noteAutoAXUnavailable`) uses the same wiring

> **why:** When hops land in a clump after a main stall, counting by landing time causes false trips. Related decision: [20260813_ax-write-failure-whitelist-no-fallback-axes.md](../../decisions/references/20260813_ax-write-failure-whitelist-no-fallback-axes.md)

**Stale selection risk**: when the engine receives an escape combo in Visual, it drops into passthrough + Insert without `clearSelection`. The decision is exclusive, so a leftover on-screen selection is accepted ([20260723_visual-output-contract.md](../../decisions/references/20260723_visual-output-contract.md), [20260813_normal-cancel-escape-modifier-policy.md](../../decisions/references/20260813_normal-cancel-escape-modifier-policy.md)). So a live selection can carry over into Normal, and Normal `x` (`Shift-→, Cmd-X`) cuts that whole selection (a mouse selection takes the same path). Atomic group ② below came from this.

## Observation log level policy

- Every observation meant for after-the-fact reading is at `.notice` (default — persisted to disk). macOS keeps `.info` only in memory and then drops it, so `log show` cannot retrieve it. Retrieve with `log show --predicate 'subsystem == "dev.pilyang.VimAction"'` (the default level is enough); live, `log stream --level debug`
- AX summary logs have a level per class, and the per-class level is the contract (the summary table in `AXWriteEffects` — `.failure` kinds = error, observation data = always on, skip kinds = DEBUG)
- Always-on observation buckets: the `.illegalArgument` summary, read-back verification mismatches, and guard-mismatch skips right before delegation in AX-pinned Visual sessions (with the bundle ID — the data for judging "if guard mismatches are frequent, revisit convergence polling". The guard's read-failure skips are DEBUG)
- The four release survival observations of the auto probe (verdict transition, auto-originated `.axUnavailable` summary, demotion, probe completion) are in [auto-strategy-probe.md](auto-strategy-probe.md)

> **why:** The point is to keep them on ordinary users' machines too, so a support flow can retrieve them with one `log show` line. A persistent `log config` setting (it would stay only on the dogfooding machine) and promotion to `.error` (polluting the error channel) were rejected. Persisting them is harmless thanks to the type contract (`AXTrustProbeSignals`) under which probe signals are only Bools + the bundle ID.

## Invariants and constraints

- The synchronous part of the tap callback is limited to "translation + the pure engine step + reading the cached context". The OS tap timeout is independent of the callback thread, so tap survival is protected by this invariant, not by thread placement ([20260725_tap-main-runloop-and-callback-light.md](../../decisions/references/20260725_tap-main-runloop-and-callback-light.md))
- Event posting always goes through `ActionExecutor` — "one path per primitive" is the common rule, and a bypass path would make the marker invariant unauditable
- `ActionExecutor` and `SyntheticEventMarker` are thread-free types (type-level `nonisolated`, with `ActionExecutor` explicitly `Sendable`). Posting happens on a serial queue outside the callback, and marker reading happens both in the main tap callback and on the kill tap's dedicated thread. The post closure contract is `@Sendable (CGEvent) -> Void`
- A synthetic `CGEvent` is created in the very context (the serial queue) that calls `post` — `CGEvent` is not `Sendable`. If a workaround (`nonisolated(unsafe)`) ever becomes necessary, that is the time to revisit this contract
- A synthetic event without a marker does not exist. Leaving out the marker makes the tap reinterpret its own output, which is an infinite loop. The marker check is the top-priority check in `handleKeyDown` — ahead of every state guard
- The failsafe tap does not share a lifecycle with the main tap. It stays alive regardless of the main tap being off, failed or reinstalled, and is only cleaned up at app exit
- The kill tap callback does not assume main isolation. All state shared with main (the tap port, the kill request latch) goes through locks (`TapPortBox`, `OSAllocatedUnfairLock`)
- While the kill request latch is set, nobody revives the tap — both callback re-enabling and watchdog ticks are gated by it
- Invalidating the execution abort latch comes after the marker guard. Placed before it, the synthetic events we post would cut off their own burst (a silent failure that always dies after the first chunk)
- Execution abort does not distinguish decision kinds. passthrough, swallow and replace all discard the remainder — the evidence is an ordering inversion where passthrough typing during a burst corrupted the document

Chunk boundaries fall only between atomic groups:

| Group | What it binds | If split |
|---|---|---|
| ① | The whole sequence of one action | A destructive run that only makes the selection and never sends `Cmd-X` |
| ② | `.edit(_, .selection)` and the `clearSelection` that follows (decided at action entry) | A live selection carries over into Normal |
| ③ | The `prefix + first Cmd-V` of `.paste` | Only the caret moves, with no paste |
| ④ | The hybrid's `AX prefix write (and read-back verification) + first post group` | The selection written by AX stays on screen |

- The latch query for ④ only goes up to right before the prefix write. The same holds for `.openLine` and `.paste`, whose prefix is only a caret move — splitting per action would turn ④ into a table, and all it would gain is one stroke's worth of responsiveness
- What ④ covers goes up to the first group. From the second group of a multi-group hybrid (`.paste`) on, it has the same shape as ③
- Only `.paste` is split inside an action. It is the only action whose count multiplies, so the mapper (`pasteStrokeGroups`) emits the groups directly. For other actions, the adapter wraps a flat `[KeyStroke]?` in a single group
