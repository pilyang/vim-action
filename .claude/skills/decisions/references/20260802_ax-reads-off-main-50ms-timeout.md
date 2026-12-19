# AX calls happen off main, and the messaging timeout is a single 50ms constant

- **Decided**: 2026-08-02

## Decision

- The tap callback and the main thread do not call AX. What keeps the tap alive is this placement, not the timeout value
- The resolver reads the family on a dedicated serial queue from two notification paths (`NSWorkspace` app activation, `AXObserver` focused element change). The callback only reads the cache
- The family and the pid are read from the cache by the callback at key input time and carried in `DispatchContext`. The posting queue does not read the cache later
- The caret surroundings are read lazily on the posting serial queue at the time the action is processed (`AXSelectedTextRange` + `AXNumberOfCharacters` + an `AXStringForRange` window). A full `AXValue` read is kept out of the per-key path
- The messaging timeout is the single `AXRead.messagingTimeout` of 50ms, shared by every path. The cap is a breaker that cuts off a pathological hang holding the queue

## Reasons

- Measured (2026-08-01, long-lived process, `AXFocusedUIElement` of Finder, TextEdit, Notion, Chrome, VS Code and Slack): first contact with an app was 6/6 `kAXErrorCannotComplete` at a 3ms cap, and succeeded in 17–21ms at a 500ms cap. Warm: 0.1–1.7ms
- With a 3ms cap, the first verdict after every app change becomes the fallback. Right after an app switch is exactly the Finder danger window
- Measured (2026-08-02, 1 cold right after activation + 60–100 warm): Notion `selectedRange` is p50 7.1 / p95 8.6 / max 16.0ms even when warm. A 3ms cap wipes out normal reads; in the callback, key delivery would be pushed back by that much
- Same measurement: `AXValue` of a 1-million-character TextEdit is 3.5ms (max 5.3), and an `AXStringForRange` window is ~0.2ms regardless of size. Slack and VS Code do not expose the focused element, so the read fallback is their constant path
- 50ms passes both cold successes at 19–35ms and the warm maximum of 16ms. Failure returns are bounded at cap+1.5–2ms (cold failure at a 3ms cap ~4.8ms, Notion warm failure p50 4.5ms), so under a pathological hang the queue is held ~52ms per read
- Only the first AX call of the process lifetime ignored the cap and took ~23ms (reproduced with the order changed — a property of the first call, not of the app). The resolver calls first right after app start, so the dispatch path never hits it
- The cap boundary was fuzzy (successes at 3.3–4.1ms with a 3ms cap). So the invariant rests on placement, not on the cap value
- The family is consistent only as of key input time (focus can move mid-burst), while the selection range, conversely, is accurate only just before execution, because earlier actions in the same burst move the caret
- Measured that the cache alone suffices: `AXObserver` caught focus moves inside apps (Chrome omnibox → body, Finder list → the `Cmd-F` search field). 0 registration failures in apps in real use; even on failure the app activation path remains

## Rejected alternatives

| Alternative | Why rejected |
|---|---|
| A 3ms hard cap (the value first set without measurement) | Cold 6/6 failures, Notion warm normal reads wiped out |
| 25ms | Two constants, and a thin margin. Losing refinement in normal apps to false cap hits costs more than +25ms of queue delay in pathological apps |
| Try with 3ms and retry asynchronously on failure | Two paths, and the only gain is one warm hop |
| Synchronous reads in the callback + a short cap | Notion's 7–16ms pushes key delivery back. Cutting it with a cap kills Notion refinement |
| Put `selectedRange` in the resolver cache | It changes with every key, so a cache cannot keep up |
| Pre-read in the callback and carry it in `DispatchContext` | On top of the callback delay, it is a stale value from the second action of a burst on |
| The posting queue reads the locked cache directly | Loses the consistency of the family as of key input time |
| Re-verify the element token mid-burst | Synthetic events go to the current frontmost app anyway, and new input is cut off by the abort latch. Only round trips increase |
| `AXObserver` on a dedicated run-loop thread | The callback does not read AX, so the main run loop suffices |
