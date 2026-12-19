---
name: architecture
description: >
  The current structure of VimAction (a macOS app for system-wide Vim key bindings) — component boundaries,
  the path from key input to execution, invariants — kept current.
  Use whenever: (1) the structure or a flow has to be understood — "how does X work?", "where is this handled?",
  "구조가 어떻게 되지?", "이건 어디서 처리해?" — read references before digging through the code;
  (2) code work that affects the structure starts or finishes — the event tap, the mode engine, the strategy dispatcher,
  the AX/Keyboard adapters, ActionExecutor, config and profiles, the app shell, the overlay: adding, moving or deleting
  types or targets, changing a contract between components, adding a dependency — read the related documents first
  and update them in the same turn, even when the user never says "architecture";
  (3) an explicit request — "/architecture", "check the structure docs", "구조 문서 갱신".
  Reasons for decisions: the decisions skill. Work in progress: the plans skill.
metadata:
  context-kit-baseline: "2"
  context-kit-language: "en"
---

# Architecture — the single source for the current structure

Purpose: the structure documents always reflect the current state of the code.
A stale document makes people work from a wrong premise. So record little, and keep what is recorded current.

Division of roles:
- This skill: "what is the structure now" — the current state only
- decisions skill: "why it was decided that way" — weighty decisions live there and are linked from here
- plans skill: "what is being worked on now"
- CLAUDE.md: commands, conventions, rules that always hold. Do not copy them here

## What to record

Test: "Can it be learned by reading one or two files for five minutes?" If so, the code is the document.

Record:
- Flows that cross several files or targets — `CGEventTap` → `KeyTranslator` → `VimEngine` → dispatcher → adapter → `ActionExecutor`
- Component boundaries and external contact points — the contract between the engine and the app, the Accessibility API, synthetic events, the YAML config, `UserDefaults`
- Invariants that break silently when violated — for example: every synthetic event goes through the single `ActionExecutor` and carries the reentrancy marker
- Why notes — one to three lines beside the structure they explain, when the structure is at risk of being reverted or the reason is a constraint the code does not show

Left to the code: function signatures, logic inside a single file, the directory tree, the full key → action mapping (the engine fixture tests are the source), the field list of the config schema (`CONFIGURATION.md` and the parser are the source), the list of tuning values (the code constants are the source).

`references/system-overview.md` is the entry point. It shows the whole at component level; details go in the individual references.

## Writing rules

- A flow or relationship of three or more nodes is a mermaid diagram. A list along one attribute is a table. Prose is for why notes and for explaining invariants
- What a diagram or table already says is not repeated in prose
- One bullet is one line
- Up to 200 lines per document. Past that, first check whether something from "left to the code" has mixed in; then trim or split by topic
- One reference is what one task reads as a whole. When several topics that are read separately gather in one file, split it
- Write the current state only. Earlier values, change history and how a milestone went are kept by git
- Mark a design that is not implemented yet with `(planned)`
- When a structure goes away, delete the why notes that were attached to it
- Where a decision document exists, write a why note of one to three lines and the link. Do not repeat the body of the decision document

## Reading — when the structure has to be understood

1. Pick only the related documents from the Reference table below. Do not read them all
2. Judge freshness by whether `paths` has commits after the commit that last changed the document. The base commit is not written in the document; it comes from git:
   ```bash
   git log --oneline $(git log -1 --format=%h -- <document path>)..HEAD -- <paths...>
   ```
   - No output: current. Use it as it is
   - Output: if those commits disagree with the document, update it first, then use it. If they do not, raise only `last-verified` in the frontmatter to today (the base commit moves forward only when the document changes)
   - The document is not committed yet: it cannot be judged, because the command prints nothing either way. Treat it as unverified and compare it with the code
3. For a question the documents do not answer, read the code to answer it, and if it meets "What to record", leave it as a new reference
4. Follow the invariants and contracts you read. If one cannot be followed, that is a change to the structure: tell the user, and first check whether a decision in the decisions skill's table applies

