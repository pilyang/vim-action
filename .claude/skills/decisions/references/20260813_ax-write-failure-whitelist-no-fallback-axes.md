# AX write failures are classified by a whitelist and fold execute without fallback

- **Decided**: 2026-08-13

## Decision

| `AXError` | Handling |
|---|---|
| `.failure` | Failure report — the only reporting case on the AX path |
| `.illegalArgument` | Observation only — an always-on summary log carrying the bundle ID |
| `.attributeUnsupported` `.notImplemented` `.parameterizedAttributeUnsupported` `.noValue` | Unsupported skip |
| `.invalidUIElement` `.cannotComplete` | Contention skip |
| `.apiDisabled` | Not reported — owned by the permission monitor, error log |
| Any other code | Skip without report + error log |

- There are three failure axes: an offset proof failure (`.unproven`, before the write) delegates the whole action to keyboard (it does not send a bare `Cmd-V`/`Return`); an element or read failure (before the write) skips with `Mapping.axUnavailable`; a failure after the write is a no-op without fallback
- Every result other than `.success`, and `.axUnavailable`, folds the rest of execute
- A rejection by the pre-write boundary check (`provenWriteRange`) is not a report but an immediate error log + skip. The failure time is captured on the post queue and passed along

## Reasons

- On the pure AX path a report and a skip are the same no-op to the user. The single criterion is "does it point to a fault in our execution code"
- The header says `.cannotComplete` is "not necessarily failed". With `j` autorepeat in an app briefly busy autosaving, 5 a second pile up and turn off interception as a whole, and an automatic trip persists in UserDefaults, so it is still off after a restart
- No fallback: ⓐ if `.cannotComplete` means "already performed + response lost", re-running it on keyboard is a double delete ⓑ keyboard sequences are relative to the caret, and an AX failure makes that reference unknowable. A silent fallback also makes it impossible to confirm that the `strategy` setting actually takes effect
- `.unproven` means there was a window but no answer, so keyboard can stand in. A read failure means there is no window to ask, so delegating would silently void the AX strategy
- A read failure is not transient within one key press. In an app that does not open its element, `100j` holds the post queue for 100 × 50ms = 5 seconds. The abort latch cuts only when a new key arrives
- Counting by the landing time on the main hop, reports that land in a bunch after a main stall overlap in the 1-second window and trip falsely
- Re-review measurement (2026-08-11~13): aimed at the conditions of the only non-zero sample (TextEdit `[18,21)` range writes rejected 3/3), about 460 TextEdit range writes + 90 caret writes and 121 in Notion gave 0 `.illegalArgument`. 0 `.cannotComplete` in about 580 writes. Production dogfooding also gave 0

## Rejected alternatives

| Alternative | Why rejected |
|---|---|
| Broad classification (report everything other than `.success`) | Apps with half AX support + autorepeat produce false positives that turn interception off as a whole |
| Promote `.illegalArgument` to a report / reclassify `.cannotComplete` | Not reproducible, 0 samples, so it only adds noise and an axis for kill switch misfires. Reopen when: a non-zero sample shows up again in the observation log |
| Fallback limited to `.move` | The rule splits per action, and the cleanest observation samples (motions) disappear |
| Skip only that action on a read failure | The 5-second queue hold remains |
| Fold read failures into `.unproven` and delegate | The AX strategy is silently voided, and lie detection loses the samples it looks at |
| "Prefix failure = drop to keyboard" for failures after the write too | The prefix may already have moved the caret, so the relative sequence destroys text in the wrong place |
