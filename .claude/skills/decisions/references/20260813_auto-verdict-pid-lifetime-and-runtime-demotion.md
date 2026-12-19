# The auto verdict is a pid-lifetime asynchronous cache, and the only disproof is .axUnavailable runtime demotion

- **Decided**: 2026-08-13

## Decision

- The verdict is produced by a separate collaborator outside the resolver (`AXTrustProber`) on a dedicated serial queue and loaded into a `@MainActor` cache. The callback only reads the cache and folds it into the effective strategy
- The cache key and lifetime are the pid (one launch of the app). App termination reclaims the entry, and a relaunch is a re-probe
- The trigger is that app's first `.replace` dispatch. Pending and untrusted run on keyboard
- A probe moves the cache only toward trusted. No probe re-checks trusted
- The only disproof is runtime demotion: when `.axUnavailable` from executions that auto routed reaches 3 within a 10-second window, the app is demoted to untrusted, terminally for the pid's lifetime
- The failed action itself is folded as today, and keyboard starts from the next action. A read-back verification mismatch is not a demotion signal

## Reasons

- A synchronous small-cap probe was already rejected by measurement (a 3ms cap failed on all 6 apps, first contact with an app ~20ms — [20260802_ax-reads-off-main-50ms-timeout.md](20260802_ax-reads-off-main-50ms-timeout.md))
- A cache keyed by bundle ID survives app restarts and updates and leaves a stale trusted on top of a sleeping tree
- Bundle ID (gate) and pid (resolver) are separate observers of the same notification, so the pair can mismatch at the moment of an app switch. Binding the verdict to the pid and looking it up by the resolver's pid at consumption closes that window
- The resolver's contract knows only a pid, but the probe pulls in bundle ID (layer 1) and profile dependencies. Sharing the resolver queue would let the probe's worst case (~3s) block family resolution and widen the `.unresolved` window (measured ~20ms, accepted)
- The first-dispatch trigger keeps AX round trips at 0 for apps that do not use vim keys and limits the tree-wake intervention to the apps that do ([20260814_probe-electron-tree-wake.md](20260814_probe-electron-tree-wake.md)). Pending is fully functional, so keyboard execution of the first few keys is an accepted cost
- A misjudgement in multi-surface apps (URL bar → web canvas) is not caught even by re-probing on every focus change. That surface also passes the read proof
- Pinning trusted leaves no recovery path when the app closes AX (tree sleep, invalidated element handles). The resolver's family fallback is `.textArea` (the permissive direction), so no family demotion happens, and `FailureBurstCounter` does not count skips, so in release it becomes a dead key with no log. Three independent reviews flagged the same spot as the biggest issue
- It differs from the forbidden "fallback after a write". The same action is not run again; only the path of the next action changes
- Read-back verification mismatches happen in healthy apps too: all 49 mismatches in TextEdit dogfooding were normal defence after the user intervened with the mouse
- Why a window approximation rather than 3 in a row: there is at most 1 signal per key press, and a targeted failure is a persistent state, so 3 within the window at typing pace is effectively consecutive. No success-report seam is drilled into the execution path

## Rejected alternatives

| Alternative | Why rejected |
|---|---|
| Synchronous small-cap probe (inside the callback) | A 3ms cap failed 6/6 |
| Riding on the resolver's update pipeline | Contaminates the resolver contract; queue contention widens the `.unresolved` window to hundreds of ms |
| Bundle ID key + session lifetime | Surviving restarts is a risk, not a benefit. Bundle ID is used only in layer 1 |
| Probe immediately on app activation | Constant round trips even for apps without vim use; widens the scope of the wake intervention |
| Re-probe trusted on every focus change | Misjudged surfaces also pass the read proof, so it discriminates poorly and only adds round trips |
| Pin trusted forever (no demotion) | Makes the no-log dead key permanent |
| Include read-back verification mismatches as a demotion signal | Wrong demotion of healthy apps (TextEdit 49) |
| Keyboard fallback inside the failed action | Double execution, and relative sequences on a drifted state |
