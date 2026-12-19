# AX writes only position and range and delegates commands — write → post order with read-back verification

- **Decided**: 2026-08-09

## Decision

- The only AX means of execution is writing a range or caret to `AXSelectedTextRange`. Text writes (`AXSelectedText`) are not used
- Skeleton rule: the command mapper (`CommandKeyMapper`) family is delegation; the motion, edit and Visual mapper families are AX writes
- Edits (delete/change/yank), `o`/`O` and `p`/`P` are hybrids — the range or position is written through AX, and `Cmd-X`/`Cmd-C`, `Return` and `Cmd-V` are delegated
- Normal `j`/`k`, `u`/`Ctrl-r` and scrolling are delegation. When the element family is `.nonText`/`.unresolved`, every action is demoted to keyboard
- Hybrid and delegation are all-or-nothing per action, and the order within one action is always "synchronous AX write → post"
- Collapse (returning to the range start after a yank, `.clearSelection`) is a posted `←`, not an AX caret write
- Before posting a delegated group, re-read only `AXSelectedTextRange` and poll until it matches the written range (2ms interval, 40ms cap). On failure: no-op + abort the rest of execute; it is not reported (an always-on `.notice` bucket)
- Read-back verification applies to every hybrid, insertion included. The only thing not verified is an `.ax` caret motion with no post after it

## Reasons

- Rich clipboard content (HTML/RTF/blocks) and the app's undo registration survive only when the app is what fills the clipboard. We can write only plain text, so formatting is degraded in Notion
- The definition of the command mapper ("delegate to native commands the app knows") is the same as "AX has no such primitive", so the table stands as a rule even as the vocabulary grows
- Assigning Normal `j`/`k` as offsets loses the desired column. Delegating the arrows lets the app keep the column and preserves app-specific behaviour such as `↓` between Notion blocks
- AX assignment on `.nonText`/`.unresolved` elements is a no-op, so the "motions and scrolling are posted" filtering dies silently
- Measured (select → post `Cmd-C` → synchronous AX caret write → check the clipboard): at 0ms delay the copy succeeded TextEdit 0/30, Notion 1/30; TextEdit 5ms 2/10, 10ms 8/10, 20ms 10/10; Notion 20ms 9/10. The control sending only `Cmd-C` got 10/10 and 5/5
- The app consumes a posted event about 25ms later (landing p50). "Post → AX write" is always inverted, and a `←` over an exactly selected range lands at the range start, so no accuracy is lost
- Measured: after a write returns `.success`, Notion reads the old selection at +0.2/+3.4/+6.4ms and the new selection from +9.9ms. TextEdit is consistent immediately. "Write → post" is safe not because of a structural guarantee but because of the latency margin (about 10ms < about 25ms) and the verification
- Limit: in Notion, writing in the middle of a surrogate pair makes the written and read values equal, so it passes verification. The only line of defence on this axis is the grapheme-boundary invariant

## Rejected alternatives

| Alternative | Why rejected |
|---|---|
| `AXSelectedText` text writes | Loses rich clipboard and undo registration. Reopen when: an app is measured where `Cmd-X/C` goes wrong but AX text writes work; open it for that app only (with a design for undo, plain text and explicit clipboard writes) |
| Narrow delegation (openLine, paste and edit operators as pure AX too) | Loses auto-indent, rich paste and undo registration |
| The AX adapter calls the keyboard adapter / the dispatcher splits adapters per action | Neither can express hybrids. The former is a second entry point not audited for gates and side effects; the latter splits the contract per execute |
| A collaborator holding desired-column state for Normal `j`/`k` | Creates state that mouse clicks and the app's own moves silently invalidate |
| Collapse as an AX caret write (the first choice) | As measured above, empty copies are constant |
| AX write after a fixed delay | Notion leaks 1/10 even at 20ms. The value differs per app, so it cannot be a contract |
| Combination-aware demotion (`←` only when a post comes first) / write after confirming the post was consumed | A standalone exit collapse lands at the left end anyway, so it only adds special cases, and `.clearSelection` alone has no signal to confirm |
| Immediate single re-read / reuse the memo from before the write | The former always skips edits spuriously in Notion; the latter compares with the value before the write, so verification always passes |
| Skip only that action on verification failure | The rest fails for the same reason and holds the post queue for cap × N |
| Skip verification for insertion hybrids / a smaller cap for insertion only | `p` on a stale caret pastes in the wrong place and `Return` splits a line. Two caps split the observation data |
