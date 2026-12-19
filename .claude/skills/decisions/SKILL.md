---
name: decisions
description: >
  The weighty technical decisions of VimAction (a macOS app for system-wide Vim key bindings) — the reasons
  and the rejected alternatives — recorded and looked up.
  Use whenever: (1) something already decided is about to be changed or reverted — BEFORE touching
  the structure, the execution strategy, the engine output contract, the safety mechanisms, the config schema,
  build and distribution, check the table below first, even when the user never says "decision";
  (2) someone asks why it was decided that way — "why did we go with X?", "왜 X 로 결정했었지?",
  "예전에 어떻게 하기로 했더라?", "이거 언제 바뀐 거야?";
  (3) alternatives were compared and one was rejected, or the user says "let's switch from X to Y",
  "record this decision", "X 대신 Y 로 바꾸자", "이 결정 기록해줘".
  Recording happens only after the user approves. The current structure itself belongs to the architecture skill, work in progress to the plans skill.
metadata:
  context-kit-baseline: "2"
  context-kit-language: "en"
---

# Decisions — the reasons behind choices that must not be reverted

Purpose: keep the "why" that cannot be learned even after reading the code, the tests and the structure documents.
The more documents there are, the harder the needed decision is to find and the more there is to read each time. So record little. Not recording is the default.

Division of roles:
- This skill: "why it was decided that way"
- architecture skill: "what is the structure now"
- plans skill: "what is being worked on now"

## Recording criteria

The question: "Without this record, would someone who has read the code, the tests, architecture and CLAUDE.md take this for a mistake and revert it?"

Record only when **all three** conditions hold.

1. The reason cannot be read anywhere in the repository. If the code, the tests, architecture or CLAUDE.md already carry it, do not record
2. There is a real pull to revert it. A more common or more plausible-looking alternative exists. A choice with no alternative is not a decision
3. It does not fit in a lighter place. Try the table below from the top; only what reaches the bottom is written here

| Content | Where it goes |
|---|---|
| The fact that the behaviour is this | A test (for the engine, the `VimEngineTests` fixtures) |
| The reason for one spot in the code | A code comment |
| One to three lines of reason beside a structure | A why note in architecture |
| A rule that always holds | CLAUDE.md |
| What fits in none of the above | decisions |

What reaches the last row: explaining the rejected alternatives with their reasons takes more than three lines, it spans several structure documents, or it is a decision about direction with no structure to attach to.

