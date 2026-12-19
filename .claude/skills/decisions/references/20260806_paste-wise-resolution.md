# Paste wise — our own edit memory (delta-1) first, the trailing newline as the fallback for outside copies

- **Decided**: 2026-08-06

## Decision

- Every edit that uses the clipboard (delete/change = `Cmd-X`, yank = `Cmd-C`) records, when posted (`.groups`), the `NSPasteboard.changeCount` at that moment and the content's wise in `PasteWiseResolver`
- On paste, if `changeCount` is exactly +1 from the record, the remembered wise is used; otherwise the trailing-newline heuristic decides (`isNewline` — includes `\r` and `\u{2028}`)
- If the clipboard holds no text (empty string, image, file URL), it is an honest skip even when a memory exists

| Edit | Recorded wise |
|---|---|
| `op ≠ change`, `.line`/`.linewiseMotion` (`dd`, `yy`, `dj`, `dG`) | linewise |
| `.change`, `.line`/`.linewiseMotion` (`cc`, `cgg`) | charwise — line rounding keeps the line, so there is no newline |
| `.motion`/`.textObject`, every op (`x`, `dw`, `diw`, `y$`) | charwise |
| `.selection` (Visual `d`/`y`/`c`) | session wise — the value of the posted `beginSelection`/`switchSelectionWise` |
| Unknown `TextRange` | not recorded → heuristic |

- Session wise follows the posted stream (the truth on screen), not engine state. `forgetSelectionWise` is called on every `beginSelection`, regardless of the gate or of posting

## Reasons

- The system clipboard is the unnamed register, yet the pasteboard carries no wise metadata. Edits we issued need no inference; only outside copies need the heuristic
- Measured (`yy` of the same single line): TextEdit 44 bytes, 1 newline (linewise ✓); Notion 12 bytes, 0 newlines = one block (charwise ✗). It reproduces even when typed slowly, so it is the app's deterministic behaviour, not timing
- Misjudgement also goes the other way: `x` at the end of a line, or a charwise selection that takes in a newline, ends with a newline and is misjudged as linewise
- Delta-1: at 0 the target app has not written yet (asynchronous handling) or had nothing to cut, so the clipboard holds the previous content; at 2 or more another write has cut in. Fallback is right in both cases, so it also absorbs stale contention and dropped posts (`Cmd-X` not posted → count not incremented)
- In a skipped `V`→`v` switch the on-screen selection stays linewise while the engine wise is charwise. Only by following posted switches does the record match what `d` cut
- A filtered begin (`.nonText`/`.unresolved`) cannot leave a note. Without forgetting the old session wise, the next `.selection` edit is recorded with a stale wise. Forgetting is not recording, so it has no direction of contamination

## Rejected alternatives

| Alternative | Why rejected |
|---|---|
| Trailing-newline heuristic alone (the first choice) | Notion `ddp` splits a line in the middle |
| Settling delay before paste / polling `changeCount` | The cause is the app's deterministic behaviour, not timing, so it fixes nothing |
| Checking other pasteboard types such as HTML | Block/inline markup differs per app; it only adds one more heuristic |
| Solving Notion with an app profile | It is not an exception on the app axis; it is a case where inference is unnecessary altogether |
| Remember only linewise edits, heuristic for the rest | Deterministically wrong for `x` at the end of a line and selections that include a newline, and `p` after Notion `Vd` stays broken |
| Bundle linewise with the engine's `.selection` | It changes the engine API, and in a skipped `V`→`v` the engine wise ≠ the screen wise, so it is actually wrong |
| Merge into `VisualAnchorTracker` | Anchor discard happens even while the session lives, so the discard rules differ, and the read-failure fallback path (Slack, VS Code) has no anchor state |
