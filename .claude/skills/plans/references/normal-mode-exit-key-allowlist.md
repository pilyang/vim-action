# Normal mode exit key allowlist — "switch to Insert only for the chosen combinations"

## Goal

Develop the `Exit Normal mode on ⌘/⌥ shortcuts` setting from a global on/off into this form: **by default no switch, and the automatic Normal → Insert switch happens only for key combinations the user has registered**. Registering is done in a UI where the user **presses the wanted key combination directly**, not by typing text.

## Done

- None (not started — a plan recorded for later)

## Remaining

- [ ] Find the current toggle (`isNormalModeEscapeEnabled` in `SettingsView.swift`) and where the engine checks escape
- [ ] Settings model design: decide how the existing on/off relates to the new allowlist (including migrating existing user settings)
- [ ] Settings UI: "Add a Normal mode exit key" → enter the key combination directly (capture) → register / delete from the list
- [ ] Apply to the engine and execution path, with tests

## Context in progress

Not started. No design is settled yet; how to implement it is decided when the work starts.

Facts at the time of recording only: today there is just the single toggle at `SettingsView.swift:118`. On, it returns to Insert after a ⌘/⌥ shortcut; off, it stays in Normal and the shortcut passes through to the app.

## Related links

- None
