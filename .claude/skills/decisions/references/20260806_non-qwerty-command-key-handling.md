# Non-QWERTY — the mapper emits logical ANSI keycodes, the adapter substitutes by reverse lookup, and holds back on failure

- **Decided**: 2026-08-06

## Decision

- The mapper emits command keys as the **logical keycodes** `kVK_ANSI_Z/X/C/V` (6/7/8/9). The mapper is pure and its goldens do not depend on the layout
- When `KeyTranslator` fills the layout cache, it updates two values in the same place: the behavioural check result `hasQwertyCommandKeys` and the reverse lookup table for keycodes 0~50, `commandKeyCodes`
- The adapter reads the layout snapshot once per action, so the gate and the substitution use the same value. On QWERTY the substitution is skipped; on non-QWERTY, 6/7/8/9 are replaced with the reverse-looked-up keycodes just before posting (flags preserved)
- If a character the action needs (`.edit`: `c` for yank, otherwise `x`; `.paste`: `v`; `.undo`/`.redo`: `z`) is not in the table, it is held back as `Mapping.layoutBlocked` and logged in a summary separate from unsupported
- The check is a behavioural test, not a list of layout IDs — the keycode to be synthesized is translated with the current layout to see whether the expected character comes out

## Reasons

- macOS matches `Cmd-` shortcuts not by keycode but by the character the active layout produces for that key. The ASCII-capable translation on the input side does not cover the output
- AZERTY puts `w` at keycode 6. Without substitution, `u`'s `Cmd-Z` goes out as `Cmd-W` (close window or tab) and unsaved work is lost. Dvorak mismatches X/C/V as well
- The failure direction of holding back is "the edit does not happen" (observed in the log); the failure direction of passing through is data loss
- Why substituting 6/7/8/9 is safe: the other keys we synthesize are only arrows, Return and function keys, and the profile `ConfigKey` vocabulary also excludes character keys
- QWERTY variants (ABC, US, British, Canadian, etc.) cannot all be counted in a list, and the substance of the risk is "a different character sits at that position"
- Measured (251 TIS-installed layouts queried headless without switching input sources): French `z→13 x→7 c→8 v→9`, Dvorak `z→44 x→11 c→34 v→47`. There is no proof on real AZERTY hardware

## Rejected alternatives

| Alternative | Why rejected |
|---|---|
| Ship fixed ANSI + document the QWERTY assumption (the option first chosen) | AZERTY's `u` = `Cmd-W` data loss is not of a grade that documentation can cover |
| On non-QWERTY, hold back character command key actions entirely (the first guard) | On every ordinary layout where reverse lookup works, it regresses to a layer with only movement, scrolling and Visual selection |
| Inject the reverse lookup table into the mapper | Breaks mapper purity and makes the goldens conditional on the layout. Adapter substitution gives the same result with no mapper change |
| Remove the guard (trust reverse lookup fully) | On pathological layouts where the 4 characters cannot be found (non-Latin only, etc.), the ANSI codes go out as is and the `Cmd-W` kind of loss comes back |
| Hold back only `Cmd-Z` | Passes X/C/V through while knowing they also mismatch on Dvorak-like layouts |
| A whitelist of layout IDs | A missed variant is itself a false positive — half the vocabulary dies on a normal layout |
| delete/change with the `Delete` key | Nothing lands on the clipboard, which breaks "system clipboard = unnamed register" (consistency with `p`) |
| Reverse lookup of shifted characters too | For redo, the z keycode + Shift is enough, and macOS shortcut matching is based on the base character too |
