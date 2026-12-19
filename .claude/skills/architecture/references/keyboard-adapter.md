---
last-verified: 2026-12-14
paths:
  - VimAction/KeyboardAdapter.swift
  - VimAction/MotionKeyMapper.swift
  - VimAction/EditKeyMapper.swift
  - VimAction/CommandKeyMapper.swift
---

# Keyboard adapter

The Keyboard strategy synthesizes only keys the app already knows, so it is a fallback that works everywhere. It does presume the standard text key bindings, though, so in apps where Opt-arrow combos behave differently from the standard (observed in TextEdit and others) motions go off, and handling that is the job of the AX adapter or a profile override. Three risk axes (element misreports, layout, stale reads) are blocked by default-deny filtering, behaviour-checked substitution and "read only as the basis for branching" respectively.

Its place in dispatch is in [strategy-dispatch.md](strategy-dispatch.md), the read primitives and derived queries in [focus-and-dispatch-reads.md](focus-and-dispatch-reads.md), the landing of the delegated part of an AX hybrid in [ax-adapter.md](ax-adapter.md), the propagation of profile overrides in [profiles-and-config.md](profiles-and-config.md), chunked posting, the abort latch and atomic groups in [reentrancy-and-safety.md](reentrancy-and-safety.md), and Visual sessions in [keyboard-adapter-visual.md](keyboard-adapter-visual.md).

## Flow

```mermaid
flowchart TD
    A["VimAction"] --> F["if beginSelection:<br/>forget session wise and session path"]
    F --> D{"actions: disable?"}
    D -->|yes| DP[".disabledByProfile"]
    D -->|no| G{"filtering gate<br/>(effectiveFamily)"}
    G -->|caught| U[".unsupported"]
    G --> L{"layout gate<br/>can the needed characters be reverse-looked-up?"}
    L -->|no| LB[".layoutBlocked"]
    L --> AX{"usesAXWrite?<br/>(original family)"}
    AX -->|yes| AXP["AX write — ax-adapter.md"]
    AX -->|no| M["four mappers → [KeyStroke]"]
    AXP -.->|unproven delegation| M
    M --> P["key code substitution right before posting<br/>CGEvent pairs, flags assigned explicitly"]
    P --> Q["chunked, paced posting"]
```

## Element family and filtering

- `ElementFamily` has four values, `.textArea` / `.textField` / `.nonText` / `.unresolved`, and the resolver reports it. `.unresolved` is the state right after an app switch, before the first read has landed, and is a value separate from the fallback `.textArea`
- The family does not diversify sequences; it only decides whether to filter. `.textField` uses the same sequences as `.textArea` for edits, Visual, paste and undo

> **why:** In a single-line field the same sequences converge naturally. A dedicated branch would make the failure direction asymmetrically worse when the role is misreported.

The filtering table — everything the family actually decides:

| Action | `.textArea` | `.textField` | `.nonText` | `.unresolved` |
|---|---|---|---|---|
| `.move`, `.scroll` | post | post | **post** | **post** |
| `.edit`, the four Visual actions, `.paste`, `.undo`, `.redo` | post | post | `nil` skip | `nil` skip |
| `.openLine` (`o`/`O`) | post | **`nil` skip** | `nil` skip | `nil` skip |

- The engine has already swallowed the key, so a skip does nothing at all
- A filtering skip is counted as `.unsupported`, and the summary log carries the resolved family, which tells "not implemented" apart from "filtered on purpose"

> **why:** The risk axis is not "is it non-text" but "is it a command the app already knows" — in Finder `p` pastes files, while arrows are harmless and useful. `.unresolved` shares the column with `.nonText` by the rule that risky vocabulary is held back while the family is unknown, and motions and scrolling are not blocked because this window opens on every app switch ([20260801_element-family-resolution.md](../../decisions/references/20260801_element-family-resolution.md)).

### force-text

