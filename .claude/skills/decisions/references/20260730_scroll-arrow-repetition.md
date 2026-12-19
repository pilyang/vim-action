# Scrolling is ↓/↑ repetition — page keys snap back on the next motion (measured)

- **Decided**: 2026-07-30

## Decision

- `Ctrl-d`/`Ctrl-u`/`Ctrl-f`/`Ctrl-b` map to N repetitions of the `↓`/`↑` arrows. It is the only vocabulary in the command mapper that is not delegated to a native command

## Reasons

- Vim's `Ctrl-d`/`Ctrl-u` are cursor movements, not view scrolls. If the caret does not follow, the feature does not hold in the Vim layer
- Measured while dogfooding (TextEdit, a 500-line document, 118 lines per screen, observed with `AXVisibleCharacterRange`):

| Candidate | Caret | Visible range | Verdict |
|---|---|---|---|
| `PageDown` ×1 | stays at line 1 | 1~119 → 117~236 | Only the view moves, exactly 1 viewport |
| then `↓` ×1 | line 2 | back to 1~119 | The scroll is wiped out entirely |
| `Opt-PageDown` ×1 | line 1 | 1~119 | Neither view nor caret moves |
| `Shift-PageDown` ×1 | selection of 42 characters = 1 line | 1~119 | Not a viewport-sized selection |
| `↓` ×130 | line 131 | 72~191 | Both caret and view correct |

- A scroll made by a page key snaps back on the next single caret movement (AppKit brings the caret back into view). In the Vim layer every key is a motion, so that scroll can never be reached
- That is, macOS has no keyboard primitive that moves the caret by one viewport
- Repetition creates a burst (dozens of arrow strokes per scroll), but arrows are non-destructive (the worst case is "the caret runs"), and an autorepeat runaway is stopped by the execution abort latch

## Rejected alternatives

| Alternative | Why rejected |
|---|---|
| Page keys (move only the view, accept the caret not following) | Snaps back on the next single motion — a dead feature (measured) |
| `Opt-PageUp`/`Opt-PageDown` (`pageUp:`/`pageDown:`) | Neither view nor caret moves (measured) |
| `Shift-PageDown` then collapse with `→` | The selection extends by only 1 line (measured) |
| Scroll wheel events | Delivered to the window under the pointer, not the focus, and moves only the view, so it does not meet the caret requirement |
| Leave it unsupported (`nil`) and defer to the AX adapter | A dead key remains in the vocabulary. A caret that moves, even approximately, is better |
