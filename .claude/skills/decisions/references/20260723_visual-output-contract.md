# Visual outputs selection-family actions and emits entry, switch and exit as explicit signals

- **Decided**: 2026-07-23

## Decision

- A Visual motion is `extendSelection(Motion)`. A count is output as repetition, as with `.move`
- Entry is `beginSelection(linewise:)` — always a new session, with the anchor reset to the current caret. `V` selects the current line immediately
- The `v`↔`V` switch is `switchSelectionWise(linewise:)` — it keeps the anchor and changes only the wise. With no active session it is handled as begin
- Exit is `clearSelection`; an operation on the selection is `.edit(op, .selection)`
- Charwise/linewise is a session attribute. Only the entry and switch signals carry it; individual extend actions do not. The anchor and the actual range are adapter state
- Only `y` emits `[.edit(.yank, .selection), .clearSelection]`. `d`/`x`/`c` do not add it. The adapter decides where the selection collapses
- An escape modifier combo is passthrough and does not add `clearSelection`. The leftover on-screen selection and adapter session are accepted. The escape combo rule itself: [20260813_normal-cancel-escape-modifier-policy.md](20260813_normal-cancel-escape-modifier-policy.md)

## Reasons

- Normal `w` and Visual `w` execute differently. Only distinct outputs make a single action complete in meaning, and let the whole of Visual interpretation be verified with fixtures without macOS
- In Visual-line, `w` moves the cursor by words but the selection stays linewise. Wise is not an attribute of the motion
- The immediate line selection of `V` and the selection clearing of `Esc` change the screen, so they cannot be expressed without output. There are two adapters, so a convention not in the types drifts apart between them
- After an escape combo, a stale session remains in the adapter. If entry and switch were the same signal, a `V` entry on top of a stale charwise session could not be told from a normal `v`→`V` switch, and `d` would delete a range extended from a distant anchor
- With `y` the text remains, so the selection stays on screen. Left as is, the next typing replaces the region just copied. For the delete family the selection disappears by itself, and the session bookkeeping is cleaned up by begin's reset

## Rejected alternatives

| Alternative | Why rejected |
|---|---|
| Reuse `.move` and carry the mode in `EngineOutput` | The `(action, mode)` pair spreads to every consumer. When the mode at interpretation and the mode after the transition differ, as with Visual `c`, which one is meant cannot be decided |
| The adapter reads the engine's `mode` and branches | `handle` transitions as it outputs, so the mode read at execution time is already the next state |
| `extendSelection(Motion, count:)` | Motion count rules split between Normal and Visual, and a repetition loop appears in every adapter |
| Carry wise on every extend action | Duplicates a session constant every time, and invalid combinations such as a linewise action in a charwise session become expressible |
| Entry and exit as an implicit convention (set the anchor on the first extend, etc.) | Cannot express clearing the selection or the immediate line selection of `V` |
| Interpret a repeated `beginSelection` during a session as a switch (the option first chosen) | Cannot be told from an entry on top of a stale session |
| `beginSelection(linewise:, preservingAnchor:)` | The invalid combination of preserve with no session becomes expressible |
| Add `clearSelection` to escape combos | Clearing before the combo keeps `Cmd-C` from acting on the selection; clearing after it races event delivery against execution |
| Add `clearSelection` to `d`/`x`/`c` too | Only adds signals with no selection left to clear |
