# Stroke pacing (5ms) only for landing-dependent groups — no gap for scrolling and count bursts

- **Decided**: 2026-08-31

## Decision

- Only multi-stroke groups whose meaning depends on the landing of the previous stroke get 5ms between strokes (`pacedStrokeInterval`) and are posted on their own: Visual refinement multi-strokes (`VisualStrokes.paced`), `.paste` groups, and single-chunk (≤ `chunkStrokes` = 8 strokes) edit groups (`editGroupPaced`)
- Everything else stays as it is, timing included: scrolling (up to 200 strokes, derived from the viewport), count bursts (`500x` = a single group of 501 strokes), Visual stateless fallback, the delegated part of AX hybrid edits (`[Cmd-X]`/`[Cmd-C, ←]`), 1-stroke groups
- It applies globally, regardless of app

## Reasons

- Measured (Notion): in a zero-gap burst the Shift extensions of the 4-stroke re-anchor (`←,→,Shift-←×2`) were dropped and only the prefix took effect. Hand input and a probe with 5ms per event were fully correct, which settled it as a gap problem. 5ms was only confirmed to be sufficient; the minimum was not searched
- Measured (Notion): linewise `p` was posted normally with memory delta 1 (read from the log), yet the content was attached at the end of the line and an empty line appeared — `Cmd-V` was handled before the prefix arrows were digested
- Measured (Notion): `y$` and `Y` copied the whole line. Apple Notes and hand-typed `Shift-Cmd-→` → `Cmd-C` were correct, so it is a gap problem. A `Cmd-C` before the selection lands becomes Notion's "`Cmd-C` without a selection = copy the whole block", and the same axis in `D`/`C` is cutting the block, which is destructive
- Why drops in stateless multi-stroke edits showed up late: in linewise edits (`yy`/`dd`) copying or cutting the whole block after losing the selection is nearly the same as the intent, so the symptom was masked
- Scroll arrows, even when dropped, fail in the "scrolled less" direction, which is harmless — they are not arrows that later strokes rely on
- Why the edit boundary is the chunk width: it covers every stateless edit sequence (at most 5~6 strokes) and caps the cost at 7 × 5ms = 35ms. Beyond the boundary (count-multiplied edits) stays unpaced as today, so there is no direction of regression
- The delegated part of hybrid edits does not have this axis, since the selection has already landed through the AX write + read-back verification

## Rejected alternatives

| Alternative | Why rejected |
|---|---|
| A global per-event delay | The total time of scrolling and bursts grows by as much |
| Pace every multi-stroke group | Scrolling +75~150ms, and `500x` is an atomic group, so +2.5s that cannot even be aborted |
| Transition gaps only (5ms only before a stroke that differs from the previous one) | Runs of the same stroke, like the re-anchor tail `Shift-←×2`, get no gap, a pattern different from the measured probe |
| A length cap on Visual refinement too | The long `V`→`v` reselection (proportional to the column distance), where pacing is needed most, would be left out. For edits the only thing beyond the cap is count-multiplied bursts, so the chunk width fits |
| Pace edits only at the operator boundary | `Mapping` would need a new suffix representation, and the selection prefix of `dd`/`yy` (collapse → move → Shift extension) stays undefended |
| Limit it to the Notion profile | Pacing is not profile vocabulary, and a few strokes × 5ms is harmless anywhere |
| Accept Notion's semantics | Cutting the block in `D`/`C` is destructive |

## Previous decision

- 2026-08-05 ~ 08-31: pacing was limited to Visual refinement and `.paste` groups, and stateless multi-stroke edits were excluded on the ground of "no drops observed in real use, Notion included". The `y$` measurement was the first counterexample to that premise, so single-chunk edit groups were added
