# keyboard Visual re-anchors from anchor state, and falls back to the stateless sequence when it cannot prove it

- **Decided**: 2026-08-05

## Decision

- The anchor state (logical anchor, wise, side, `pinnedEnd`, pid, the original caret of `V`, the focus line distance) is held by `VisualAnchorTracker`, an injected collaborator shaped like `PasteWiseResolver`. The posting serial queue owns it alone, and the adapter stays a `Sendable` struct
- It is established only by the caret read just before the entry sequence is posted. The entry sequence (`Shift-→`, `Cmd-←`) destroys the original caret, so there is no other moment
- Invalidation has no dedicated signal; it is a self-verification on every Visual action's read: pid matches + the anchor-side end matches + the selection is not empty. The focus-side end is not checked, since the app decides where it lands
- Moving backward or changing direction re-anchors: 1 collapse stroke folds the selection to the end opposite the anchor, and position-relative strokes extend it again. Anchor crossing, where one motion passes the anchor at once, is an accepted edge
- Charwise motions in a `V` session (`h l w b e 0 ^ $`) are unposted `.skipped`. In Vim the range does not change
- `V`→`v` reselects only when both the original caret P and the focus line distance d are known; if either is unknown, it is `nil` (honest skip)
- Missing state, a failed read or a failed check falls back to the stateless sequence (Slack and VS Code always take this path). The fallback deviations are accepted: `Vkk` and `Vgg` miss the anchor line, `Vl`, `Vw`, `V^` and `V$` leak into the next line, `vb` and `vh` give an empty selection, and `v`→`V` rounds only the focus line and repeated switching is not idempotent
- This path does not set the selection with AX writes. AX writes belong to the AX Visual session pinned at entry, and AX-unsuitable apps (Notion) stay on this path

## Reasons

- Origin shift: the entry `Shift-→` pushes the app's focus to P+1, so a stateless `vb` starts from P+1 and returns to P, the start of the current word (an empty selection). This error exists only in the forward form, so consecutive backward moves in the backward form `[F, A+1)` (`vbb`, `Vkk`) are exact without correction
- If anchor A is known and the selection can be read, collapse puts the caret exactly at the desired end, and the origin shift disappears entirely. It uses only reads, so failure = fallback; the prefix is constant and re-extension is distance-proportional, so it stays within [the read reassembly principle](20260803_keyboard-refinement-stale-read-direction.md)
- The self-verification does not care about the cause (mouse, app switch, the app's processing delay); it only adds a comparison to the read done on every action anyway. A false failure (the app has not yet applied the previous extension) is a stateless demotion, so it is safe
- If the `V` session skip desyncs, the motion just becomes a no-op. In Vim the cursor column moves but the range stays the same, so it is accepted, and thanks to it the column of `V`→`v` matches the column of P
- Approximating `V`→`v` without knowing makes a wrong range precisely, and a destructive operator follows. The reselect distance is capped at 32 (`reselectSpanClamp` — a pacing group is atomic, so there is no interruption inside it)
- The 1-stroke prefix: with a selection present, the landing of `→` is the same as `←,→`. The re-anchor branch is reached only after passing the check (selection not empty), and linewise uses it only when the window proves the right end is a line start
- Fallback deviations are visible on screen before execution. Visual is a mode where you look at the highlight and then press the operator, so the same error is less destructive than in Normal's blind edits

## Rejected alternatives

| Alternative | Why rejected |
|---|---|
| Stay stateless — accept the origin shift with no code change, and with 1 direction bit only relocate the anchor to P+1 (the option first chosen) | Even with the anchor moved, the focus starts from P+1. With an anchor offset and a selection read, collapse resolves it |
| The state held by the adapter itself (struct → class), the engine or the controller | Breaks the value-type contract; the engine does not know offsets; controller ownership mismatches isolation with updates on the posting queue |
| Signal-based invalidation / in parallel / a mouse-watching tap | Mouse selection changes within the same element have no signal, and what they catch is a proper subset of the self-verification |
| Correct crossings with a re-read after posting | `CGEvent.post` is asynchronous, so polling is needed and the one-read-per-action structure breaks |
| Set the selection by writing `AXSelectedTextRange` on the keyboard path | Reimplements motion semantics in offsets and also brings in write failure paths. It belongs to the AX Visual session |
| `V`→`v` always `nil` (the option first chosen) / reselect by approximation when unknown | For the former, the premise that it cannot be restored disappeared with keeping the state before posting. For the latter, a destructive operator cuts an approximated range |
| Charwise motions in a `V` session as Shift+motion as is / skip only `0 ^ h l` | The most destructive axis that pollutes the next line (words, `$`) remains |
| In the fallback `v`→`V`, extend the focus only to line end (`Shift-Cmd-→`) | Becomes idempotent, but the newline is left out, so `vVd` joins lines |
| Put the `V` anchor at line end | Backward moves become correct, but the far more frequent `Vj` loses the current line |
| A 2-stroke re-anchor prefix `←,→` / `←,↓` (the option first chosen) | Equivalent, so the shorter one is used. If an app breaks the equivalence, go back to this |
