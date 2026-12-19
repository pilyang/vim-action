---
last-verified: 2026-12-13
paths:
  - VimAction/AXWriter.swift
  - VimAction/AXWriteEffects.swift
  - VimAction/AXWriteOutcome.swift
  - VimAction/FocusedTextOffsets.swift
  - VimAction/AXElementSnapshot.swift
---

# Accessibility adapter

## Flow

```mermaid
flowchart TD
    A["VimAction"] --> U{"usesAXWrite<br/>(the single check of the delegation table)"}
    U -->|no| K["keyboard mapping (.groups)"]
    U -->|yes| R["element and window reads<br/>AXElementSnapshot → AXWindowSnapshot(4096)"]
    R -->|element or read failure| X[".axUnavailable<br/>skip + fold the rest of execute"]
    R --> O{"FocusedTextOffsets"}
    O -->|.invalid| S["honest skip"]
    O -->|.unproven| K
    O -->|range| P{"any delegated part?"}
    P -->|none| AX[".ax — AXWriter write"]
    P -->|some| H[".hybrid — prefix write → read-back verification → post delegated groups"]
```

The AX path is not a separate adapter type but a sibling case inside the single execution driver of `KeyboardAdapter`. Its place in dispatch and the auto verdict are in [strategy-dispatch.md](strategy-dispatch.md) and [auto-strategy-probe.md](auto-strategy-probe.md), the window read primitives in [focus-and-dispatch-reads.md](focus-and-dispatch-reads.md), and the keyboard refinement after an `.unproven` delegation in [keyboard-adapter.md](keyboard-adapter.md).

## Write channel — `AXWriter`

- The only means of execution is a range or caret write to `AXSelectedTextRange`. Text writes (`AXSelectedText`) are not used
- `AXWriter` is the only caller of `AXUIElementSetAttributeValue`. Its seam is `@Sendable (AXUIElement, String, CFTypeRef) -> AXError`, and it returns the `AXError` raw
- It takes the element as an `AXUIElement`, not a pid, and the element always comes from `AXRead.focusedElement` — the 50ms messaging timeout is inherited by writes too
- The element is read lazily once per action and memoized (`AXElementSnapshot`), and the window read (`AXWindowSnapshot`) also takes that element, not a pid
- Read, computation and write run synchronously on the same element handle and the same post queue, so keyboard's "stale read" problem does not exist here

> **why:** Rich clipboard contents and the app's undo registration survive only when the app itself fills the clipboard (`Cmd-X`/`Cmd-C`) ([20260809_ax-writes-position-delegates-commands.md](../../decisions/references/20260809_ax-writes-position-delegates-commands.md)). Auditability comes from "one owner per primitive". `ActionExecutor` exists for the marker, and AX writes never come back to the tap and have no notion of a marker, so they do not go there ([reentrancy-and-safety.md](reentrancy-and-safety.md) invariant 1). Using the same element handle means that when focus moves between the read and the write, the write does not land on the wrong element.

## Delegation table

Skeleton rule: the command mapper family is delegated; the motion, edit and Visual mapper families are AX writes.

| Action | Execution |
|---|---|
| `.move` (except `j`/`k`, including the two append forms) | AX caret write |
| `.move(.lineUp/.lineDown)` | Delegated — assigning an offset loses the desired column |
| `.edit`, all ranges | Hybrid — AX range selection (after read-back verification) + one delegated `Cmd-X`/`Cmd-C` stroke. The yank collapse is a `←` in the same post stream |
| The four Visual actions | AX range write |
| `.clearSelection` | Posted `←` — an AX caret write always overtakes the preceding posted `Cmd-C` and makes an empty copy (measured). A `←` on an exactly selected range lands at the range start |
| `.openLine` | Hybrid — AX position prefix (logical line end/start) + delegated `Return` (`O` is `Return, ↑`). The `.textField` gate sits in the delegated part |
| `.paste` | Hybrid — AX position prefix + delegated `Cmd-V`×count. A linewise paste after the last line is a caret at the document end + the atomic group `[Return, Cmd-V]` (a deviation of one trailing newline accepted) |
| `.undo`/`.redo`, `.scroll` | Delegated — AX has no matching primitive |
| quote/pair objects | Unsupported on both sides (parity) |
| Family `.nonText`/`.unresolved` | Every action demoted to keyboard — AX assignment presumes a text element |

