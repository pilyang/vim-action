# AX offsets follow the caret model and logical lines, and where the refinement table is silent they take Vim's exact value

- **Decided**: 2026-08-10

## Decision

| Deliberately different from Vim (do not fix as a bug) | Reason |
|---|---|
| Caret model — `e` lands after the character, `$`/`A` at the end-of-line caret, `gg` at offset 0 | It is the same target position as the keyboard path, so the cursor model does not split by strategy |
| Linewise is the logical line; `j`/`k` are the app's display lines (`dj` ≠ `d`+`j`) | Vim semantics are logical lines, and a wrapped paragraph is one piece on screen too (a block in Notion) |
| Linewise delete/yank of an unterminated last line does not absorb the preceding newline, leaving 1 empty line | The clipboard is the register (see Reasons) |

- The computation is the pure-function namespace `FocusedTextOffsets`, and it returns three states (`.invalid` skip / range → AX write / `.unproven` → keyboard delegation). `Insertion` (`o`, `O`, `p`, `P`) and Visual entry have no `.invalid`. The input window is an AX-only radius of 4096
- Where the refinement table is silent, Vim's exact value applies: `dw` at the end of a line does not cross the newline (trailing whitespace included), linewise counts clamp and only a 0-line move is invalid, `iw` is the whole run of whitespace or punctuation
- The inclusive end of Visual takes in the line terminator too. Only `e`, which lands after the character, is an exception
- Charwise Visual `j`/`k` tracks the desired column: focus = line start + `min(column, line length)`, after `$` it is the end-of-line sentinel, and when the column is unknown it is skipped
- The `v`↔`V` switch is exact in both directions. The computation (`Selection`) returns a new logical anchor and column together with the range

## Reasons

- A block cursor model would need the edit range contract, the refinement table and the hybrid wiring rewritten for AX, and if one strategy changed the cursor model, muscle memory would split every time the user moves between apps. What AX makes exact is word boundaries (`RunClass`) and `^`
- Our register is the raw text of the OS clipboard, so the range one `Cmd-X` cuts is the register. With absorption the content becomes `"\nlast line"`, and `ddp`, `yy`, outside pastes and the wise heuristic all go wrong together. In dogfooding (TextEdit, Notion), with absorption, `ddp` on the last line of `alpha⏎bravo` produced `alpha⏎⏎bravo`
- The reasons keyboard rejected a larger radius (atomic group explosion, stale reads) do not exist for AX. Warm p50 for 8192 units is TextEdit 0.37ms and Notion 0.26ms, independent of window size, and `dgg`/`dG` need only two end points
- `RunClass` is kept apart from `FocusedTextAnalysis` — non-ASCII must be `keyword` for CJK `w`/`diw` to work. If both coexisted in one extension, call sites would silently pick the wrong one
- Vim measured (`vim -Nes -u NONE`): on line 2, `3dd` clamps and deletes the remaining lines; on the last line, `3dd` and `2dd` change nothing. On `bar` in `foo bar/baz`, `dw` → `foo /baz`, `d2w` → `foo `
- Vim measured (Visual): in `["ab","cd"]`, `v$` → `"ab\n"` (`"ab"` on the last line), `lvl` → `"b\n"`, `ve` → `"ab"`. `4lvjj` passes a short line and restores column 5. `llVjv` → `'<`=1:3 `'>`=2:3, and `llvjVv` gives the same selection as `llvj`

## Rejected alternatives

| Alternative | Why rejected |
|---|---|
| Block cursor model / `gg` to the first non-blank | Reasons above. `gg` would split from keyboard `Cmd-↑` by strategy. Reopen when: dogfooding reports "`x` after `e` deletes the next character" as a problem |
| Full keyboard parity / radius 256 + delegation outside the window | AX becomes exact only where keyboard was already good, and the accuracy that comes for free is thrown away |
| Adaptive window / parameterized attributes (`AXLineForIndex`, `AXRangeForLine`) | The former costs log n round trips and multiplies the test tables; the latter has display-line semantics, and Notion misreports visible |
| `j`/`k` on logical lines too | One `j` skips a whole 800-character paragraph |
| Absorb the newline before the last line (the first choice) / absorb + paste correction / withdraw absorption for yank only / absorb + `[Cmd-X, Backspace]` | The clipboard shape stays wrong, and the axis is the register shape, so it does not split by operator. In the two-stroke option, if `Cmd-X` does not land, Backspace eats a healthy character |
| "`v$` does not take in the newline" (the first choice) / an exception for `$` only | It was measured only on the last line. `l` and `j` hit the same position too, so it becomes a table |
| Delegate charwise Visual `j`/`k` (the first choice) / no curswant tracking | Delegation mid-session is a stateless fallback, and without tracking the column gets shaved after passing a short line |
| `v`→`V` in one direction only | Throws away the original caret and column already held exactly, and leaves an asymmetry with the keyboard session |
| Promoting it to an SPM target | No behavioural value. Reopen when: the table-based tests grow until the `xcodebuild test` loop becomes the bottleneck |
