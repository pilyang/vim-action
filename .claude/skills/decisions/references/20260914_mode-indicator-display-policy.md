# The indicator is a switch flash + a persistent display outside Insert, with flash-only as the opt-out

- **Decided**: 2026-09-14

## Decision

- Display has two layers: a ~1 second flash on every mode switch (entering Insert included), and a persistent display during Normal, Visual and V-LINE. Insert has no persistent display
- The default is persistent display on, badge style (at the element corner). Flash-only, a focused window border and a screen border are alternatives the user picks
- The window border draws nothing when there is no focused window (no fallback to the element or the screen)
- It is shown only when the menu bar ladder is at `.mode`. It is hidden on tap failure, master off, per-app disabled and Secure Input
- The label text is always drawn too. Modes are not told apart by colour alone (PRD accessibility NFR)

## Reasons

- The menu bar glyph is out of sight and cannot tell the mode. There are two problems to solve: **switch confirmation** ("did that Esc just take?") and **after-the-fact awareness** ("I went somewhere else and came back — was I in Normal?")
- Switch confirmation needs only one showing right after the switch — the same approach as the macOS input source switch indicator. Entering Insert must show too, so that `i`, `a` and `Esc` are all confirmed
- A momentary display cannot solve after-the-fact awareness. An `x` or `dd` typed unknowingly deletes text. The mode is global, so Normal remains after moving to another app, which makes this especially frequent after an app switch
- So it shows persistently only while in a dangerous mode — the same logic as Vim's cursor shape and the Caps Lock indicator
- Insert is the default state, so a display there is noise. For the persistent display to mean "you are in a dangerous mode now", it must be absent in the default state
- Users who find the persistent display noisy need a step between turning it all off and keeping only the switch feedback. Flash-only is that opt-out, not the default
- The window border is the option that gives up "which input field" for a big signal visible anywhere in view. With the label, it still says which mode
- Showing a mode label in a state higher up the ladder would repeat, in the middle of the screen, the "not intercepting, yet Normal" lie that the menu bar removed

## Rejected alternatives

| Alternative | Why rejected |
|---|---|
| Flash-only as the default | Does not solve after-the-fact awareness — the accident this feature is meant to prevent remains |
| Persistent display in every mode, Insert included | It becomes background noise and does not stand out exactly when in Normal |
| Screen border as the default | A frame of colour that is always on is tiring, and telling modes apart by colour alone violates the accessibility NFR |
| Window highlight (kindaVim style) as the default | Cannot say which input field |
| On/off as a three-level enum Picker (off / on switch only / always) | It requires migrating a Bool key to an enum. A toggle + a sub-Picker gives the same UX |
| Fall back to the element or the screen when the window border has no window | It would no longer be the style the user picked. Consistent with the badge's "no anchor = no display" |
