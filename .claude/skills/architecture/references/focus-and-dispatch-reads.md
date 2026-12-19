---
last-verified: 2026-12-14
paths:
  - VimAction/FocusedElementResolver.swift
  - VimAction/FocusedTextReader.swift
  - VimAction/FocusedTextAnalysis.swift
  - VimAction/AXRead.swift
  - VimAction/ViewportReader.swift
---

# Focus resolver and AX reads on the dispatch path

AX reads come in two branches. The element family comes from a notification-driven cache, and offsets around the caret come from a lazy window read on the post queue — the callback stays light, and the offsets are the values from just before execution.

## Flow

```mermaid
flowchart LR
    N1["NSWorkspace app activation"] --> RQ
    N2["AXObserver<br/>focused element change"] --> RQ
    RQ["Resolver-only serial queue<br/>AX reads (receives only the pid)"] --> C["@MainActor family cache<br/>family · observedProcessID"]
    C --> CB["Tap callback: reads the cache only"]
    CB --> DC["DispatchContext<br/>family · processID (at key input time)"]
    DC --> PQ["Serial post queue<br/>KeyboardAdapter.execute"]
    PQ --> S["FocusedTextSnapshot (per action)<br/>ViewportSnapshot (per execute)"]
    S -->|"on first ask"| R["AXRead → window read"]
```

> **why:** The callback and main never call AX — the first contact with an app takes ~20ms and a warm Notion `selectedRange` takes up to 16ms, so doing it in the callback would delay key delivery. The family is only consistent as the value at key input time, while the selected range is only accurate as the value just before execution, because earlier actions in a burst move the caret. Related decision: [20260802_ax-reads-off-main-50ms-timeout.md](../../decisions/references/20260802_ax-reads-off-main-50ms-timeout.md)

## Focus resolver — `FocusedElementResolver`

- A `@MainActor` cache. It does not re-detect through AX on every key input. The callback reads the family at `.replace` time and carries it in the dispatch payload
- Two refresh triggers: `NSWorkspace` app activation (switches the observer over to the new app) and the `AXObserver`'s `kAXFocusedUIElementChangedNotification` (its run-loop source is main). The latter also catches focus moves inside an app. Whether this notification-refreshed cache alone is enough is revisited when the `per_element` (per-element strategy) schema arrives
- AX calls happen only on the dedicated serial queue. The only value handed to the queue is a `pid_t` — the non-`Sendable` `AXUIElement` never crosses isolation
- At the moment of an app switch the cache resets to `.unresolved` immediately. A read that lands late is discarded by a token comparison. If the pid is `nil`, `.textArea` is final
- `selectedRange` is not cached — it changes on every key. Dispatch-path reads handle it

Family resolution (the pure function `family(role:subrole:exposesSelectedTextRange:)`):

| Report | Family |
|---|---|
| No focused element / attribute name list lookup fails | `.textArea` (fallback) |
| No `AXSelectedTextRange` in the name list | `.nonText` |
| Present + role `AXTextField` or subrole `AXSearchField`/`AXSecureTextField` | `.textField` |
| Present + anything else (including no role or an unknown role) | `.textArea` |

- The discriminator is membership in the `AXUIElementCopyAttributeNames` list. A value lookup returns `.success` even for non-text elements, so it cannot discriminate
- Holding on to the previous app's family would kill editing entirely right after moving from Finder (`.nonText`) to an editor. That is why the reset is immediate

> **why:** role cannot discriminate, because a Finder list and an Electron editing area are both `AXGroup`. Falling back to `.textArea` when unknown avoids killing the Vim layer in apps with poor AX, and `.unresolved` only right after a switch comes from measuring `Cmd-Z` reaching Finder within a 15–20ms window. Related decision: [20260801_element-family-resolution.md](../../decisions/references/20260801_element-family-resolution.md)

### Window notifications for the indicator

- The same `AXObserver` registers `kAXWindowMovedNotification` and `kAXWindowResizedNotification` **on the app element** — they are delivered for every window of that app, so no per-window re-registration is needed
- Registration comes **after** the focused element registration and continues even if it fails (`.notice`). Key dispatch depends on the family registration, so it must not be lost because of a decorative overlay
- The C callback branches on the notification name: window move and resize call only the `onFocusGeometryChanged` hook and do not re-read the family. The default for an unknown name is "both"
- The hook is also called unconditionally from the app activation notification closure. `attach(to:)` returns early when the pid is the same, so coming back to the same app after its window moved is only covered there
- The resolver only announces "the geometry changed". What to draw is the consumer's job ([mode-indicator-overlay.md](mode-indicator-overlay.md))

> **why:** If every window drag put an AX round trip on the read queue, the family cache that queue feeds would fall behind. Defaulting an unknown name to "both" means whoever adds a notification later does not silently lose the family refresh.

## Dispatch-path reads — `FocusedTextReader`

For sequences that need exact offsets (word boundaries, boundary saturation, Visual anchors), it does synchronous AX reads **on the serial post queue**.

| Item | Contract |
|---|---|
| Lifetime | `KeyboardAdapter.execute` creates a new `FocusedTextSnapshot` **per action**. It reads on the first ask and remembers it for that action. **It remembers failures too** |
| Target | `DispatchContext.processID` — sourced from the resolver's `observedProcessID`. It pairs with the `family` from the same place, so the two cannot point at different apps. The `AXUIElement` is created on the queue |
| Primitives | `AXSelectedTextRange` + `AXNumberOfCharacters` + `AXStringForRange` (caret ±256, clamped to document bounds; when the selection is a range, outward from both ends) |
| Return | `FocusedText` — `selection`, `characterCount`, `window`, `windowRange`. Without `windowRange`, absolute↔relative offset conversion is impossible |
| Failure | A single `nil` regardless of stage or error code (no pid is the same) → fall back to the current stateless sequence. It is neither a skip nor an execution failure report (it does not trip the failure-burst auto-off tripwire) |

