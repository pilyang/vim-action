# Normal checks cancel and escape before mappings, and an unmapped modifier combo has two choices: pass-through or escape

- **Decided**: 2026-08-13

## Decision

- The order of checks is `Ctrl-[` normalization → exact Esc match → escape modifier combo → `step`. An Esc with a modifier (`Cmd-Esc`) goes through the combo check
- An exact Esc match discards + swallows when something is pending, and passes through when nothing is. Either way Normal stays
- An escape combo, even while pending, discards the pending and does passthrough + a transition to Insert
- Unmapped modifier combos pass through, and only unmapped keys without a modifier are swallowed. When the escape option (default on) is off, the combo passes through + Normal stays
- The escape modifier set is injected through `Configuration.normalModeEscapeModifiers`. The app translates on → `[.command, .option]`, off → `[]`. Ctrl is not in the default set
- Mapped Ctrl combos (`mappedComboKeys`, derived from `normalCtrlCombos`) are excluded from the escape check. This is Normal only and per key — Ctrl-d after `d` is invalid, not an escape
- Accepted asymmetry: for a user who turned on Ctrl escape, Ctrl-d scrolls in Normal and escapes in Visual
- The policy axis stays a two-way choice (a toggle). The misreading of toggle off is resolved with one line of Settings help ("Even when off, shortcuts pass through and only Normal stays")
- That an escape combo in Visual does not come with `clearSelection` is in [20260723_visual-output-contract.md](20260723_visual-output-contract.md)

## Reasons

- macOS users expect Cmd-C and Cmd-S to work even in Normal. Vim has no Cmd, so there is no original behaviour to follow
- If typing right after a Spotlight or Raycast shortcut is read as Normal keys, input is blocked. `Cmd-Space` right after `g` is the same, so the check comes before pending
- Passing Esc through in an empty Normal deliberately differs from Vim. If it were swallowed, the app would never receive Esc during Normal, and modals and autocompletion could not be closed from the keyboard. Repeated Esc becomes "enter Normal → pass the cancel to the app"
- Swallowing Esc while pending prevents the side effect of an Esc that changes its mind after `d` also closing an app modal that was open
- Checking escape combos before mappings is harmless only when there are no mapped modifier combos. The exception set guards that premise with a single mapping table
- Toggle off already gives "pass-through + Normal stays". The only new behaviour a third choice adds is swallow, and that blocks even Cmd-Tab and Cmd-Space and reads as breakage

## Rejected alternatives

| Alternative | Why rejected |
|---|---|
| Swallow every unmapped key, combos included | Cmd-C and Cmd-S die in Normal |
| Pass through only Cmd combos | Kills Ctrl combos before they are mapped. It is enough to intercept just that key when it is mapped |
| Hardcode the escape set in the engine | Users cannot turn it off, and the engine gets to know product policy |
| Pass-through + Normal stays as the default | Typing right after a shortcut is still blocked. It remains only as the toggle-off choice |
| Esc discards + swallows regardless of pending (the first choice) | Esc becomes a dead key that never reaches the app during Normal |
| Look up mappings first and check escape only on a miss | Cancel and transition logic scatter into the `step` fallthrough, and every escape edge while pending has to be re-verified |
| Forbid Ctrl in the escape set | Permanently limits configuration freedom |
| Apply the mapping exception to Visual too | Visual has no Ctrl mappings, so the "only mapped keys are exceptions" principle blurs |
| A three-way policy that adds swallow | Reasons above — the only new behaviour reads as breakage |
| Rewrite the toggle label | Two facts in one line no longer read as a toggle name. The neighbouring toggles also pair with one line of help |
