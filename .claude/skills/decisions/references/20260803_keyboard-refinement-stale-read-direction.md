# In keyboard refinement, a read is the ground for choosing a sequence, not for the number of strokes

- **Decided**: 2026-08-03

## Decision

- When a read reassembles a stateless sequence, the result is one of three: a position-relative sequence, a subset of the current sequence capped by the count (clamp), or a constant 1 stroke. Strokes proportional to an offset are not emitted
- When a read proves a Vim no-op (zero-width saturation and the like), the action is not posted at all (`.skipped`, no selection stroke either). Saturation is idempotent, so there is no count rule
- Refinement happens only on a caret (`selection.length == 0`). Nothing is proven on top of a live selection. When nothing is proven, it is the current stateless sequence
- `iw` and `cw` are also refined only with a constant 1 stroke (a 1-character run, the end of a run). `Shift-→` is not emitted for the length of the run
- There is one exception: `x` at line end follows Vim's cursor model and deletes the last character with 1 stroke of `Shift-←`. The same at document end; the only no-ops are an empty line and an empty document. Backward `dh` does not flip direction

## Reasons

- `CGEvent.post` queues delivery and returns immediately. So a read between `execute` calls can see a state before the previous key's synthetic events took effect. Within one `execute` there is no such race
- With the three forms above, the worst case even on a stale read does not exceed the current behaviour. Reassembly is never longer than the current sequence, so nothing newly runs into the atomic group or chunk rules
- Direction of failure: suppression errs on the safe side (if a quick `x` right after `p` reads the state before the paste, 1 stroke is lost). Without suppression, `Cmd-X` with no selection cuts the whole line in the VS Code and JetBrains families
- Clamp has its `min` capped by the count. 1 stroke of `Shift-Opt-→` (`dw` on the last word) is position-relative, so in principle the selection cannot flip. The `Cmd-→` prefix of `dgg` on the last line deletes less when stale
- The worst stale read for the constant 1 stroke of `iw` is the 1 character next to the caret. The worst for the current 3 strokes is deleting a whole neighbouring word, so it actually shrinks, and the atomic group goes from 4 strokes to 2
- A live selection was made by synthetic events we sent asynchronously, so a stale read is almost certain. Suppressing wrongly makes a real `v_d` disappear
- Only the flip of `x` at line end is not "at most the current behaviour": when stale it deletes the 1 character on the left instead of the right. It is 1 character, 1 undo unit and right next to the caret, so it is visible at once. In daily use the frequency of `x` at line end far outweighs the frequency of the race, so the user chose fidelity to Vim
- Document end is also a line end. If only `x` at document end were left unposted, a rule would arise in which `x` behaves differently only on the last line
- In apps where reads fail (always for Slack and VS Code), the document boundary saturation misbehaviours remain as they are (`x` at line end joining lines, `dk` on the first line deleting the line below, `dw` on the last word flipping the selection, `dgg` on the last line missing, a zero-width `Cmd-X`). All are 1 undo unit, so they are accepted

## Rejected alternatives

| Alternative | Why rejected |
|---|---|
| Offset-proportional `Shift-→ × (document end − caret)` (`dw` on the last word) | When stale it cuts the wrong range precisely, and the atomic group grows to the window radius (256 strokes), so the chunk interruption window disappears |
| `iw` as N strokes of the run length | The worst stale read grows from 1 character to the run length, and the atomic group grows (user decision) |
| A confirming read before posting | A window stays open between the two reads too, so the race only shrinks, and it becomes ~14ms per key in Notion |
| Refine only after N ms have passed since the last post | Time is not evidence of completed delivery. The threshold itself becomes a new accepted edge |
| Read and confirm after posting the selection, then skip the operator | Delivery is asynchronous, so it reads the state before it takes effect. It does not hold without polling |
| Use only suppression and give up reassembly | `x` at line end, `dw` on the last word and `dgg` on the last line are cases of a wrong range, which suppression cannot express |
| Only clamp `x` at line end and treat it as a no-op | The race becomes fully safe, but Vim's `x` is lost at the end of every line |
| Keep `x` at document end unposted (the option first chosen) | `x` behaves differently only on the last line |
| Suppress spots that cannot be proven as `.invalid` (`diw` on a whitespace run of 2+ characters, etc.) | `.invalid` means only "invalid in Vim". It swallows commands that are valid in Vim |
| Suppress `.selection` edits too when zero-width | A stale read is almost certain, so it swallows a real `v_d` |
