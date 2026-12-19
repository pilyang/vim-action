# undo is delegated to `Cmd-Z` — a synthetic edit is 1 undo unit (measured), only change is accepted as 2 units

- **Decided**: 2026-07-26

## Decision

- `u` stays `Cmd-Z` (delegation to native undo), and the design of edit sequences carries no constraint against undo splitting
- That a change (the `c` family) splits into "1 unit for the delete + N units for typing (macOS coalescing)" is accepted. It differs from Vim's "one u undoes the whole change"

## Reasons

- If a synthetic sequence split undo units at every keystroke, `u` would undo "one step of several" rather than "the line delete", and the sequence design would have had to be rebuilt
- `Cmd-Z` restore counts measured by hand in apps with standard macOS text key bindings (Notion and the like):

| Sequence | Full restore |
|---|---|
| dd (`Cmd-←, Shift-↓, Cmd-X`) | 1 time |
| dw (`Shift-Opt-→, Cmd-X`) | 1 time |
| cw (`Shift-Opt-→, Cmd-X` + typing) | 2 times — typing removed → word restored. The typing side is a coalescing unit, so not always exactly once |
| o (`Cmd-→, Return` + typing) | 1 time |
| p (`Cmd-←, Cmd-V`) | 1 time (the 2nd undoes the earlier cut — a normal separation) |

- Apps create an undo unit at the moment the edit happens (`Cmd-X`/`Cmd-V`), so the caret movement and selection keys before it do not pollute the unit
- The 2-unit split of change is accepted because the keyboard strategy has no means of grouping (undo grouping APIs belong to AX and app internals). The user just presses `u` once more

## Rejected alternatives

| Alternative | Why rejected |
|---|---|
| Constrain sequences to the fewest keystrokes in case of splitting | Measurement showed no splitting, so it is unnecessary |
