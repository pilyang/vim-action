# The kill tap is an active HID tap on a dedicated thread, and verifies enabling instead of a watchdog

- **Decided**: 2026-07-26

## Decision

- The kill tap source is attached to a dedicated `Thread` + its own `CFRunLoop`. Keeping the main run loop ([20260725_tap-main-runloop-and-callback-light.md](20260725_tap-main-runloop-and-callback-light.md)) is limited to the main tap the engine is attached to
- It is created as an active tap at `kCGHIDEventTap` with `.headInsertEventTap`; if creation fails, it falls back to `.cgSessionEventTap` once only
- In the session fallback, the tap head-inserted later receives first. The `EventTapController.onTapInstalled` hook follows every (re)install of the main tap with a kill tap install
- Toggle off→on only calls `tapEnable` with the port kept, so there is no reinsertion. The remaining weakness is accepted: when the kill tap already stands in the session and the main tap is installed anew after a failure, the kill tap install is an idempotent no-op and the order flips
- There is no dedicated watchdog. The two enabling points (the thread's first `tapEnable(true)`, `reenableAfterDisable`) verify with `tapIsEnabled`
- If verification fails, the kill thread logs a fault directly and demotes to `Installation.failed` via `main.async`. There is no retry timer
- Even when enabling fails, the thread keeps running `CFRunLoopRun()`. The lifetime contract is the single "port invalidate → thread exits"
- The Settings "Kill Switch" row is a read-only status showing the install point (HID / session fallback / failed / not installed)

## Reasons

- Its reason to exist is "it can be turned off even when main is broken". Attached to the main run loop, the callback is not delivered during a main stall
- The four grounds for keeping the main tap do not hold here: what needs fixing is stopped delivery, not the timeout; preparing for rare events is the definition of a safety mechanism; when it is off the escape path disappears, so it does not degrade benignly; the callback is only a `(keycode, flags)` comparison, so the cost of moving is 0
- In device logs, detection and firing ran on the kill thread and off handling on main, with different thread IDs
- Measured (macOS 26, ad-hoc signing): creating an active HID tap succeeded with Accessibility alone. The "HID taps are root only" wording in `CGEvent.h` is outdated. The fallback is one-branch insurance for other signing and OS combinations
- Closing the order weakness by linking reinstalls breaks the invariant "the kill tap does not share a lifecycle with the main tap"
- Measured: the `tapDisabledBy*` notification comes once in a lifetime. Triggered by stalling the callback for 3 s, then typing for 10 s, it was still 1. Missing a failed re-enable leaves no chance to recover
- Why no watchdog is needed: the callback is light, so there is no failure mode of a notification lost to a stall; and re-enabling has no gate (kill latch, toggle off), so there is no "deferred and forgotten" state
- Demoting to `.notInstalled` reopens the `startIfPermitted` install guard, so the permission re-grant path creates a second tap and orphans the first
- A safety mechanism silently absent is the worst failure mode, so it must be visible without `log stream`
- The rejection of a retry timer rests on the premise "a refusal is a port or code-identity problem, so it is permanent". issue #59 (OPEN, re-enable fails after `tapDisabledByUserInput` — succeeds on the next launch) is a candidate counterexample to this premise

## Rejected alternatives

| Alternative | Why rejected |
|---|---|
| Attach to the main run loop | Firing during a main stall is structurally impossible |
| No fallback | If HID creation is refused, the safety mechanism silently disappears entirely |
| A three-step ladder: HID active → HID listenOnly → session | listenOnly cannot swallow, so the combo leaks and one more state appears. Pre-emptive complexity |
| On fallback, link main and kill tap reinstalls | Breaks the invariant of not sharing a lifecycle |
| Dedicated watchdog polling for the kill tap | Overdefence against a failure mode that does not exist |
| Bounded retry with `CFRunLoopTimer` | A repeating timer holds the run loop and breaks the lifetime contract (experiment: without the timer the thread exits, with it the thread is still alive after 3 s). Working around it with self-rescheduling has no expected value given the premise above |
| Exit the thread immediately when enabling fails | Departs from the single lifetime contract |
| Settle `installation` after the thread enables | `startIfPermitted` becomes asynchronous and blurs bootstrap's install-order contract |
