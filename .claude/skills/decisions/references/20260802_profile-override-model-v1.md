# Profile overrides are per motion + the action's own key, and disable is a mapping value

- **Decided**: 2026-08-02

## Decision

- `motions:` overrides per motion. It goes through the single `MotionKeyMapper` lookup point, so it propagates automatically to movement, edits and Visual (fixing `G` fixes `dG` and `vG` too)
- Disable is not a separate list but the mapping value `disabled`. Its execution meaning is the same as a mapper `nil` (honest skip)
- An `actions:` sequence replaces **only the action's own key** (`open_line`=Return, `paste`=Cmd-V, `undo`=Cmd-Z, `redo`=Shift-Cmd-Z). Position prefixes remain the job of `motions`
- `scroll` accepts only `disabled`. A sequence value is warned about and ignored
- An empty array `[]` is not disable but warned about and ignored. To turn something off, state `disabled` explicitly
- Keywords are all lowercase snake_case. A token is `[modifier-]key`, with no case tolerance (`Cmd-Down` is an unknown keyword)
- Character keys (the `cmd-z` kind) are left out of v1. Only named keys are accepted

## Reasons

- Edits and Visual already reuse the motion mapping, so per motion, "fixing one motion fixes all vocabulary that uses it" holds for profiles too, for free
- A state where the same motion uses different keys for movement and editing is a bug. Per motion makes that state unexpressible
- With disable as a mapping value, "what can be turned off" = "what is mapped", so there is one vocabulary. No group names have to be defined and maintained separately
- Measured while dogfooding: in Slack, Return=send and Shift-Return=newline. Disable alone prevents accidental sends but loses `o`/`O` entirely
- One `open_line` covers both `o` and `O`. Only by changing the own key is the composition kept: `o`=line end+newline, `O`=line start+newline+up
- `scroll` has no own key; its posted strokes are the `line_down`/`line_up` motions, and its unit is "repeat by the line count", which conflicts with a sequence
- Character keys have layout-dependent keycodes, which tangles them with the non-QWERTY guard
- Accepted cost: blocking the Notion conflict with `document_start`/`document_end: disabled` also turns off `G` and `gg` movement. There is no vocabulary to keep movement and turn off only the edits
- Accepted cost: the non-QWERTY layout guard does not look at profiles, so overridden `undo`, `redo` and `paste` are held back too (overly conservative)

## Rejected alternatives

| Alternative | Why rejected |
|---|---|
| Per-action overrides (`G`, `dG`, `vG` each) | Combinatorial explosion of motion×operator, and allows inconsistent behaviour within an app |
| A `disabled_actions` controlled vocabulary list (the option first chosen) | Group names like `edit_to_document_edge` must be maintained separately from the mapping |
| `actions:` values are only `disabled` (the option first chosen) | Loses `o`/`O` in apps where Return=send |
| Replace the action's whole sequence | `O` collapses into `o` |
| Allow sequences only for `open_line` / hard-code Slack | The four actions share one parse path, so a special case costs more. Taking app-specific behaviour out of the code is why profiles exist |
| Allow `scroll` sequences (`[page_down]`) | Repeated by the line count, so `page_down` goes out 15 times |
| Capitalized `[Modifier-]KeyName` notation (the option first chosen) / case tolerance | Two notations mix in one file, and notation diverges across dotfiles and examples |
| Reserve `motions` in the schema only, implement later | Delays clearing the Slack and Notion risks |
