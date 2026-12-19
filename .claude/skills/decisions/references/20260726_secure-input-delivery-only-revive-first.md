# Secure Input only blocks delivery — revive first, SEI is a display distinction

- **Decided**: 2026-07-26

## Decision

- The watchdog and `enableTapAndVerify` try re-enabling first, regardless of Secure Event Input (SEI). `IsSecureEventInputEnabled()` is checked only after re-enabling fails
- `Status.secureInput` means "re-enabling failed and SEI was observed at the same time". It is a display subcategory of `.failed`, not a verdict on the cause
- It is shown as `lock.square` in the menu bar and "Secure Input" in Settings. In glyph priority it is below a broken tap and the master toggle off
- Recovery after SEI is released is left to the watchdog's next poll (≤2 s)

## Reasons

- Measured (macOS 26.5, SEI held both by our own process and by a separate process): `tapCreate` (HID and session), `tapEnable(true)` and `tapIsEnabled` all work; an enabled tap does not turn off and no `tapDisabledBy*` notification arrives
- All SEI does is not deliver events to intercepting processes (Apple TN2150, Karabiner-Elements DEVELOPMENT.md "Events cannot be captured while Secure Event Input is enabled"). HID versus session position makes no difference either
- So if the watchdog sees a tap turned off, the cause is not SEI but a real failure such as a timeout. Skipping revival because of SEI refuses recovery to a tap that is truly dead
- The observable harm is at most one polling period after SEI is released. During SEI even a live tap receives no keys and cannot be told from a dead one
- Why fix it anyway: a wrong model spreads. An old comment saying "SEI refuses `tapEnable`" was once used as the ground for judging a kill tap defect
- Keeping `.secureInput` is a courtesy of display. A less alarming indication is more honest than showing "broken" every time a password is typed
- Why master toggle off comes before SEI: while off, the watchdog does not run, so `.secureInput` can remain as a stale value; and a state the user turned off states intent more precisely than a temporary suppression by the OS

## Rejected alternatives

| Alternative | Why rejected |
|---|---|
| Under SEI, defer re-enabling and transition to `.secureInput` (first implementation) | The premise "SEI blocks enabling the tap" was proven wrong by measurement. It refuses recovery from a real failure |
| Remove `.secureInput` and absorb it into `.failed` | The original problem of showing "broken" while typing a password comes back |
| Suppress only the `.failed` transition, without adding a state | No way to tell why the Vim keys are not working right now |
| Turn interception itself off when SEI is detected | Keys are already not delivered, so there is nothing to turn off |
| Show SEI on a separate axis independent of tap health | Deferred — matches the actual behaviour best, but every `Status` consumer (glyph, Settings, accessibility label) must be redone. Resume when tap failures need to be reported separately even during SEI |
