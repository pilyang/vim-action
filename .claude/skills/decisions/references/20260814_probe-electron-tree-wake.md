# On a cold probe failure, write AXManualAccessibility once per pid and retry with backoff

- **Decided**: 2026-08-14

## Decision

- On a cold-shaped failure (no element, `AXSelectedTextRange` not exposed, read failure), write `AXManualAccessibility=true` to that app's element once per pid and retry
- settable=false alone and a geometry rejection are definite answers, so they get no wake and no retry
- A run that used the wake retries 4 times, waiting with a 200, 400, 800 and 1600ms backoff (~3s in total). A re-probe of an app already woken retries 2 times
- All of this runs on the probe's dedicated queue, so the execution path sees no latency. The only wake targets are auto apps that the probe trigger (that app's first vim key) has reached

## Reasons

- Measured (2026-08-13, probe CLI): "Slack and VS Code do not expose a focused element" had been measured on sleeping trees. A woken Slack exposes `AXTextArea`, with selection range write round trips 10/10, write p50 0.19ms, convergence p50 10.57ms and max 12.52ms. It reports the focused element only while frontmost
- Measured (2026-08-14, release dogfooding): an opt-in Slack probe was rejected at the read/write layer twice in a row. Measuring an idle Slack through the CLI at the same moment passed every layer within the 50ms budget (reads 0.1~2.6ms)
- The cause is the "half-cold" state of Chromium auto-disable: once AX client contact stops, the element and the attribute list are still there but reading the body is cold, and the activation that the first read starts takes several seconds to complete. Limiting the trigger to an element proof failure means no wake goes out in this shape
- Why an explicit write: leaving it to the implicit wake that comes from VimAction being resident gives the same app a different verdict per session ("the app that worked yesterday"). An explicit write makes the verdict deterministic and blocks auto-disable itself, so the next re-probe meets a warm tree
- Proportionality: the trigger is that app's first vim key, so the cost of building the a11y tree falls only on apps where the user actually uses VimAction. For non-Electron apps it is a harmless error
- The backoff values are a dogfooding tuning value that covers Chromium's several-second tree build while bounding queue occupancy at ~3s
- Even after the wake, Slack stays untrusted. Slack's input element rejects an `AXStringForRange` range that includes the end of the document with `noValue`, so the window read on the execution path really fails, and the verdict is honest (re-verified 2026-08-14). Heynote is the same, while Google Docs, also Chromium, does not reject it — it is not a common Chromium property
- The lifetime of the trigger and of the wake targets is in [20260813_auto-verdict-pid-lifetime-and-runtime-demotion.md](20260813_auto-verdict-pid-lifetime-and-runtime-demotion.md); why geometry was taken out of the wake-eligible rejections is in [20260818_auto-probe-default-deny-signals.md](20260818_auto-probe-default-deny-signals.md)

## Rejected alternatives

| Alternative | Why rejected |
|---|---|
| No wake | Its ground, "0 apps benefit", was measured on sleeping trees, so it was circular. Leaving it to the implicit wake is nondeterministic |
| Limit the wake trigger to an element proof failure | No wake goes out when half-cold (reproduced twice in dogfooding) |
| Wake every app on every app activation | Imposes the a11y cost even on apps that do not use vim keys |
| Always wake before the probe starts | Intervenes before seeing a signal, which breaks proportionality and sends a useless write to every non-Electron app |
| Extend only the retry budget, without a wake | When the app falls asleep again, the same race repeats |
| Raise the 50ms read timeout | A warm tree answers in 0.1~2.6ms. The cause is the activation delay, and the value is shared with the execution path, so the blast radius is large |
