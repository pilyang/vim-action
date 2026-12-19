# The element family is decided by attribute exposure; unknown is `.textArea`, and only right after an app switch is it `.unresolved`

- **Decided**: 2026-08-01

## Decision

- Whether the focused element is text is decided by whether `AXSelectedTextRange` is in the `AXUIElementCopyAttributeNames` list. If not, `.nonText`
- The role is used only to split `.textArea`/`.textField` after the element is judged to be text (role `AXTextField`, subroles `AXSearchField` and `AXSecureTextField`)
- Whatever step fails (no focused element, the attribute list query fails, an unknown role), the result is `.textArea`. Filtering fires only on a definite report
- On an app switch the cache is reset to `.unresolved`, and replaced with the actual family when the first read lands. For filtering, `.unresolved` sides with `.nonText` (edits, Visual and command delegation held back; motions and scrolling pass)
- With no app to read (pid `nil`) there is no read to land, so `.textArea` is the final verdict

## Reasons

- In non-text UI the command vocabulary fires as app commands. In Finder, `p`=`Cmd-V` pastes files into the current folder and `u`=`Cmd-Z` undoes the last file operation (move, trash). This is the risk the family check prevents
- Measured (2026-08-01, read-only AX survey): the Finder list has role `AXGroup` and its 13 attributes do not include `AXSelectedTextRange`. TextEdit, Notion blocks and the Slack composer (`AXTextArea`) and the Chrome address bar (`AXTextField`) do have it
- `AXGroup` is a role Chromium and Electron also put on editable regions. By role, you can either filter out Finder or keep Electron editors working, not both. Attribute exposure asks "does it actually offer a text editing interface", which separates the two
- Querying the `AXSelectedTextRange` value on Finder's `AXGroup` returns `.success`. Only the name list differs
- VS Code does not report the focused element itself (`AXError -25212`). Thanks to the fallback, the Vim layer works
- The fallback direction is asymmetric. An app on which the resolver is silent is exactly an app with weak AX, and the main target of the Keyboard strategy. A `.nonText` fallback silently kills that app's whole editing vocabulary ("an app where it sometimes doesn't work" — the hardest to diagnose). A wrong `.textArea` only keeps the risk that existed without a resolver
- Measured window of uncertainty (TextEdit → Finder switch, timing of the first key controlled): keys arriving at 15–20 ms passed the gate 2 times out of 3, and `u`'s `Cmd-Z` reached Finder. At 35 ms or more they were filtered correctly
- The fallback asymmetry does not hold in this window. What being conservative loses is only the first edit right after the switch; from the next key on it is normal
- An app whose read never answers also lands on `.textArea` after the 50 ms timeout and leaves `.unresolved`

## Rejected alternatives

| Alternative | Why rejected |
|---|---|
| A role whitelist, with ambiguous roles as `.textArea` (the option first chosen) | Finder is `AXGroup`, so Finder cannot be filtered |
| Query the `AXSelectedTextRange` value | It is `.success` on Finder too |
| Whether `AXValue` is a string | Read-only labels also have string values |
| Require both role and attribute exposure | Chromium `AXGroup` editing regions get filtered too |
| Fallback `.nonText` | The whole Vim layer dies in text apps with weak AX |
| Per-app fallback or a temporary per-app block list | Per-app knowledge belongs to profiles, and it would double-gate with the app gate that passes keys before the engine |
| Reset to `.textArea` on app switch (the option first chosen) | `Cmd-Z` reached Finder in the 15–20 ms window |
| A pre-emptive read at activation time | There is no hook before app activation, so nothing guarantees it narrows the window |
| Delay the first key until the read lands | The callback blocks up to ~20 ms, and key order can be inverted |
| Block everything including motions while `.unresolved` | The first `j` vanishes every time the app changes |
