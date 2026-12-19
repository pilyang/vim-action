# An AX Visual session pins its path on entry and makes no stateless fallback mid-session

- **Decided**: 2026-08-10

## Decision

- The path is decided at `beginSelection`. If proven, the whole session is AX; otherwise the whole session is keyboard (the re-anchor machinery)
- A failure in the middle of an AX session (`.unproven` included) honestly skips only that action. It does not drop down to the keyboard stateless sequence
- The pin is `VisualAnchorTracker.sessionPath`. It is written only when entry is confirmed and is not cleared by a self-verification failure or by `.discard`
- `extendSelection` for a motion that has an entry under the profile's `motions:` is skipped in an AX session (disable is counted as `.disabledByProfile`)
- `VisualAnchorTracker` is shared by both paths, and AX also fills `side` and `pinnedEnd` with exact values
- The self-verification stays one-sided (anchor-side end + pid + non-empty). A mismatch at the focus end only leaves a DEBUG log

## Reasons

- Measured ①: after a range is written through AX, the app treats the range start as the anchor and the end as the focus: TextEdit `Shift-↑` on `[33,36)` → `[23,33)` 5/5, and Notion is the same by hand measurement. In a backward session no stateless key can push the upper edge, and a stateless extension grows on the side opposite the anchor, so a following `d` deletes the wrong text
- Measured ②: TextEdit silently clamps a range `[3,1]` in the middle of a surrogate pair to `[2,2]`. Visual `.ax` has no post after it, so read-back verification does not apply, and after the check breaks the on-screen selection is the range AX wrote — this is why the pin must outlive the state discard
- Measured ③: Notion reports a selection that spans blocks as `AXSelectedTextRange` `[0,0)` (on screen: a selection and the formatting toolbar; 37 log entries at the same moment). `characterCount` 180→503 is not the selection vanishing but focus moving to a larger container
- So an AX Visual session in Notion cannot leave a single block (19 skip log entries). The decision to take Notion off AX continues in [20260818_auto-probe-layer1-deny-list-and-browser-class.md](20260818_auto-probe-layer1-deny-list-and-browser-class.md)
- Override sequences are stateless sequences too. A skip does not break the instruction "do not use this key in this app", and it can be disproved from the skip log
- Sharing the tracker: the logical anchor is a sufficient statistic for a strategy switch, so the session continues even when the strategy differs within one app, and there is no combination in which a mouse click kills only one of two states
- Delegated actions mid-session (`Ctrl-d`, `u`, `p`) can change the selection, so the self-verification is needed for AX too. A session action is always preceded by `beginSelection`, so there is no window in which a stale pin remains
- Accepted deviation: once the self-verification breaks, extension and switching do not respond until re-entry. `Esc`, `d` and `y` work

## Rejected alternatives

| Alternative | Why rejected |
|---|---|
| Per-action path choice (no session pin) | Nondeterminism: in an AX app, Visual sometimes behaves like keyboard |
| Lightweight AX-only state | State owners split, so the session must be moved or discarded when the strategy changes |
| Immediate check of both ends | Spurious discards are constant in apps that normalize ranges. Reopen when: dogfooding skip logs confirm that no app normalizes ranges |
| The pin as a `VisualAnchorState` field | It vanishes with the discard, so a stateless sequence goes out right after the clamp in ② |
| Re-deriving state on check failure | The selection alone cannot tell which end is the anchor |
| Pin the whole session to keyboard when an override motion exists | One override loses all of Visual AX |
| Posting the override sequence | It is a stateless fallback |
| Delegating `j`/`k` at the window boundary / stateless fallback on an empty read (built, then withdrawn) | The only beneficiary was Notion, and in TextEdit (element == document) it only loses Vim accuracy. Do not build ahead for block-based editors |
| Extending the exception to backward sessions | Impossible in principle because of ① |
