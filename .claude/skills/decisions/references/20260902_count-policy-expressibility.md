# Counts are handled by whether the output can express their Vim meaning

- **Decided**: 2026-09-02

## Decision

| Situation | Handling | Example |
|---|---|---|
| Expressible as one edit unit | Carried in the action's count value (two counts multiply) | `3x`, `2d3w`=6, `dj`, `3p`, `3s`, `3S` |
| A discrete repetition of the same action, non-destructive | The action is output repeatedly | `3w`, Visual `3w`, `3u`, `3 Ctrl-r`, `3 Ctrl-d` |
| Not expressible and safe to ignore | The count is dropped and the action runs once | `3i`, `3v`, `3gg`, `3o` |
| A destructive edit that cannot be expressed | invalid — the pending and the key are dropped together | `d3G`, `3dgg`, `d2i(`, `3diw`, `3D`, `3C` |

- `3Y` is invalid too. The buffer does not change, but copying only to the end of the line overwrites the clipboard with content other than intended
- `3G` accepts repeated output. It differs from Vim's meaning (line 3), but repeating a move to the end of the document is idempotent
- In Visual, `3d` drops the count and runs. The operand is the already fixed selection, so the count cannot change the result
- Charwise Visual `S` is emitted as the composition `[.switchSelectionWise(linewise: true), .edit(.change, .selection)]`. Same principle — mapping it to `c`, which deletes only the selection, would be a misinterpretation
- When a means of expression appears, such as `lineTarget(Int)` or a count on text objects, the corresponding invalid is lifted

## Reasons

- The criterion is expressibility, not the shape of the key. `3D` (to the end of the line + 2 lines below) is not in the output vocabulary, and `3s` (=`c3l`) is
- Edits are hard to undo. Doing nothing is safer than silently deleting a range different from Vim's
- Carrying an edit as one unit lets the adapter run it at once and lets the app's undo group it into one step
- No adapter has a means of skipping N units of movement at once, so it ends up repeating anyway. The loop is kept in one place, the engine

## Rejected alternatives

| Alternative | Why rejected |
|---|---|
| Add a count slot to `.move` | The signature of every motion-consuming path changes, while execution still repeats |
| Drop an inexpressible count and run the edit (`d2i(` as 1 level) | Deletes a range other than intended |
| Interpret `d3G` as 3 repetitions | "Delete 3 lines" is not "delete through line 3" |
| `3o` as `openLine` 3 times | 3 empty lines are not Vim's meaning (repeating the typed text) |
| Ignore the count of `3p` and `3u` | Throws away a meaning that can be expressed. Ignoring is only for when it cannot be expressed |
| Make `3s` and `3S` invalid to match `D`/`C`/`Y` | Dropping an expressible count misapplies the criterion |
| Make Visual count + operator invalid (the first implementation) | Where misinterpretation is impossible, only the selection remains and nothing happens |