- The `Return` that `p` synthesizes on the last line passes the same two gates as `o`/`O` (family `.textField`, profile `open_line: disabled`). If caught, it is demoted to delegation and the result is the existing `P` regression. The line of defense is `CommandKeyMapper.pasteDelegatedGroups`
- If the profile's `motions:` holds a motion the action names, the action takes the keyboard path (the four-clause check is in [strategy-dispatch.md](strategy-dispatch.md))

## Hybrid rules

- Hybrid and delegation are all-or-nothing per action. The order is always "synchronous AX write → post"; the reverse is forbidden
- There is no abort query between the prefix write (and its read-back verification) and the first posted group — atomic group ④ ([reentrancy-and-safety.md](reentrancy-and-safety.md))
- An `.unproven` edit delegation hands the `FocusedText` of the 4096 window it already read straight to the keyboard refinement — one action reads the window only once
- The AX prefix is not a synthetic event, so it is not subject to pacing. The non-QWERTY gate and substitution apply only to the delegated rows

Prefix failure splits along three axes:

| Axis | When | Handling |
|---|---|---|
| Offset proof failure (`.unproven`) | Before the write | The whole action is delegated to keyboard — a bare `Cmd-V`/`Return` alone is never sent |
| Element or read failure | Before the write | `.axUnavailable` skip + fold the rest of execute |
| Non-`.success` after the write, or verification failure | After the write | No fallback — no-op + fold the rest of execute |

> **why:** Rereading the 256 window on a delegation fall-through doubles the round trips (about 7ms in Notion), and the 4096 window is a superset of the 256 one, so the predicates give the same answer.

## Read-back verification

- Before the delegated groups are posted, the prefix landing is checked. This applies to every hybrid (insertions included)
- The reread is a light read of `AXSelectedTextRange` alone. The `AXWindowSnapshot` memo (the value before the write) is not reused
- It polls until the value matches the written range: interval `readbackPollInterval` 2ms, cap `readbackVerifyTimeout` 40ms (dogfooding tuning values)
- Reaching the cap = verification failure = no-op skip + abort the rest of execute. It is not reported; it is left as an always-on `.notice` (with the bundle ID) in a dedicated bucket
- The only thing not verified is an `.ax` caret motion with no post after it
- A write into the middle of a surrogate pair is not caught, because the written value == the read value. The only line of defense on that axis is the grapheme boundary invariant

> **why:** Notion applies a write only about 10ms after `.success` (measured). What makes "write → post" safe is not a structural guarantee but the latency margin (about 10ms < about 25ms for the post to be consumed) and this verification. Related decision: [20260809_ax-writes-position-delegates-commands.md](../../decisions/references/20260809_ax-writes-position-delegates-commands.md)

## Offset computation — `FocusedTextOffsets`

- It is a pure-function layer, not an extension of `FocusedTextAnalysis`. The `RunClass` differs — Analysis puts non-ASCII in `other` (the give-up direction), Offsets puts it in `keyword` (so CJK `w`/`diw` work)
- The UTF-16 plumbing shares `offsetInWindow`, but the scan unit is `Character` (grapheme cluster). Results always sit on cluster boundaries, and `\r\n` is one `Character`, so no stray `\r` appears. If the caret is not on a boundary or sits on a live selection, nothing is proven (only the Visual extensions take that selection as input)
- The input window radius is the AX-only `FocusedTextReader.axWindowRadius`, 4096 UTF-16. The keyboard path stays at 256
- The return has three states: `.invalid` (invalid in Vim → skip) / range (→ AX write) / `.unproven` (→ keyboard delegation)

