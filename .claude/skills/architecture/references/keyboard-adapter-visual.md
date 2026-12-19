---
last-verified: 2026-12-13
paths:
  - VimAction/VisualKeyMapper.swift
  - VimAction/VisualAnchor.swift
  - VimAction/KeyboardAdapter.swift
---

# Keyboard adapter — Visual sessions

`VisualKeyMapper` handles only the selection session (entry, extension, wise switch, exit). `.edit(op, .selection)`, which applies an operator to the selection, belongs to `EditKeyMapper` ([keyboard-adapter.md](keyboard-adapter.md)). The engine-side output contract is in [mode-engine.md](mode-engine.md), and sessions pinned to AX at entry are in [ax-adapter.md](ax-adapter.md).

> **why:** The placement of the anchor state, re-anchoring, self-verification, the stateless fallback and their rejected alternatives: [20260805_keyboard-visual-anchor-reanchor-stateless-fallback.md](../../decisions/references/20260805_keyboard-visual-anchor-reanchor-stateless-fallback.md)

## Flow

```mermaid
flowchart TD
    A["Visual action"] --> K{"kind"}
    K -->|beginSelection| E["read the caret right before posting<br/>.establishing (.none on failure)"]
    K -->|clearSelection| N[".none — discard without reading"]
    K -->|"extension, wise switch"| H{"state present?"}
    H -->|no| N2[".none — no read"]
    H -->|yes| R{"read"}
    R -->|failure| N3["only the focus line distance becomes unknown<br/>.none"]
    R -->|success| V{"self-verification"}
    V -->|mismatch| X["discard at once → .none"]
    V -->|pass| S[".session → refined"]
    S -->|.invalid| SK[".skipped"]
    S -->|.refined| P["refinement sequence, paced"]
    S -->|.unproven| F["stateless sequence"]
    E --> F
    N --> F
    N2 --> F
    N3 --> F
    X --> F
    P --> C["apply VisualAnchorUpdate when posted"]
    F --> C
```

## Anchor state — `VisualAnchorTracker`

- An injected collaborator of the same shape as `PasteWiseResolver`, owned solely by the serial post queue. It is shared with AX Visual sessions

| Field | Meaning |
|---|---|
| `anchor` | Logical anchor A — an absolute UTF-16 offset. For `v` the entry caret, for `V` the start of the anchor line |
| `wise` | charwise / linewise |
| `side` | Whether the anchor fixed in the app is the left end of A (`.left`, forward form `[A, F+1)`) or the right end (`.right`, backward form `[F, A+1)`) |
| `pinnedEnd` | Absolute offset of the app's anchor — the value self-verification compares against. In a linewise re-anchor it cannot be derived from A, so it is recorded at establishment and re-anchoring |
| `processID` | The target app at establishment |
| `originalCaret` | The caret right before the `V` entry sequence destroys it — the only source for restoring `V`→`v`, so `V` only |
| `focusLineDistance` | Signed distance from the anchor line to the focus line. Tracked only through exact motions (`j`/`k`); unknown (`nil`) after `gg`/`G` or a fallback extension |
| `desiredColumn` | Desired column for the AX path only. Always `nil` in a keyboard session |

- Establishment is the caret read right before `beginSelection` is posted. An entry that cannot prove a caret (length 0) or a line start (`V`) establishes nothing and only discards the old state — a new entry never leaves the old session behind
- Self-verification checks, on the read of every extension and switch, that the pid matches, the anchor-side end (`pinnedEnd`) matches and the selection is not empty. On a mismatch the state is discarded at once and the stateless sequence is used from that action on
- A read failure is not a discard trigger. Only that action falls back and the state stays, but the linewise focus line distance alone is narrowed to unknown (if a stale distance remained, `V`→`v` would reselect the wrong thing)

> **why:** Discarding on a read failure would demote the whole rest of the session to the fallback after one Notion timeout. If the fallback changes the screen in between, the self-verification of the next successful read catches it.

- The mapper returns the sequence and the state change (`VisualAnchorUpdate`) together. The adapter applies it only for posted (`.groups`) actions (the same rule as `recordEdit`; the only exception is the discard on a verification failure)
- It is applied when the mapping is settled (before posting), so the drop paths of an abort or a CGEvent creation failure discard the state — a re-anchor `.set` left out of step with the screen is the only place that would pass self-verification falsely

## Refinement — `VisualKeyMapper.refined`

- The return has three states: `.invalid` (proven no-post → `.skipped`) / `.refined` / `.unproven` (stateless delegation)
- A multi-stroke refinement sequence is posted alone with 5ms pacing between strokes (`VisualStrokes.paced`). The fallback path stays as it is, timing included ([20260831_stroke-pacing-scope.md](../../decisions/references/20260831_stroke-pacing-scope.md))

### ① Backward motion and direction changes re-anchor

- Collapse the selection to the end opposite the anchor with one stroke, then re-extend with position-relative strokes. In the backward form there is no +1 origin shift from the entry `Shift-→`, so successive backward motions are exact without correction

