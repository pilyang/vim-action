# keyboard linewise works on visual lines — soft wrap is accepted, and measuring paragraph bindings per app is the reopen condition

- **Decided**: 2026-08-03

## Decision

- On the keyboard path, `dd`, `cc`, `yy`, `dj` and `dk` work by screen rows, not logical lines, in soft-wrapped paragraphs. This is accepted. In text with no wrapping the two are the same, so it is exact
- Logical lines are not found and fixed through window reads. So `.line` (`dd`) and `.linewiseMotion(.lineDown)` (`dj`) do not ask for a read of the caret surroundings (0 AX round trips)
- Linewise on the AX path is logical lines ([20260810_ax-offset-semantics-caret-model-vim-exact.md](20260810_ax-offset-semantics-caret-model-vim-exact.md))
- Condition to resume: if editing wrapped paragraphs hurts in real use, measure paragraph bindings per app, then change it as a separate decision

## Reasons

- The caret movement bindings of the standard macOS text system (`Cmd-←/→`, the arrows) are all based on visual lines, and there is no primitive that goes to a logical line boundary. The only means left are offset-proportional strokes like `← × (C−L)` and `Shift-→ × (R−L)`
- Three reasons those strokes are blocked on keyboard — proof: wrapped paragraphs are longer than the window radius (±256), so the newlines on both sides rarely fall into the window together
- Atomic group: because of the chunk rule that does not split selection from operator, `dd` on a 2,000-character paragraph becomes an uninterruptible group of thousands of strokes, leaving no gap for the kill switch or new input to get in meanwhile
- Stale read: an offset-proportional stroke after the caret has moved cuts the wrong range precisely, and at paragraph scale the cost of failure is the largest ([20260803_keyboard-refinement-stale-read-direction.md](20260803_keyboard-refinement-stale-read-direction.md))
- The line checks of read refinement (`isAtLineEnd`, the first non-blank of `^`) are also based on logical lines, so on a visual line in the middle of a wrapped paragraph no proof stands and it falls to the current behaviour. It errs in the missing direction and shares the same root
- Wrapped paragraphs are the everyday state of main apps like Notion, so `dd` "tearing out the middle of a paragraph" in a wrapped paragraph is easily reported again as a bug

## Rejected alternatives

| Alternative | Why rejected |
|---|---|
| The paragraph bindings `Opt-↑/↓` and `Ctrl-A/E` family (deferred) | O(1), so a fundamental fix that removes all three above at once, but Electron and Notion support is unverified, and synthetic Ctrl carries the risk of neighbouring system shortcuts (precedent: `Ctrl-←` rejected in the `w` sequence for a Spaces conflict). It is the subject of the reopen condition |
| Enlarge the window radius until logical lines fit | Read cost does not depend on window size (~0.2ms), but the atomic group and stale read remain, giving a state of "provable, yet risky to execute" |
| Line ranges through AX parameterized attributes (`AXRangeForLine`, `AXLineForIndex`) | In the NSTextView family this line is the display line, so it is the same unit |