| Function | Covers | Returns |
|---|---|---|
| `caretTarget(for:in:)` | `.move` motion target | `Target` |
| `editSpan(for:range:in:)` | `.edit`, all ranges — `.motion`, `.line`, `.linewiseMotion`, `iw`, including the `cw` retarget | `Span` |
| `openLineInsertion(above:in:)` | `o` (line end) / `O` (line start) | `Insertion` |
| `pasteInsertion(before:wise:in:)` | `p`/`P` insertion point + the last-line branch | `Insertion` |
| `visualEntrySelection(linewise:in:)` | `v` (one character at the caret) / `V` (logical line + terminator) | `Selection` |
| `visualExtendSelection(for:anchor:in:)` | `extendSelection` — anchor + focus end | `Selection` |
| `visualSwitchSelection(toLinewise:anchor:in:)` | `v`↔`V` switch — both directions | `Selection` |

- `Target` and `Span` are isomorphic three-state types and fold "target == current" into `.invalid`. `Insertion` has no `.invalid` — `o` at the line end is valid while target == caret
- `Insertion.appendingLine` is the instruction to synthesize `Return` for a linewise `p` on the last line. The condition is a last line with no trailing newline; if the caret is after the trailing newline (an empty last line), it is `.at`
- `editSpan` is the single entry point for `(op, range)` because the `cw` retarget must happen exactly once, at the same place as `EditKeyMapper.retargeted`
- The three Visual functions take the whole `VisualAnchorState` and return a `Selection` (range + new logical anchor + new desired column). `side` and `pinnedEnd` are derived in one place, `VisualAnchorState.moved(to:anchor:column:)`
- `.selection`, `aw` and quote/pair are `.unproven`, and so are edits and insertions on a live selection

> **why:** If `Insertion` were the same type as `Span`, `o` would die silently the moment the helper that folds "target == current" was reused. If Visual returned only a range, a switch (the new anchor of a backward-form `v`→`V` is in the middle of the range) could not build the next state.

## Semantics of the computed values

The target is exactly the caret position keyboard aims at, and where the refinement table is silent it is the exact Vim value. Where it differs from Vim and why: [20260810_ax-offset-semantics-caret-model-vim-exact.md](../../decisions/references/20260810_ax-offset-semantics-caret-model-vim-exact.md).

| Position | Value |
|---|---|
| `e` / `$`, `A` / `gg` / `G` | After the last character of the word / caret at line end / 0 / `characterCount` |
| Word boundaries, `^` | Vim semantics based on `RunClass`; the first non-blank computed directly |
| `.invalid` | Only where Vim itself is a no-op — `h` at line start, `l` at line end, `b` at document start, `w`/`e` at document end, target == current caret |
| `dw` on the last word of a line | Does not cross the newline. Trailing blanks run to the line end; the count clamp applies only to the last step |
| linewise count | Clamped. Invalid only when the motion part is 0 lines (`dj` and `2dd` on the last line, `dk` on the first line) — diverging from the keyboard refinement table at count 2 or more is intended |
| `iw` | The whole run of two or more blanks or punctuation characters |
| linewise delete/yank on the last line | `[line start, document end)` — the preceding newline is not absorbed, so one empty line remains (the same answer as keyboard) |
| linewise unit | Logical line — `dd` in a soft-wrapped paragraph deletes the whole logical line (`dj` ≠ `d`+`j`) |
| Visual entry | Never invalid — if there is no character to take, it is demoted to `.unproven` |
| charwise extension | Apply the motion on the focus character (selection end −1 in the forward form), then `[min, max+1)`. `e` is the only one that does not add the inclusive character — when `$`, `l` or `j` stop on a terminator, they take the newline too |
| Visual `j`/`k` | Not delegated. A `V` session has no column; charwise tracks `VisualAnchorState.desiredColumn` — focus = line start + `min(desired column, line length)` |
| Desired column update | Updated by every horizontal motion, inherited by `j`/`k`, the `lineEndColumn` sentinel after `$`, honest skip when the column is unknown (after `gg`/`G`) |
| `v`↔`V` switch | Exact in both directions — `V` entry reads the original caret as an exact value, so the column is a subtraction. Keyboard's cap of 32 and pacing are not needed |