Record:
- A choice of structure or direction where a plausible alternative was rejected for a reason
- A choice whose reason is a measurement. Keep the conditions and the numbers
- A choice whose reason is an outside constraint the code does not show (macOS and TCC behaviour, the lies of an app's AX implementation, signing and distribution requirements)
- A choice to deliberately differ from Vim's behaviour. The reason must remain, or it will later be fixed as a bug

Do not record:
- Following Vim's behaviour as it is, or the definition of how a feature behaves → a test or architecture
- Tuning values (timeouts, radii, counts) → the constant in the code and a comment beside it. Record only when a measurement rejected an alternative, under "a choice whose reason is a measurement"
- A phenomenon seen while dogfooding → a test that reproduces it, or the invariants and constraints in architecture
- Order of work, how it is split into pull requests, schedule → plans
- Conventions → CLAUDE.md
- Rules for maintaining documents and skills → written directly into that SKILL.md

## Recording procedure

1. Do not record on your own. At the end of the work, propose a candidate as "one line of decision, plus why it meets the three conditions", and write only what the user approves. Even when the user says "record this", if it falls short of the criteria, propose the lighter place first
2. One pull request usually has zero candidates. With two or more, first suspect that the definition of a feature's behaviour has mixed in
3. Copy `references/_template.md` to `references/yyyymmdd_<kebab-case-slug>.md`. The date is the day of the decision; confirm it with `date +%Y%m%d`
4. One document is one decision, up to 40 lines. It holds only the decision, the reasons and the rejected alternatives. No story of the review, no list of code paths, no pull request numbers. Past 40 lines, first check whether narrative or a second decision has mixed in
5. Add a row to the matching area section of the table below. Within a section, insert it in file-name order (which is decision-date order). Do not append at the end: branches that each append end up editing the same line and conflict
6. If the structure is affected, update the architecture reference in the same turn and link this document from its why note

## When a decision changes

Changing a decision is the same as recording one: only after the user approves. When proposing, show the result of the test below together with the handling it leads to. If the user picks the other handling, follow that.

The test — has the old decision document gone out in a release:

```bash
git tag --contains $(git log --diff-filter=A --format=%h -1 -- <old decision document path>)
```

No output means it is not yet in effect; a tag means it is in effect. A document that is not committed yet is also not yet in effect.

| Situation | Handling |
|---|---|
| A decision not yet in effect changes | Rewrite the same file as the new decision. If the topic or the decision date changed, rename it with `git mv` |
| A decision not yet in effect goes away | Delete the file and its row in the table |
| A decision in effect is overturned (the same when only part is overturned) | Write a new document, put a one-line marking on the old one, remove the old row from the table. The old file stays |

When rewriting a decision not yet in effect:
- It was never in force, so do not write a `Previous decision` section
- If the dropped option is a plausible alternative, keep it as one row in the `Rejected alternatives` table

When overturning a decision in effect:
- The new document holds the **whole** current decision on that topic. Move over what is still valid in the old document and the alternatives that are still rejected. Do not create partial supersedes
- In the new document's `Previous decision` section, link the old document and write in two or three lines what it was and why it changed
- Put one line at the very top of the old document: `> Superseded by [yyyymmdd_new.md](yyyymmdd_new.md)`. Leave its body as it is
- Do not hang tails such as "(… partly superseded)" on rows of the table
- Exception — when the old document holds several independent decisions in one file and cannot be replaced as a whole, keep it in the table and rewrite its row to what remains valid. At the very top of the old document put `> Superseded (partial) by [...](...) — <the part overturned>`

In every case, before renaming or deleting a file or removing its row, find the links that point at it and fix them together. Citations also live in source comments, so search the whole repository:

```bash
git grep -n "<old file name>"
```

If a why note in architecture points at the old document, point it at the new one.

## Looking up

- Pick only the related documents from the table below. Do not read them all
- The documents in the table are the decisions currently valid. If it is not in the table, no decision is recorded. Do not answer by guessing a reason from the code. Say there is none
- A file in `references/` that is not in the table is an overturned decision. Read it directly only when investigating "why was it that way then, and why did it change". Deleted documents are in git: `git log --diff-filter=D --name-only -- .claude/skills/decisions/references`

## Writing rules

- A row of the table is one line of about 60 characters stating the decision. Reasons, alternatives and change history stay in the document
- One bullet is one line. Comparing alternatives is a table
- When the table passes 40 rows, tell the user before writing a new one and ask them to confirm. It is not a limit; it is a sign that the recording criteria may be leaking

## Project adjustments

When a rule in this file is changed, write here what changed and why. What is written here overrides the rules above.

- The old documents were merged by topic and rewritten on 2026-12-13. A file added then can test as not yet in effect under the command above. If the document's `Decided` date is earlier than the date of the last release tag, judge it in effect. Delete this line when the next release tag is made
- The description carries its trigger phrases in both English and Korean. The documents are in English, but the user talks to the agent in Korean

## Decision table

One section per area: a `###` heading with the area's name, then its own table with the header below. Within a section, file-name order. When no section fits, make a new one.

### Build, config and distribution

| Decision | Document |
|---|---|
| Config is user-owned YAML in ~/.config — seeded, no merge, manual reload | [20260802_config-files-user-owned-yaml.md](references/20260802_config-files-user-owned-yaml.md) |
| App Icon is an Icon Composer `.icon` alone — legacy forces a gray plate | [20260802_app-icon-icon-composer-only.md](references/20260802_app-icon-icon-composer-only.md) |
| Profile overrides are per motion + the action's own key; disable is a mapping value | [20260802_profile-override-model-v1.md](references/20260802_profile-override-model-v1.md) |
| Settings storage boundary — file=YAML, app state=UserDefaults, UI writes are line edits only | [20260809_settings-storage-boundary-and-ui-writes.md](references/20260809_settings-storage-boundary-and-ui-writes.md) |
| Deployment target is macOS 14.0 — floor with no code change, CI floor gate, cask arm64 guard | [20260812_deployment-target-macos-14.md](references/20260812_deployment-target-macos-14.md) |

### App shell — on-screen mode indicator

| Decision | Document |
|---|---|
| Indicator anchor is a caret→element→window ladder, updated only by events | [20260906_mode-indicator-anchor-ladder.md](references/20260906_mode-indicator-anchor-ladder.md) |
| Indicator flashes on a switch + always shows outside Insert; only the flash can be opted out | [20260914_mode-indicator-display-policy.md](references/20260914_mode-indicator-display-policy.md) |

### Event tap — entry, translation and lifetime

| Decision | Document |
|---|---|
| The tap lives on the main run loop; the light-callback invariant keeps it alive | [20260725_tap-main-runloop-and-callback-light.md](references/20260725_tap-main-runloop-and-callback-light.md) |
| Secure Input only blocks delivery — revive first; SEI is a display distinction | [20260726_secure-input-delivery-only-revive-first.md](references/20260726_secure-input-delivery-only-revive-first.md) |

### Engine — modes, grammar and cancel

| Decision | Document |
|---|---|
| Normal checks cancel/escape before mappings; unmapped modifier combos: pass-through or escape | [20260813_normal-cancel-escape-modifier-policy.md](references/20260813_normal-cancel-escape-modifier-policy.md) |

### Engine — output contract (VimAction vocabulary)

| Decision | Document |
|---|---|
| Visual outputs selection-family actions and signals entry, switch and exit explicitly | [20260723_visual-output-contract.md](references/20260723_visual-output-contract.md) |
| Count handling depends on whether the output can express Vim's meaning | [20260902_count-policy-expressibility.md](references/20260902_count-policy-expressibility.md) |

### Kill switch and runaway protection

| Decision | Document |
|---|---|
| The kill tap is an active HID tap on its own thread; it verifies enabling instead of a watchdog | [20260726_kill-switch-tap-installation-lifecycle.md](references/20260726_kill-switch-tap-installation-lifecycle.md) |
| Kill switch is one-way off, cuts independently of main, persists, fires even when held | [20260801_kill-switch-trigger-semantics.md](references/20260801_kill-switch-trigger-semantics.md) |

### Execution layer — wiring, mappers and key sequences

| Decision | Document |
|---|---|
| Scroll repeats ↓/↑ — page keys snap back on the next motion (measured) | [20260730_scroll-arrow-repetition.md](references/20260730_scroll-arrow-repetition.md) |
| Non-QWERTY: logical ANSI keycodes reverse-looked-up just before posting; held back on failure | [20260806_non-qwerty-command-key-handling.md](references/20260806_non-qwerty-command-key-handling.md) |
| Paste wise: our edit memory (delta-1) first, trailing newline as fallback for outside copies | [20260806_paste-wise-resolution.md](references/20260806_paste-wise-resolution.md) |
| 5ms stroke pacing only for landing-dependent groups — not scroll or count bursts | [20260831_stroke-pacing-scope.md](references/20260831_stroke-pacing-scope.md) |

### Execution layer — Visual sequences

| Decision | Document |
|---|---|
| keyboard Visual re-anchors from anchor state; stateless fallback when it cannot prove | [20260805_keyboard-visual-anchor-reanchor-stateless-fallback.md](references/20260805_keyboard-visual-anchor-reanchor-stateless-fallback.md) |

### Execution layer — AX adapter

| Decision | Document |
|---|---|
| AX writes only position/range and delegates commands — write → post order, read-back verification | [20260809_ax-writes-position-delegates-commands.md](references/20260809_ax-writes-position-delegates-commands.md) |
| AX offsets follow the caret model and logical lines; Vim-exact where the table is silent | [20260810_ax-offset-semantics-caret-model-vim-exact.md](references/20260810_ax-offset-semantics-caret-model-vim-exact.md) |
| AX Visual session pins its path on entry — no stateless fallback mid-session | [20260810_ax-visual-session-path-pinned-no-stateless-fallback.md](references/20260810_ax-visual-session-path-pinned-no-stateless-fallback.md) |
| AX write failures: whitelist classification, no fallback, stop on anything but `.success` | [20260813_ax-write-failure-whitelist-no-fallback-axes.md](references/20260813_ax-write-failure-whitelist-no-fallback-axes.md) |

### Execution layer — auto strategy and probe

| Decision | Document |
|---|---|
| auto verdict: async pid-lifetime cache, refuted only by `.axUnavailable` runtime demotion | [20260813_auto-verdict-pid-lifetime-and-runtime-demotion.md](references/20260813_auto-verdict-pid-lifetime-and-runtime-demotion.md) |
| On a cold probe failure, write `AXManualAccessibility` once per pid and retry with backoff | [20260814_probe-electron-tree-wake.md](references/20260814_probe-electron-tree-wake.md) |
| auto probe proves element, geometry, read and settable without changing values | [20260818_auto-probe-default-deny-signals.md](references/20260818_auto-probe-default-deny-signals.md) |
| auto layer 1 — measured deny list and https-handler browsers are untrusted with no AX contact | [20260818_auto-probe-layer1-deny-list-and-browser-class.md](references/20260818_auto-probe-layer1-deny-list-and-browser-class.md) |

### Accepted edges — keyboard path

| Decision | Document |
|---|---|
| undo delegates to `Cmd-Z` — a synthetic edit is 1 undo unit (measured); only change accepts 2 | [20260726_undo-unit-cmdz-policy.md](references/20260726_undo-unit-cmdz-policy.md) |
| keyboard linewise is visual lines — soft wrap accepted; measured paragraph bindings reopen it | [20260803_keyboard-linewise-visual-lines-soft-wrap-accepted.md](references/20260803_keyboard-linewise-visual-lines-soft-wrap-accepted.md) |

### Strategy dispatch and element resolver

| Decision | Document |
|---|---|
| Element family from exposed attributes; unknown → `.textArea`, `.unresolved` only after a switch | [20260801_element-family-resolution.md](references/20260801_element-family-resolution.md) |
| AX calls off main — resolver's own queue, dispatch reads lazy on the post queue, 50ms timeout | [20260802_ax-reads-off-main-50ms-timeout.md](references/20260802_ax-reads-off-main-50ms-timeout.md) |
| In keyboard refinement, reads choose the branch, not the stroke count | [20260803_keyboard-refinement-stale-read-direction.md](references/20260803_keyboard-refinement-stale-read-direction.md) |