- There are two families: key-mapping (element-aware, consulting the resolver; the default) and force-text (always the TextArea sequences)
- force-text is only an explicit choice through the profile's `keyboard_family: force_text`. There is no automatic detection or automatic fallback
- It is implemented as substitution of the effective family. The local `effectiveFamily` at the entry of `mapping` flows only to the keyboard execution side (the filtering gate, the mapper calls, the `.nonText` lockout inside the mappers, the entry point of the hybrid's delegated part)
- `usesAXWrite` and the family check on the AX branch use the original family. If the substitution leaked into AX, AX writes would go to non-text elements and the `.unresolved` window would be breached
- The keyboard execution produced by an AX demotion or an `unproven` delegation is a sequential fall-through inside the same `mapping` call, so it inherits the substitution naturally (regression test `KeyboardAdapterForceTextAXTests`). The family shown in the execute summary log is the original, for auditing

> **why:** force-text is never chosen automatically because it gives up non-text filtering (the layer that blocks `dd` in Finder) — an automatic choice would promote a single resolver misreport into a destructive sequence, and over the whole dogfooding period it was needed 0 times. Strategy (AX/keyboard) and family (element-aware/bypass) are separate axes, so it is a `keyboard_family` field, not a `strategy` value.

## Gate placement and non-QWERTY

- The filtering gate is in one place, the very top of `KeyboardAdapter.mapping(for:family:)`, not in the mappers. Only the `.nonText → nil` lockout remains on the mapper side
- The `actions:` disable, filtering and layout gates come before the side effects (`recordEdit`, reading the clipboard ahead). Forgetting the session wise and session path is not a record, and comes even before those gates

> **why:** As a mapper, the gate could not come before the three side effects — `.move` is family-independent by contract, `.edit` has `recordEdit` remember the wise when posted, so an edit that will not be posted would pollute `p`, and `.paste` reads the clipboard before the mapper, so filtering would be miscounted as "no text" (`.skipped`).

- Each time `KeyTranslator` fills the layout cache, it caches `hasQwertyCommandKeys` from a behaviour check on key codes `kVK_ANSI_Z/X/C/V` (does translation give the expected character — not a whitelist of layout IDs), and, by reverse lookup over key codes 0–50, the actual key codes that produce `z/x/c/v` in a second locked box, `commandKeyCodes`. The two values share the update trigger and lifecycle, so there is no window in which they disagree
- Actions that synthesize character command keys (`.edit`, `.paste`, `.undo`, `.redo`) read the layout state once per action. QWERTY passes; on non-QWERTY the logical ANSI key codes 6/7/8/9 are substituted with the reverse-looked-up key codes right before posting (flags preserved)
- If a character the reverse lookup lacks is needed, the action is held back (`Mapping.layoutBlocked` — the last line of defense on the data-loss axis where `Cmd-Z` goes out as `Cmd-W` on AZERTY)
- Mappers emit ANSI constants as logical key codes (mapper purity, goldens unchanged). Actions that use only arrows and Return do not go through this axis ([20260806_non-qwerty-command-key-handling.md](../../decisions/references/20260806_non-qwerty-command-key-handling.md))

## Common mapper contract

- Key sequences are built by four pure mappers (`MotionKeyMapper`, `EditKeyMapper`, `VisualKeyMapper`, `CommandKeyMapper`), and the adapter turns `[KeyStroke]` into CGEvent pairs and posts them
- CGEvent conversion is all-or-nothing per action. If creating even one stroke fails, the whole action is dropped with an error log (a partial sequence is destructive)
- Synthetic events assign flags explicitly on both keyDown and keyUp (empty flags included). The default flags of a nil-source event are the physical modifiers at execution time, so without the assignment they leak in

| Skip | Meaning | Counted as |
|---|---|---|
| Mapper `nil` | Unsupported | `.unsupported` + summary DEBUG log |
| `.skipped` | Supported, but this input has nothing to post | Its own log at the place that knows the reason |
| `.layoutBlocked` | Non-QWERTY hold | Separate summary |
| `.disabledByProfile` | Profile disable | Separate summary |

- If the four mix, a reviewer reads implemented vocabulary as unimplemented and user settings as bugs
- Edit and Visual have three classification probes (motion and command have two). `classifyEdit`/`classifyVisual` ask in this order: ① the call with the refinement input passed → ② the refinement probe (requery without the input; a value means `.skipped`) → ③ the builtIn probe (`profile: .empty`, no refinement input)
- The structure enforces that order. Each function has only one place that takes the refinement input, and `anchor` in `VisualKeyMapper.keyStrokes(...anchor:)` has no default, so a call site that leaves out the state fails to compile

> **why:** Once mappers take reads, `nil` has two meanings: "unsupported" and "no post, proven by refinement". If the order slips, a refinement result is miscounted as `.unsupported`.

## Motion mapper — `MotionKeyMapper`

- Returning an array is the contract. Growing one motion into an N-stroke combination is a matter of swapping a table element
- Under the caret model, where there is no primitive the mapper combines and converges: `w` = `Opt-→,Opt-→,Opt-←`, `^` and `I` = `Cmd-←,Opt-→,Opt-←`, and the append family converges naturally with `l` and `$`
- `selectionStrokes(for:)` is the motion mapping with `.maskShift` added, and edit selections and Visual extensions reuse it as is. An improvement to the motion mapping propagates to edits and Visual at the same time
- Accepted edge: `^` and `I` on a tab-indented line regress to `0` in the Chromium family (cause and rejected alternatives in the `.lineFirstNonBlank` comment). Chromium browsers always take the keyboard path under auto, so it remains in real use

## Edit mapper — `EditKeyMapper`

- Every edit has one shape: select the range with Shift+motion, then one operator stroke (delete and change = `Cmd-X`, yank = `Cmd-C` + `←` collapse). The only per-motion special case is `cw`→`ce`
- Linewise rounding is per operator (delete/yank include the newline, change keeps the line). At the document end one empty line remains
- The stateless `iw` sequence is 3 strokes (`Opt-→,Opt-←` then `Shift-Opt-→`). When the read succeeds, the refinement table below splits the cases, and the only stateless edge left is a run of two or more blanks or punctuation characters
- `.selection` (Visual `d`/`y`/`c`) is one operator stroke with no selection strokes and is outside the family branch. Yank does not add `←` either — the following `clearSelection` owns the collapse
- An edit group of a single chunk (≤8 strokes) is paced at 5ms between strokes (`editGroupPaced`). Count bursts (`500x` = a single group of 501 strokes) and the hybrid's delegated part (`[Cmd-X]`/`[Cmd-C, ←]`) are unpaced

> **why:** The meaning of the operator and of the yank collapse `←` depends on the preceding strokes having landed. In a zero-gap burst in Notion, a `Cmd-C` sent before the selection landed blew up as "`Cmd-C` without a selection = copy the whole block" (measured with `y$` — the `Cmd-X` of `D`/`C` is destructive on the same axis). The hybrid's delegated part has no such axis, because its prefix is an AX write + read-back verification ([20260831_stroke-pacing-scope.md](../../decisions/references/20260831_stroke-pacing-scope.md)).

### Refinement table

When the read proves a condition the sequence changes; when it cannot, the stateless sequence goes out as is.

| Motion / range | Proven condition | Result |
|---|---|---|
| `charRight` | at line end & the line has characters | one `Shift-←` stroke — **edge 1** |
| `charRight` / `charLeft` | remaining characters `r < count` | `Shift-→ × r` / `Shift-← × r` |
| `wordForward` | no word start after the caret | one `Shift-Opt-→` stroke (= `ce`), regardless of count — **edge 3** |
| `.linewiseMotion(.lineUp, n)` | lines above `< n` | invalid — **edge 2** |
| `.linewiseMotion(.documentStart)`, `op != .change` | last line | prefix becomes `Cmd-→` (= the `cgg` sequence) — **edge 4** |
| `.textObject(.word(.inner))` | the caret's run is 1 character / at line end && the previous run is `keyword` | one `Shift-→` stroke / one `Shift-Opt-←` stroke |
| `wordEndForward`, `cw` retarget, `count == 1` | caret on the last character of its run / at line end (document end included) | one `Shift-→` stroke / one `Shift-←` stroke |
| invalid (Vim no-op) | `charRight` at line end & empty line, `charLeft` at line start (document start included), `wordEndForward` at document end, `wordBackward` at document start, `lineEnd`/`lineStart` at line end/start, `lineFirstNonBlank` with the caret on the first non-blank, `cw` retarget in an empty document | skip |

- All of these fire only with a caret (`selection.length == 0`). A live selection cannot prove the starting point
- Invalid is mapper `nil` → adapter `.skipped`, and no selection strokes go out either. The default is "not proven = the existing sequence", so no silent suppression or silent reassembly happens
- The check in the `cw` row goes through the same `cw` retarget function as the sequence, and that function also returns whether it retargeted. A real `ce` or `de` never enters the `cw` row
- Only at the line end does it follow Vim's block cursor model: `charRight` (edge 1) and the word vocabulary `iw` and `cw`. The word vocabulary picks "the thing the cursor is on", so the model choice closes inside the action, and motions stay on the caret model
- Only the line-end case of `iw` is limited to `keyword`, because `Opt-←` skips punctuation

> **why:** It is not widened to motions because the line-end meaning of every motion would shift by one and the execution layer on top of the caret model would have to be rewritten. The document end is also a line end, so `x` and `cw` work at the document end too (no separate rule for the last line only) — only empty lines and empty documents are invalid. Blocking line-end `iw` as `.invalid` was rejected: `.invalid` means only "invalid in Vim", and line-end `diw` is a valid command in Vim that deletes the previous word.

> **why:** A reassembled result is one of: position-relative, a subset of the existing sequence, or a constant single stroke. There are no strokes proportional to an offset, so even with a stale read between `execute` calls the worst case is no worse than the existing behaviour, and reassembly never makes a sequence longer than the existing one, so nothing newly runs into the atomic group or chunk rules. The one exception is the direction reversal of edge 1 (one character to the left, explicitly accepted) ([20260803_keyboard-refinement-stale-read-direction.md](../../decisions/references/20260803_keyboard-refinement-stale-read-direction.md)).

### Accepted edit edges

- The document-boundary saturation edges (line merge from `x` at line end, `dk` on the first line deleting the line below, selection reversal of `dw` on the last word, `dgg` missing on the last line, zero-width `Cmd-X`) are resolved by the refinement table only on the read-success path. They remain in apps where the read fails (always in Slack and VS Code)
- Linewise in a soft-wrapped paragraph (`dd`, `cc`, `yy`, `dj`, `dk`) works per screen row. The refinement's line checks also go by logical line, so they do not apply in the middle of a wrapped paragraph (the missing direction) ([20260803_keyboard-linewise-visual-lines-soft-wrap-accepted.md](../../decisions/references/20260803_keyboard-linewise-visual-lines-soft-wrap-accepted.md))
- Notion assigns `Shift-Cmd-↑/↓` to moving blocks, so `dG`, `cG`, `yG`, `dgg`, `cgg`, `ygg` and Visual `vgg`, `vG`, `Vgg`, `VG` move blocks instead of selecting (destructive). There is no other standard key that selects to the document end
- This conflict remains — Notion is on the auto deny list, so it takes the keyboard path by default, and the bundled `notion.id.yaml` neither overrides nor disables `document_start`/`document_end`
- Users can block `document_start` and `document_end` with `disabled` in the profile's `motions:`. That also turns off the `gg`/`G` movements

## Command mapper — `CommandKeyMapper`

| Command | keyboard sequence | Note |
|---|---|---|
| `o` / `O` | `Cmd-→, Return` / `Cmd-←, Return, ↑` | Apps where `Return` sends are the job of the profile `open_line` override |
| charwise `p` / `P` | `→` + `Cmd-V`×n / `Cmd-V`×n | The `→` of `p` is omitted when the line end is proven |
| linewise `p` / `P` | `Cmd-→, →, Cmd-←` + `Cmd-V`×n / `Cmd-←` + `Cmd-V`×n | The trailing `Cmd-←` of `p` is an idempotent corrector |
| `u` / `Ctrl-r` | `Cmd-Z` / `Shift-Cmd-Z` | Undo unit of synthesized edits: [20260726_undo-unit-cmdz-policy.md](../../decisions/references/20260726_undo-unit-cmdz-policy.md) |
| Scroll | `↓`/`↑` × line count | Ladder below |

- It delegates to one command key the app knows, and the only thing we assemble is the position prefix. Every prefix reuses `MotionKeyMapper`
- The keyboard entry points put the prefix on top of the entry points of the AX hybrid's delegated part (`openLineDelegatedStrokes` and `pasteDelegatedGroups` — `Return` (+ the `↑` of `O`) and `Cmd-V`×count without the prefix). `appendsLine` is where the hybrid's `[Return, Cmd-V]` synthesis switches on
- The newline helper (`newLine`) returns an optional. `nil` lumps together "no override" and "disable", so it does not fail open to the default `Return`; `ResolvedProfile.newLineDisabled` answers the check

> **why:** The contract "the hybrid swaps out only the prefix" is enforced by having both paths go through the same functions. If they diverged, the `.textField` gate and the `open_line`/`paste` overrides would apply to one side only.

### Scroll

- There is no native command to delegate to, so this is the only part of this mapper that does not use a command key ([20260730_scroll-arrow-repetition.md](../../decisions/references/20260730_scroll-arrow-repetition.md))
- The repeat line count is a ladder per extent: explicit profile value > exact AX viewport value > code constants 15/30
- The viewport is read by a separate primitive, `ViewportReader`. It is the difference + 1 of the `AXLineForIndex` display line numbers at both ends of `AXVisibleCharacterRange`, so its unit matches the visual lines the arrows walk, and a whole-document-visible answer is rejected as a misreport (`provenViewport`: `visible.length >= characterCount` → `nil`)
- The formulas are Vim's: half = viewport/2, full = viewport − 2. AX-derived values are clamped with `min(max(1, n), 200)`, and the group is unpaced (a drop fails in the "scrolls less" direction, which is harmless)
- With an explicit value the viewport is not queried (`scrollConsultsViewport(extent:profile:)`). The 12/24 in the bundled Notion profile is the second line of defense for an app that misreports
- `ViewportSnapshot` is lazy, memoizes failures too, and lives once per execute — the viewport height does not change within a burst, so it deliberately departs from the per-action contract of `FocusedTextSnapshot`
- Read failure, not exposed (Slack, VS Code) and no pid fall back byte-identically to the existing ladder (profile → constant). The refinement creates no new `nil`, so the probes stay at two

> **why:** In the Slack composer, repeated `↑` saturating at the first line and then moving on to message selection is Slack's native behaviour (pressing `↑` by hand does the same). Putting `scroll: disabled` in the bundled Slack profile would also lose scrolling of the channel body, so it was left out; if it hurts, the user profile is the way to adjust it.

### Paste

- The `→` of charwise `p` is omitted when the read proves the caret is at the line end (line-end cursor model — `→` saturates to the next line and `xp` pushes the character over). The predicate is `pasteConsultsFocusedText` (true only for charwise `p`), and a failed proof keeps the existing prefix
- `.paste` groups are subject to pacing. Multi-stroke prefix groups were dropped in bursts
- Assembling the whole prefix belongs to the keyboard path alone. In the AX hybrid the AX caret prefix takes its place, and omitting the line-end prefix and the trailing idempotent corrector stay keyboard-only
- The paste unit (wise) is decided by `PasteWiseResolver` — a stateful collaborator owned solely by the serial post queue
- The priority is "what we know first". Every edit that writes the clipboard remembers the wise of its contents together with `NSPasteboard.changeCount` when it is posted (`.groups`) (`recordEdit`), and at paste time, if the count went up by exactly 1, that memory is used
- Record table: `.line`/`.linewiseMotion` with `op ≠ change` = linewise, change on any range = charwise, `.motion`/`.textObject` = charwise, an unknown range = not recorded ([20260806_paste-wise-resolution.md](../../decisions/references/20260806_paste-wise-resolution.md))
- For `.selection` (Visual `d`/`y`/`c`) the session decides the wise. The values of posted `beginSelection(linewise:)` and `switchSelectionWise(linewise:)` are noted with `noteSelectionWise`, and `recordSelectionEdit()` consumes them
- "begin = reset" is restored by `forgetSelectionWise` ahead of the gates, regardless of posting. A filtered begin leaves no note, so without forgetting, the previous session's wise would be recorded by mistake
- Everything else is the fallback of the pure function `PasteWise(clipboardText:)`, a trailing-newline heuristic (for external copies only). All pasteboard access goes through `Clipboard` (an injection seam), and no text means an honest skip

> **why:** The session wise tracks the truth on screen, not the engine state. A skipped switch must leave the wise unchanged too to match the content, and since it does not depend on AX it works on the fallback path as well.

Accepted deviations:

- The charwise `p` paste at the start of the next line from the line end remains only on the read-failure fallback
- A linewise `p` on the last line regresses to `P` (one line up, structure intact — `→` saturates at the document end and the trailing corrector chooses a position error over damage; reproduced with `ddp`). It remains on the whole keyboard path (including keyboard-strategy apps where reads work) and in `.textField`; only the AX hybrid resolves it with the `[Return, Cmd-V]` synthesis
- charwise `P` overwrites a live selection. `3p` is 3 undo units. In a soft-wrapped paragraph `O` cannot create an empty line

## Invariants and constraints

- Reads are the basis for branching, not for stroke counts — keyboard path only. No strokes proportional to an absolute offset; the only exception is edge 1
- Mappers are pure and do not know the config vocabulary (`VimActionConfig`). ANSI constants are logical key codes
- "Supported ⟹ not an empty sequence" — none of the four mappers returns an empty array. With nothing to post, it is `nil` (honest skip)
- Gates come before side effects, and remembered state (`recordEdit`, `noteSelectionWise`, Visual anchor updates) is kept only for posted actions
- The `force-text` substitution reaches only the keyboard execution side — the family check on the AX path always uses the original family
