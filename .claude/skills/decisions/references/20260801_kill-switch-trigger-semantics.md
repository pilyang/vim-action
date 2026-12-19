# The kill switch is one-way off, cuts independently of main and persists, and fires even when held down

- **Decided**: 2026-08-01

## Decision

- The fixed combo `Ctrl-Opt-Cmd-Esc` only turns interception off. The way back is the menu-bar toggle only
- The effect has two layers: ① the kill thread calls `tapEnable(false)` on the main tap port ② `isInterceptionEnabled = false` via a `main.async` hop. didSet handles the rest; there is no kill-only off path
- Persistence alone is called directly by the kill path: `persistInterceptionEnabled`. It is the same function as didSet's, placed at the very end of `triggerKillSwitch`
- The kill request latch is set before the disable. While it is set, callback re-enabling and watchdog ticks do not revive the tap. Only toggle on clears it
- The combo check is keycode 53 + an exact match of the 5 intent modifiers (control/option/command/shift/fn). State bits such as Caps Lock are ignored
- The predicate is the single `shouldSwallow` (not a marker + the combo), and a swallowed combo always fires, autorepeats included. One-shot behaviour is guaranteed by the latch test-and-set in `triggerKillSwitch`; only `executionAbort.invalidate()` runs unconditionally ahead of the dedupe
- Partial combo leaks (Cmd-Opt-Esc → the Force Quit window) are accepted. Customizing the combo is deferred — a misconfigured kill switch is worse than none

## Reasons

- The cost of not firing (keyboard held hostage, a runaway continuing) is far larger than that of firing wrongly or twice (one toggle click, a harmless no-op). Both the check's scope and firing on autorepeat follow this asymmetry
- With ② alone it is powerless during a main stall; with ① alone, persistence, the engine and the glyph diverge from the soft off
- When main freezes the hop does not land, and the user force-quits. If persistence were left to the hop, the relaunch would read on again
- Measured: `UserDefaults.set` makes a synchronous XPC round trip to cfprefsd before returning. Relaunching and reading right after a zero-delay SIGKILL: survived 5/5 (independent check 100/100), round trip about 120µs
- Persistence comes last because that XPC is the only thing that can block. Premise: there is no `@AppStorage` or defaults KVO observer (checked 2026-12-13). Reconsider if one appears
- Measured: 0.7ms after the kill thread turned it off, the OS sent `tapDisabledByUserInput` to the main callback and the tap came back to life; 0.85ms later the hop turned it off again. It is a window created because the two guards read main-isolated state while firing happens off main
- Measured: pressing Esc before the modifiers and holding it makes the first keyDown short of the combo and everything after it autorepeat. With autorepeat excluded, 4 consecutive full-combo keyDowns 83ms apart did not fire. Autorepeat is produced by `IOHIDKeyboardFilter` upstream of the HID tap, and Esc is not excluded from repeat (after the default 375ms delay, about 13 per second)
- The marker guard is actually reached on the session fallback path. It applies the main tap `handleKeyDown`'s marker-first rule to the kill tap as well

## Rejected alternatives

| Alternative | Why rejected |
|---|---|
| A two-way on/off toggle by combo | The certainty of "it turns off, period" is lost, and rapid presses can go off→on within 1 s, breaking the premise of the burst counter window |
| No latch | In the normal state the immediate cut of ① does not hold, and the log reads "off → revived → off", mistaken for a bug |
| A nonisolated atomic mirror of `isInterceptionEnabled` | Brings in a permanent mirror for a window at the moment of firing. It is the item the main run loop decision named as a cost of moving |
| Leave persistence to didSet too (the option first chosen) | Main stall → force quit → relaunch reverts it |
| Persist before the hop | An XPC that can block comes ahead of the latch, the disable and the hop |
| A separate `killSwitchFired` flag | State doubles and a synchronization problem appears |
| Autorepeat combos only pass through or only get swallowed (the option first chosen) | Passing lets the combo flow into the focused app; excluding them from firing makes holding down never work |
| Fire immediately by detecting `flagsChanged` | Breaks the stateless callback contract. Firing on autorepeat gives the same result, only later by the repeat delay |
| Swallow keyUp symmetrically too | An unpaired keyUp is harmless and the main tap has the same asymmetry. State would enter the callback |
| Change the combo | The Force Quit window is itself a rescue tool, so it is not fatal. Changing the fixed combo has a large impact |
| Keep the firing log in `fire()` | Fault logs flood while the combo is held |
