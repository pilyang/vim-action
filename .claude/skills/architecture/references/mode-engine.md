---
last-verified: 2026-12-13
paths:
  - Packages/VimActionCore/Sources/VimEngine
---

# Mode engine

## Flow

```mermaid
flowchart LR
    Key["Key (normalized input)"] --> N{"Ctrl-[ → Esc normalization"}
    N --> M{"mode"}
    M -->|insert| I["Swallow only Esc and go to Normal<br/>everything else is passthrough"]
    M -->|normal| C1{"Cancel check"}
    M -->|visualChar / visualLine| C2{"Cancel check"}
    C1 -->|no| S1["step: advance pending by one key"]
    C2 -->|no| S2["visualStep"]
    S1 --> O["EngineOutput<br/>decision + actions"]
    S2 --> O
```

The engine is the `VimEngine` target of `Packages/VimActionCore`, and the app target is its consumer. A pure Swift module goes in as a new target of this package rather than as another package.

> **why:** Import isolation is set by target dependency declarations, not by packages. Splitting into one package per module therefore gains no isolation and only repeats manifest and Xcode wiring.

## Types

| Type | Responsibility |
|---|---|
| `VimEngine` | `handle(_:) -> EngineOutput`. Its only state is `mode` and `pending: PendingCommand?`. The starting mode is `.insert` |
| `Key` | `base` + `modifiers`. Characters are `Base.char(Character)`; only special keys are cases |
| `VimAction` | Abstract action. `move` / `edit(Operator, TextRange)` / the selection family / `openLine` / `paste` / `undo` / `redo` / `scroll` |
| `EngineOutput` | The event decision (`swallow` / `passthrough` / `replace`) and an array of actions |
| `PendingCommand` | Partial parse state of a multi-key command. Keys fill the slots `count` / `op` / `opCount` / `prefix` |
| `Configuration` | Injected settings. The set of Normal escape modifiers |

- The full list of which key produces which action is owned by the fixtures in `VimEngineTests` and by `docs/KEYBINDINGS.md` (SSOT)

> **why:** Keeping pending as grammar slots rather than per-command cases lets operators, counts and objects grow without a combinatorial explosion. A key-sequence trie and a generic keymap were rejected — counts are unbounded and cannot fit in a tree, and the grammar "an operator takes a motion or object as its argument" is lost, so every `d`×`w` and `d`×`iw` combination would have to be registered one by one. Even if a user mapping feature arrives, the keymap is a separate layer in front of this builder.

## Normal processing order

1. **Normalization** — an exact match of `Ctrl-[` becomes `.escape`. It comes before the mode branch, so it is common to all three modes (why it is done in the engine: the `normalized(_:)` comment)
2. **Cancel check** — looked at before `step`. The policy reasons for this order and for the cancel check table below: [20260813_normal-cancel-escape-modifier-policy.md](../../decisions/references/20260813_normal-cancel-escape-modifier-policy.md)
3. **`step`** — advances pending by one step with this key. The result is one of three: extend (fill a slot and keep it), complete (output actions), invalid (a no-op that discards pending and the key together)

Cancel check:

| Input | With pending | Without pending |
|---|---|---|
| Exact match of Esc | Discard + swallow | passthrough (differs from Vim) |
| Escape modifier combo | Discard + passthrough + transition to Insert | passthrough + transition to Insert |
| Mapped Ctrl combo (`mappedComboKeys`) | Not an escape. Goes to `step` | Same |

- Esc with a modifier (`Cmd-Esc`) goes through the combo check, not the Esc check
- The modifiers that escape are injected with `Configuration.normalModeEscapeModifiers`. The default is `Cmd` and `Opt`; `Ctrl` is not included
- `mappedComboKeys` is derived from the keys of `normalCtrlCombos`. A new modifier mapping put in that table also adjusts the exception with it

Priority inside `step`:

1. Prefix completion (`g` after `g`, the object key after `di`/`da`)
2. `g` extend — the same path whether or not `op` is set. Without `op` it is the motion `gg`; with it, the linewise `dgg`
3. Operator pending — scope `i`/`a` → `opCount` digit → repeating its own key (`dd`) → the `opMotions` table
4. Top level — operator keys → line-end shorthands (`lineEndShorthands`) → mode switches → single edit, open, paste and undo → `normalCtrlCombos` → count digit → single motion → unmapped

- An unmapped key is swallow; an unmapped modifier combo is passthrough ([20260813_normal-cancel-escape-modifier-policy.md](../../decisions/references/20260813_normal-cancel-escape-modifier-policy.md))
- While an operator is pending, every key outside `opMotions` is invalid. `do`, `dp`, `du`, `ds`, `dD`, `d Ctrl-d` and `dv` are caught here without special cases

> **why:** `dv` means "force charwise" in Vim, but that is outside the v1 vocabulary. It is not interpreted as entering Visual and stays a no-op — so adding the real meaning later is a pure extension that does not break existing behaviour.

## Motions after an operator

Single-key motions live in one table, `opMotions`, with a kind attached. Only the multi-key `gg` is completed separately by the prefix mechanism.