## Updating — when the structure has changed

In the same turn that work affecting the structure finishes:

1. Update the affected references. For a new area, copy `references/_template.md` to `references/<kebab-case-slug>.md` and add a row to the table below
2. Raise `last-verified` to today's date (`date +%Y-%m-%d`)
3. If the component level is affected, update `system-overview.md` too
4. If a weighty decision is involved, follow the decisions skill's procedure (propose, then approval) and link it from the why note. Update the structure document even when no decision is recorded

The document update goes in the same pull request as the code change; when the work is committed directly, in the same commit. When the implementation is handed to a worker on its own branch or worktree, the update is still committed on that branch before it is merged, whether the worker or the coordinating session writes it. The document's commit is then the base commit or comes after the code's commits, and the freshness check does not fire. A commit that only fixes the document, such as a typo, also moves the base commit, so check then that nothing in `paths` disagrees with it.

## Explicit invocation — `/architecture`

When the user invokes this skill by name:

- With nothing else: run the `git log` check above on every reference and report the state as a table. Update after the user confirms
- With `update` or an area: verify that document and update it directly

## Reference document format

Start from a copy of `references/_template.md`. `paths` lists only the code paths the document actually describes. Listed broadly, every unrelated commit triggers a check and the judgement means nothing. `system-overview.md` is the exception: its `paths` are the top-level source directories of the components it names, and the check there is only whether a component or the main flow changed.

## Project adjustments

When a rule in this file is changed, write here what changed and why. What is written here overrides the rules above.

- The skill keeps the name `architecture` (singular). The instruction file, the other skills and source comments cite this path, and renaming gains nothing (pre-10)
- The entry document stays `references/system-overview.md`, for the same reason (pre-10)
- The description carries its trigger phrases in both English and Korean. The documents are in English, but the user talks to the agent in Korean

## Reference table

A row changes only when a document is added, deleted or renamed. The content is one line on the topic the document covers. Implementation status and code paths do not go here (paths are in each document's `paths` frontmatter).

| Document | Topic |
|---|---|
| [system-overview.md](references/system-overview.md) | The whole pipeline from key input to execution, and what each component is responsible for |
| [event-tap-and-translation.md](references/event-tap-and-translation.md) | The main event tap's wiring and check order, and the `CGEvent` → `Key` translation |
| [mode-engine.md](references/mode-engine.md) | The pure-Swift mode engine's `Key` → `VimAction` contract and invariants |
| [strategy-dispatch.md](references/strategy-dispatch.md) | App-level gates and the AX / Keyboard strategy selection flow |
| [auto-strategy-probe.md](references/auto-strategy-probe.md) | The auto strategy's verdict layers, cache lifetime, runtime demotion and observation |
| [ax-adapter.md](references/ax-adapter.md) | The Accessibility adapter's write channel, delegation table, read-back verification and Visual session path |
| [keyboard-adapter.md](references/keyboard-adapter.md) | The Keyboard adapter's element-family filtering, force-text, gates, edit/command/motion mappers and refinement table |
| [keyboard-adapter-visual.md](references/keyboard-adapter-visual.md) | The Keyboard Visual session's anchor state, self-verification, re-anchor refinement and stateless fallback |
| [focus-and-dispatch-reads.md](references/focus-and-dispatch-reads.md) | The focus resolver's family cache, and the AX reads and derived queries on the dispatch path |
| [reentrancy-and-safety.md](references/reentrancy-and-safety.md) | The synthetic event marker invariant, the single `ActionExecutor`, the kill switch, abort latch and atomic groups |
| [profiles-and-config.md](references/profiles-and-config.md) | YAML config seeding, schema, per-app profiles and reload, and the `UserDefaults` boundary |
| [app-shell.md](references/app-shell.md) | Menu bar, settings window, Dock icon lifetime, launch at login, updates and onboarding |
| [mode-indicator-overlay.md](references/mode-indicator-overlay.md) | The on-screen mode indicator's two-layer overlay, anchor ladder, display check and colors |