- For apps that do not expose the focused element (Slack, VS Code), the fallback is the regular path
- The reader is injected into the adapter — it is the seam through which golden tests feed read results without on-device AX
- `AXRead` alone owns the timeout and the focused element lookup. The code enforces that the resolver, dispatch reads, AX writes and the probe all use the same 50ms constant
- The viewport line count is a separate primitive, `ViewportReader` (its lifetime is once per execute — [keyboard-adapter.md](keyboard-adapter.md))

> **why:** Without remembering failures, an app that times out would pay the 50ms cap once per ask. Failures are folded into a single `nil` because the consumer has only one fallback, so telling them apart would serve no purpose.

## Derived queries — `FocusedTextAnalysis`

A `nonisolated` extension of `FocusedText`, in a file separate from the reads.

| Group | Queries |
|---|---|
| Offsets | `offsetInWindow` · `caretOffsetInWindow` (absolute ↔ relative within the window) |
| Caret boundaries | `isAtDocumentStart/End` · `isAtLineStart/End` · `charactersToLineEnd/Start` · `linesAboveCaret` · `isOnLastLine` · `provesNoWordStartAhead` · `isAtLineFirstNonBlank` |
| Word runs | `caretRunIsSingleCharacter` · `caretIsAtRunEnd` · `runClassBeforeLineEnd` |
| Selection (Visual anchor — consumer `VisualKeyMapper`) | `caretIsAtWordStart` · `provesCharacterAfterSelectionEnd` · `selectionEndIsAtLineStart` · `newlinesInsideSelection` · `newlineDistanceAfterSelectionStart/End` · `selectionEndCharactersToLineStart` · `selectionLastLineLength` |

- Anything that cannot be proven is `false`/`nil` = no refinement = the current sequence. That is why the name is `provesNoWordStartAhead`, not `hasWordStartAhead`
- Offsets are in UTF-16 units — `Character` indexing goes wrong toward "wrong refinement" in a window that contains emoji
- `isAtDocumentEnd` is `==`, not `>=`, and also requires circumstantial evidence that the window reaches the end of the document. In an app that misreports `AXNumberOfCharacters`, `>=` would swallow edit keys forever
- The line distance and line count queries are the same — if there is no newline in the window, they answer only in the direction where the document boundary was reached, and `nil` if it was not reached
- A word start is taken as "a non-blank after a blank (space, tab, newline)", narrower than macOS `Opt-→` — being narrow errs toward "assume there is one and give up refinement"

Word run queries are local predicates over **±1 character** around the caret that do not produce offsets:

| Run class | Range |
|---|---|
| `blank` | space, tab |
| `keyword` | ASCII alphanumerics and `_` |
| `punctuation` | other ASCII |
| `other` | all non-ASCII |

- A newline is a terminator that belongs to no run — putting it in a run would make `iw` at the end of a line delete the newline and merge lines
- Non-ASCII is `other` because it is counted as the same class as its neighbors and becomes a run of 2 or more characters, which makes it fall to the side that gives up refinement

> **why:** The refinement branch is a single `Shift-→`/`Shift-←` stroke independent of class, and the give-up branch is the current sequence with macOS semantics, so the run definition does not need to match macOS. Being a local predicate, it also has no problem with words cut off at the window edge.

## Consumption points

| Branch | Predicate | What it asks |
|---|---|---|
| `.edit` | `EditKeyMapper.consultsFocusedText(_:)` — a range predicate | all of `.motion` · `.linewiseMotion(.lineUp)` · `.linewiseMotion(.documentStart)` · `iw` |
| Visual session | Session predicate — per session action, for establishing and verifying the anchor | caret and selection |
| `.paste` | `pasteConsultsFocusedText` | charwise `p` only |
| `.scroll` | `scrollConsultsViewport` | the viewport line count from `ViewportReader` |

- Vocabulary that does not ask (motions, `P`, linewise paste, undo) makes 0 AX round trips. The range table stays in the mapper instead of being copied into the adapter
- `.line` (`dd`) and `.linewiseMotion(.lineDown)` (`dj`) deliberately do not ask — soft wrap is not resolved by this read ([20260803_keyboard-linewise-visual-lines-soft-wrap-accepted.md](../../decisions/references/20260803_keyboard-linewise-visual-lines-soft-wrap-accepted.md)), and the read cost (Notion ~7ms) multiplies by the number of actions
- The values read go into `EditKeyMapper.keyStrokes(..., text:)` to reassemble the sequence ([keyboard-adapter.md](keyboard-adapter.md) refinement table)
- The own log for `.skipped` stays in the `.edit` branch, which knows `op`, `range` and the action — there is no place for the decision and the log to diverge
- `recordEdit` is called only for `.groups`. An edit skipped as invalid leaves no paste unit memory either

## Invariants and constraints

- AX calls never enter the callback or the main thread — the resolver uses a dedicated queue, dispatch-path reads use the post queue. The messaging timeout is a single 50ms constant regardless of path, and it is a breaker that cuts off pathological stalls
- A full `AXValue` read is never put on the per-key path — its cost is proportional to document size
- The conservative direction of derived queries is uniform — a failed proof is always "no refinement", never "wrong refinement"
- Consumers: [keyboard-adapter.md](keyboard-adapter.md) (refinement, filtering), [ax-adapter.md](ax-adapter.md) (enlarged window 4096, `AXWindowSnapshot`). Tap survival invariants: [reentrancy-and-safety.md](reentrancy-and-safety.md)