| kind | Keys | Output range | Count |
|---|---|---|---|
| charwise | `w b e h l 0 ^ $` | `.motion` | Product of the two counts |
| linewiseRelative | `j k` | `.linewiseMotion` | Product of the two counts |
| linewiseAbsolute | `G` (`gg` is a prefix) | `.linewiseMotion`, always count 1 | Invalid if either is present |

- The count invalidity of `dgg` is checked at the second `g`. If it were filtered at the first `g`, that `g` would open a new pending

> **why:** `.linewiseMotion` is a case separate from `.motion`. `dj` is a linewise range that deletes two whole lines, but `.motion` has no such distinction, so the adapter could not recover the meaning.

## Counts

- The handling rules (count value / repeated output / ignored / invalid) are split by whether the Vim meaning can be expressed in the output. Table and reasons: [20260902_count-policy-expressibility.md](../../decisions/references/20260902_count-policy-expressibility.md)
- `0` is a motion (`lineStart`) when the relevant count slot is empty, and a digit place while accumulating
- The accumulation cap is `maxCount` (1,000); only scroll repetition uses `maxScrollCount` (33). Digits beyond the cap are ignored. The reasons for the values are in the comments beside the constants

## Edits and the Insert transition

- `x`, `s`, `S`, `D`, `C` and `Y` reuse the existing `.edit` output without dedicated cases. The adapter does not know about the shorthands
- When `.change` completes, the engine transitions to Insert on the spot (the `complete` helper). `a`, `A`, `o` and `O` also emit the transition together with their output
- The adapter must finish executing the deletion of a change before it handles subsequent events. Keys right after the transition are already passthrough, so if they land before the deletion the text goes wrong
- `a` → `charRightForAppend`, `A` → `lineEndForAppend`. `I` has the same target as `^` and reuses `lineFirstNonBlank`
- The charwise/linewise decision of `paste` and the execution means and cursor movement of `scroll` are the adapter's job

> **why:** Tying the transition to the adapter's completion of execution would make the engine aware of execution. So the transition happens at completion time, and ordering is left to the execution layer to guarantee. The engine also does not imitate the Vim special case where `cw` behaves like `ce` — whether the cursor is on whitespace can only be judged by knowing the buffer.

> **why:** There are dedicated append cases because `l` and `$` stop on the last character while `a` and `A` go past it. If they shared cases, the adapter could not tell them apart at the end of a line.

> **why:** Scrolling is not in `Motion` because it is not a caret movement. Mixed into `Motion`, it becomes a surface for accidentally landing in `opMotions` and producing `d` + scroll.

## Visual

- The output contract (the selection family of actions, the enter/switch/exit signals, `y` carrying `clearSelection`) and its reasons: [20260723_visual-output-contract.md](../../decisions/references/20260723_visual-output-contract.md)
- Only counts and the `g` prefix accumulate in pending. There is no operator pending, and selection actions complete immediately
- The cancel check is the same as Normal, except an exact match of Esc means discard pending + `clearSelection` + return to Normal
- There are no Ctrl combo mappings. An unmapped combo is passthrough; an escape combo exits to Insert
- Only `S` looks at the mode. In visualLine it produces the same output as `c`; in visualChar it is the composite `[switchSelectionWise(linewise: true), edit(.change, .selection)]`
- How the adapters fulfill this contract (anchor collaborator, re-anchor, read-failure fallback) is in [keyboard-adapter-visual.md](keyboard-adapter-visual.md) and [ax-adapter.md](ax-adapter.md)

> **why:** The charwise `S` composite sends `Cmd-X` right after the re-anchor sequence. The only gap between actions is the keyboard adapter's 2ms chunk gap, but dogfooding the Notion keyboard path showed 0 destructive failures, so no inter-action pacing rule was added. If another app reproduces a cut before the selection lands, it is added to the adapter.

## Invariants and constraints

- The engine target does not import macOS frameworks (Foundation at most). `EngineInvariantTests` inspects the sources
- The engine does not make AX calls, synthesize key events or recognize the frontmost app. Such logic goes to the resolver or the dispatcher
- Consumers do not switch exhaustively over `VimAction`. They absorb it with `default:` so they survive added cases
- Shift is not in `Key.modifiers`. Shift already applied to a character (`$`, `G`, `^`) arrives as that `Character`, and modifiers carry only Ctrl/Option/Command. This is the contract between the tap layer and the engine
- Pending is resolved only by the next key and has no timeout. The same key sequence always produces the same output

> **why:** Discarding pending and the key together on an invalid continuation matches Vim. Reprocessing the second key as new input would keep the movement on a typo, but it creates a path where one key is interpreted twice. A timeout would break determinism, so there is none.

> **why:** Without macOS dependencies the engine is deterministic and fully tested without a real app. Because the engine does not know how execution happens, the two adapters become replaceable consumers.

> **why:** The engine tests use Swift Testing. Binding a fixture table to `@Test(arguments:)` reports each fixture as an independent case, while XCTest needs a manual loop that blurs the unit of failure. Only the UI test target stays on XCTest.