- Line terminators are `\r\n`, `\n`, `\r` and U+2028/2029. The boundary invariants (`location ≥ 0`, `upperBound ≤ characterCount`) are pinned by pure-function tests
- `dgg`/`dG` need only two end points, so they do not depend on document size. Parameterized attributes (`AXLineForIndex`/`AXRangeForLine`) have display-line semantics and are not used

## Failure handling

Classification (`AXWriteOutcome.classify` — a pure function from 16 `AXError` codes to 7 classes) and effect execution (`AXWriteEffects` — reports, summary logs, buckets; lives for one execute) are separate.

| Class | `AXError` | Effect |
|---|---|---|
| `.failure` | `.failure` | Failure report (`reportExecutionFailure`) |
| `.illegalArgument` | `.illegalArgument` | Observation only — always-on summary log, with the bundle ID |
| `.unsupportedSkip` | `.attributeUnsupported` `.notImplemented` `.parameterizedAttributeUnsupported` `.noValue` | Unsupported skip |
| `.contentionSkip` | `.invalidUIElement` `.cannotComplete` | Contention skip |
| `.apiDisabled` | `.apiDisabled` | Not reported — owned by the permission monitor, error log |
| `.unexpected` | The 6 unreachable codes, `@unknown default` | Skip without a report + error log |

- A failure after a write attempt has no keyboard fallback, and the abort rule is everything except `.success`. A failure before the write (focused element not exposed, window read failure) is skipped as `Mapping.axUnavailable` and folds the rest of execute — a separate axis from `.unproven`
- Failing the pre-write boundary check (`AXWriteOutcome.provenWriteRange`) signals that our computation is off, so it is an immediate error log + skip. It is not a report
- The report seam is adapter injection (`KeyboardAdapter(reportExecutionFailure:now:)` → `axWriteEffects(bundleID:)`), and the failure time is captured on the post queue. Log levels and wiring: [reentrancy-and-safety.md](reentrancy-and-safety.md)

> **why:** If classification also logged, the table could not be pinned by tests. `.cannotComplete` cannot be told apart from "success + lost reply", so a rerun could delete twice, and an automatic trip persists. Related decision: [20260813_ax-write-failure-whitelist-no-fallback-axes.md](../../decisions/references/20260813_ax-write-failure-whitelist-no-fallback-axes.md)

## Driver wiring

- The single execution driver shares the execute loop (abort latch, snapshots, summary log), the three gates and the side effects with keyboard, and `Mapping` gains `.ax` (write plan) and `.hybrid` (prefix range + delegated groups) as sibling cases
- The associated value of `.hybrid` is `(NSRange, [[KeyStroke]], paced: Bool)`, the same shape as `.groups`. Only the first group is atomic; from the second on, they fall through to the same chunking and pacing loop as `.groups`
- The only action with several groups is `.paste` (`1000p` = 1,000 `Cmd-V` strokes). `paced` is `true` only for `.paste`, and it takes effect only in the `[Return, Cmd-V]` group
- That `.ax` has no `paced:` is part of the contract too — AX writes have no drop mode
- In a hybrid, `recordEditWise` is called not at mapping time but after the actual post, at a single point regardless of action. The function itself starts with an `.edit` guard
- For `.paste`, `pasteWise.resolve()` runs before the mapper — it is a pure lookup, and the wise decides both the prefix insertion point and the shape of the delegated groups

- `.ax` processing order: ① `sealOrder` → `flush()` (first empties the unposted delegated events of the same execute) → ② abort latch query → ③ element, read, `provenWriteRange` → ④ write, `effects.apply` → ⑤ return if not `.success`
- `.hybrid` adds two steps: between ③ and ④, creating the delegated groups' CGEvents (if they cannot be created, the prefix write is not made); after ④, read-back verification
- The first group is posted straight through `executor.post` without a latch query (`postSpaced` for a paced group of two or more strokes). `flush()` calls `isCurrent()`, so it must not be used on this path
- In both cases ① and ④ share the same functions — the audit path must never change on one side only
- The latch is queried between actions + right before a destructive post. One `AXWriteEffects` is made on entering execute, and `defer { logSummary() }` covers the abort path too
- The reverse consumption order ("post → AX write") must be unreachable. If the premise breaks, a DEBUG audit log `소비 순서 미보장` ("consumption order not guaranteed") is left

