# auto layer 1 — the measured deny list and https-handler browsers are untrusted without touching AX

- **Decided**: 2026-08-18

## Decision

- Layer 1 has two axes: the code-constant deny list `axTrustDenyList` (`{notion.id}`), and the set of apps registered with LaunchServices as https URL handlers (computed once at app launch)
- Both axes give untrusted immediately without touching AX, with no retry, terminally for the pid's lifetime. The rejecting layer is observed separately as `.denyList`/`.browser`
- It applies only to the auto verdict. An explicit `strategy: accessibility` in a profile beats layer 1, and the override leaves one `.notice` per pid
- The listing criterion for the deny list is "a lie measured to be invisible to the probe signals". It is not exposed in YAML

## Reasons

- Notion's read and write primitives are fine (round trips 15/15), but its visible misreport and its failure to report selections that span blocks (`[0,0)`) sit in the signals' blind spot. The list does not duplicate the probe; it fills the gap ([20260810_ax-visual-session-path-pinned-no-stateless-fallback.md](20260810_ax-visual-session-path-pinned-no-stateless-fallback.md))
- `strategy` is a single per-app value and cannot express "AX for edits and motions only", which is the direct cause of listing Notion
- Slack and VS Code are not listed. They are apps the signals judge according to tree state and primitives
- Why a code constant: the listing criterion is measurement, so it is not for users to edit, and users have a stronger tool (an explicit strategy in a profile)
- Why an explicit strategy wins: an explicit `accessibility` always had full authority, and layer 1 is an axis that intervenes only in the auto verdict. The worst case of an override is degraded UX, not destruction (the Visual self-verification, read-back verification and `.axUnavailable` skips apply regardless of path)
- There is no real dogfooding case yet of "a layer 1 app + an explicit override". The override log will be the first observation data
- A pid verdict is a category error for browsers. In 4 days of dogfooding (2026-08-15~18) Arc's verdict differed per pid, decided by whether focus at that moment was on the URL bar (native, honest) or on web content (an editor that differs per site)
- Deliberate test (2026-08-18): after getting trusted in Arc's URL bar, editing Google Docs under the same pid made `w`/`b` a no-op, with 0 log lines. Comet was trusted with the same structure
- Browsers have no per-app right answer (the URL bar can do AX, Docs cannot), so not even user config can solve it. All that is lost is AX in the URL bar
- Registration as an https handler is the very definition of a browser. Measured on this machine: it caught Arc, Safari, Chrome, Zen and Comet; the false positives are Hammerspoon and iTerm, which just run on keyboard, the safe direction
- Hidden-input editors outside browsers are covered by the geometry signal, not by this axis ([20260818_auto-probe-default-deny-signals.md](20260818_auto-probe-default-deny-signals.md))
- In the same 4 days every verdict for single-context apps was right: Slack and Heynote untrusted, Notion on the deny list, TextEdit and Claude Desktop trusted without incident, and in VS Code AX caret writes showed on screen. This is the ground for not dropping auto

## Rejected alternatives

| Alternative | Why rejected |
|---|---|
| Exposing it in YAML | The listing criterion is measurement, so it is not an axis for users to edit. It can be revisited additively when the schema is extended |
| Taking Notion off the list (AX when the probe passes) | It goes back to an AX Visual that cannot leave a block. Revisit if a per-category strategy appears |
| Layer 1 as one static bundle ID list (browsers listed too) | A browser is a class, not an app, so it becomes an endless list that needs every new product listed |
| A per-element verdict that checks whether the element is under an https `AXWebArea` | More precise (it is measured that `AXWebArea` exposes `AXURL`), but it cannot be expressed with a pid cache and needs a per-element cache. Revisit together with a `per_element` schema |
| Distrusting web content in general (Electron included) | For single-site apps bundle ID = site, so the deny list targets them exactly. Only browsers are multi-context |
| Dropping auto / config-first | The auto verdict was right for every single-context app |