| Case | Sequence | Proof condition |
|---|---|---|
| charwise `h` (entry form) | `→` + `Shift-←`×2 | Selection length 1, anchor not at line start |
| charwise `l` (after the backward form reaches the anchor — the second `l` of `vhll`) | `←` + `Shift-→`×2 | Selection length 1, anchor not at line end |
| charwise `b` (entry form) | `→` + `Shift-Opt-←`, ×2 if the caret character is a word start | Selection length 1 |
| linewise `k` (forward form, d = 0) | `→` + `Shift-↑`×2 | Right end at a line start. On the first line, a proven no-post |
| linewise `j` (backward form, d = 0 — the second `j` of `Vkjj`) | `←` + `Shift-↓`×2 | Left end at a line start, the line below exists |
| linewise `gg` (forward form) | `←, ↓` + `Shift-Cmd-↑` | The anchor line's newline is inside the window. Holds even when d is unknown |
| `k` and `gg` on a last line without a newline | `→, Shift-Cmd-←` + extension | `isAtDocumentEnd` — without this variant the fallback becomes a crossing past the anchor |

- In the shrinking direction it sends the same single stroke as the fallback but keeps the distance at ±1. The fallback narrows the distance to unknown, so this difference is the lifeline of the conditional `V`→`v` support
- Extension and re-anchor update the distance only when the window proves it (the character after the selection end exists, whether the selection end is at a line start). This keeps the distance from drifting when document-boundary saturation leaves the screen unmoved

> **why:** When the anchor is at line start `h` is not re-anchored, and when it is at line end `l` is not. Vim's `h` and `l` do not cross lines, but a re-anchor would select the newline, and the following `d` would merge lines — a destructive regression.

### ② Charwise motions in a `V` session post nothing

- `h l w b e 0 ^ $` are `.skipped`. In Vim the range staying unchanged is the exact behaviour, and the desync failure mode is a harmless no-op
- That there is no column movement is an accepted deviation, and thanks to it the column approximation of ④ actually matches

### ③ `v`→`V` rounds the anchor side to the line too

- A re-anchor sets the anchor again at the line start (forward form `←, Cmd-←`) or after the line end (backward form `→, ↓, Cmd-←`), re-extends by the line distance (the number of newlines inside the selection — proven only when the selection fits in the window), and then fully re-establishes the state
- `originalCaret` is not kept. The column approximation of ④ holds only in a session entered with `V`
- A fallback `v`→`V` after a failed proof would pass self-verification falsely, so the state is discarded when it is posted

### ④ `V`→`v` only when both the original caret P and the line distance d are known

- It reselects with a position-relative sequence (of the form `collapse, →×column, Shift-↓×d, Shift-→`); if either is unknown, `nil` (honest skip)
- The window must prove that a character exists at the target column on the focus line. The forward form uses `selectionLastLineLength`; the backward form uses a line-start proof + a guard against leaving the anchor line
- Column and line distance are cut at a common cap of 32 (`reselectSpanClamp` — a paced group is atomic and has no internal abort, so a runaway is cut here)

> **why:** When the line is shorter than the column, the Vim cursor clamps onto the last character, while the macOS caret clamps after it (the newline offset). Reselecting as is would make the inclusive stroke pick up the newline, a superset in which `d` merges lines.

## Stateless fallback

| Action | Sequence |
|---|---|
| `v` entry | `Shift-→` (inclusive — the reason is in the `VisualKeyMapper.enterCharwise` comment) |
| `V` entry | `Cmd-←, Shift-↓` |
| `extendSelection` | `MotionKeyMapper.selectionStrokes(for:)` as is |
| `v`→`V` | `Shift-↓, Shift-Cmd-←` (focus line only) |
| `V`→`v` | `nil` |
| `clearSelection` | `←` |

- Sequences in the `.none` context are byte-identical to the stateless mapping. Refinement branches stand only in front of the stateless functions
- `extendSelection` is pure reuse of the motion mapping, so an improvement to the motion mapping propagates to edits and Visual at the same time
- Entry, wise switch and collapse are session mechanics, not motions, so they are literals that take no profile override. Overrides reach only `extendSelection` and the re-extension of a re-anchor
- The `←` of `clearSelection` owns the collapse. That is why a `.selection` yank sends only `Cmd-C`, and `EditKeyMapperTests` guards that `←` goes out only once in `[yank, clearSelection]`

> **why:** One `clearSelection` serves both the collapse after a yank (Vim: the range start) and the return on Esc (Vim: the active end), and the engine output does not tell them apart, so both were unified on the range start (left end). The position after a yank is where `p` lands, so it is the functional value, and it is the same rule as the Normal yank collapse. The caret deviation on Esc after a forward selection (non-destructive) is accepted.

- Fallback deviations are accepted: in a `V` session the anchor line is dropped (`Vkk`, `Vgg`) or the selection leaks into the next line (`Vl`, `Vw`, `V^`, `V$`), `vb` and `vh` give an empty selection, and `v`→`V` rounds only the focus line and repeated switches are not idempotent. This is the path of missing state, read failure and verification failure, and in Slack and VS Code it is always this path
- Anchor crossing (one motion passing the anchor in a single step) is an accepted edge on every path. Only the app knows the landing, so it cannot be judged before posting, and the existing behaviour is wrong in this case too, so nothing gets worse

## Invariants and constraints

- A new entry never leaves the old session. A failed establishment also discards
- State changes are kept only for posted actions, and the drop paths discard
- The re-anchor prefix is a constant single stroke, and the re-extension is proportional to the count and line distance. There are no strokes proportional to an absolute offset (a common keyboard invariant)
- The Visual mapper never returns an empty array either. With nothing to post it is `nil`; a no-post proven by refinement is `.skipped`, otherwise unsupported