> **why:** A post returns once delivery is scheduled, while an AX write is synchronous, so writing with unposted events pending reverses the on-screen order relative to the action order. There is no hybrid-only post loop so that the chunking and pacing rules stay in one place.

## Visual session path pinning

- If entry (`beginSelection`) is proven, the whole session is AX; otherwise the whole session is keyboard (the re-anchor machinery)
- A failure mid-session is an honest skip for that action only. `.unproven` is also a skip, not a delegation; only element or read failure is `.axUnavailable` (folding the rest)
- The pin (`VisualAnchorTracker.sessionPath`) is written only when entry is confirmed and is not cleared when the state is discarded. In an AX session whose verification broke, every extension and switch is skipped until re-entry
- `clearSelection` (posted `←`) works as it is, and `.edit(_, .selection)` (delegated) goes through one selection re-verification right before delegation
- `extendSelection` for a motion that has a profile `motions:` entry is an honest skip in an AX session
- Both paths share `VisualAnchorTracker`. AX fills even `side` and `pinnedEnd` with exact values, and does not track the focus line distance, leaving it unknown
- Self-verification is one-sided in AX too (anchor-side end + pid + non-empty), and a focus-end mismatch only leaves a DEBUG log
- The confirmation side effects (applying the state, pinning the path, the session wise note) are one function, `confirmVisual`. For delegation it runs when the mapping is settled, for AX when the write's `.success` is confirmed; the real line of defense is the self-verification in the next action's read
- The re-verification guard before delegation sits at the very top of the `.edit` branch of `mapping` (before `recordEditWise`). Its criterion is `visualAnchor.sessionPath == .accessibility`, not the effective strategy, so it fires even after a runtime demotion
- The guard reads through the action's lazy widened-window read (on the AX path the memo is shared, so 0 extra round trips), and its predicate reuses `validated(against:processID:)`
- Read failure = honest skip (state kept, DEBUG log). Mismatch = state discarded (the pin survives) + honest skip (always-on `.notice` + bundle ID)
- A session whose state was discarded cannot be re-verified, so it is skipped too. Keyboard sessions are outside the guard

> **why:** Polling for convergence on every Visual AX range write (up to 40ms per extension) was rejected, because one guard right before a destructive action is enough. Revisit if guard-mismatch `.notice`s become frequent. Making auto the default brings in apps without a user opt-in, so the risk budget of the explicit-accessibility days ("the user asked for it") no longer holds.

> **why:** After AX writes a range, the app treats the range start as the anchor, and Visual `.ax` has no read-back verification even when the app clamps the range. A stateless sequence on top of that has no defined destructive direction. Notion reports a selection across blocks as `[0,0)`, so AX Visual cannot leave a block, and Notion is on the auto deny list ([auto-strategy-probe.md](auto-strategy-probe.md)). Related decision: [20260810_ax-visual-session-path-pinned-no-stateless-fallback.md](../../decisions/references/20260810_ax-visual-session-path-pinned-no-stateless-fallback.md)

## Invariants and constraints

- AX writes go through `AXWriter` alone, and the element comes via `AXRead.focusedElement` — the single 50ms constant is inherited by writes too
- The order "synchronous AX write → post" is fixed; the reverse is forbidden. A hybrid prefix + the first posted group is atomic
- No keyboard fallback for a failure after a write attempt. The abort rule is everything except `.success`
- A Visual session pins its path at entry — no stateless fallback mid-session, and the pin outlives a discarded state
- "Reads are the basis for branching" (a keyboard invariant) does not apply to the AX path — reads and writes are synchronous on the same queue, so there is no stale-read window, and the offset is the means of execution itself
- Computed offsets always sit on grapheme boundaries. That is the only line of defense against a write into the middle of a surrogate pair
