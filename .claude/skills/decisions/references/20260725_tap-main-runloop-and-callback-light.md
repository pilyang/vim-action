# The tap stays on the main run loop, and a light-callback invariant keeps it alive

- **Decided**: 2026-07-25

## Decision

- The run-loop source of the main `CGEventTap` stays on the main run loop. It does not move to a dedicated CFRunLoop thread
- The synchronous part of the callback is limited to `KeyTranslator` translation + a pure engine step + reads of cached context. Calls that can block (AX and the like) are kept out of the callback
- The focus family, the app gate and the auto verdict are cached by notification paths, and the callback only reads the cache. Execution (AX writes, posting synthetic events) happens on a serial queue outside the callback, after the callback has returned swallow/pass-through
- This decision is limited to the main tap. The kill switch tap must be delivered even during a main stall, so it lives on a dedicated thread
- Moving to a dedicated thread is reconsidered only when **all** three hold: ① after the dispatcher ships, stall-induced `tapDisabledBy*` disables are measured to be significant ② residual stalls that the light-callback invariant cannot remove ③ an off-main TIS translation path (a layout pre-warm snapshot) is proven
- Separately, if a constant load appears on main (a real-time overlay UI and the like), reconsider regardless of the conditions above

## Reasons

- The OS tap timeout (~1 s) fires per event, whatever thread the callback runs on. A dedicated thread fixes only the case of "an unrelated main stall starving a light callback"; if the callback itself is slow, the tap is turned off on any thread
- So what keeps the tap alive is not thread placement but keeping blocking calls out of the callback. A synchronous AX call on the same thread cannot be cut off by a timer
- As an LSUIElement menu-bar app, main is normally idle. Measured (2026-07-21~25, 4 days of real use): 0 stall-induced `tapDisabledBy*` disables
- But that 0 is the result of the callback being light. The ground for keeping it is not the measurement but the design: "the callback can be kept light"
- The failure mode degrades benignly: typing delayed ≤1 s → the OS turns the tap off → keys pass straight through (only the Vim features pause). The watchdog recovers. The keyboard is never held hostage
- Why condition ③ is needed: TIS requires the main thread. Moving only the tap without an off-main translation path brings the main coupling right back
- The cost of moving is large in the real code: the nonisolated cascade from removing `MainActor.assumeIsolated` (engine isolation, main hops for mode), and rebuilding the `KeyTranslator` TIS pre-warm
- There are also two hidden couplings: the toggle didSet → engine rebuild is pinned to main (conflicts with the config SSOT invariant), and the read of `isInterceptionEnabled` at the very top of the callback would need an atomic mirror. Threading bugs are harder to debug than stalls
- The on-screen indicator was designed with event-driven updates and AX off main to avoid the "constant load on main" condition

## Rejected alternatives

| Alternative | Why rejected |
|---|---|
| Move pre-emptively to a dedicated CFRunLoop thread (before the dispatcher) | The timeout does not depend on the thread, so there is no headline gain; the scenario is rare, and the cost of moving and the new risk are large. "If it is to be done, the blast radius is smaller before the dispatcher" is true, but the reason for rejection is need, not timing |
| Absorb AX into a dedicated thread | The timeout follows the thread |
| Trust synchronous AX in the callback with a 3 ms timeout cap | The cap was an unmeasured estimate; later measurement saw cold apps fail 6/6 and it became 50 ms ([20260802_ax-reads-off-main-50ms-timeout.md](20260802_ax-reads-off-main-50ms-timeout.md)) |
