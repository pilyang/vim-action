# M5 — AX adapter + auto strategy

## Goal

Close M5 by lifting the limits of the per-app `strategy` (heterogeneous elements inside a browser, only some of the vocabulary unfit for AX within one app) with `per_element` per-element overrides, and by settling the carried-over auto items and dogfooding. Mixed AX reads, the AX write adapter and the auto probe are finished.

## Done

- [x] PR-A read foundation — `AXRead` (50ms timeout, sole owner of the focused element), `FocusedTextReader` and `FocusedTextSnapshot` (lazy memo per action), `DispatchContext.processID`
- [x] PR-B edit and motion refinement — sequences reassembled on the basis of reads (5 boundary-saturation edges, `iw`, `cw`→`ce`)
- [x] PR-C1 keyboard Visual anchor state — `VisualAnchorTracker` re-anchor refinement, self-verification, stateless fallback
- [x] PR-C2 — paste wise edit memory, scroll line count from the viewport (`ViewportReader`), reverse-lookup substitution of non-QWERTY command keys
- [x] PR-D1a AX write foundation — `AXWriter` single channel, failure classification and reporting (`AXWriteOutcome`, `AXWriteEffects`), `FocusedTextOffsets` caret motions, `strategy` parsing
- [x] PR-D1b — hybrid edits, `o`/`O` and `p`/`P` (AX position write + command delegation + read-back verification), AX Visual session path pinning
- [x] PR-D2 auto strategy — `AXTrustProber` (deny list, browser class, element, geometry, read/settable), runtime demotion, observation and menu bar, force-text substitution, guard right before Visual delegation, auto as the default strategy

## Remaining

- [ ] PR-E design — settle the `per_element` schema and per-element verdicts in browsers, and record them through decisions
- [ ] PR-E implementation — additive schema extension, per-element verdicts in browsers (restoring AX for the URL bar), re-examining whether the resolver cache is sufficient
- [ ] value-slice fallback (Slack, Heynote) — separate session, review included
- [ ] Close dogfooding — read the observation points and judge the 2 open questions

## Context in progress

- No work branch or worktree. `per_element` is still only folded into `AppProfileParser`'s unknown-key warn+ignore (pinned by `AppProfileParserTests`)
- Design input ① The first case that hits the limit of the per-app `strategy` is Notion — AX refinement of edits and motions works, but AX Visual alone is unfit, so for now the whole app is on the deny list (keyboard)
- Design input ② In a browser, the elements inside one pid are heterogeneous. In Arc the probe signals split by focused element (URL bar, web contenteditable, web textarea), and for now the whole browser class is untrusted, so the URL bar loses AX too
- Design input ③ `AXWebArea` exposes `AXURL` (measured). Per-element verdicts cannot be expressed with the pid cache, so a per-element cache is needed
- The scheduled re-examination of cache sufficiency is in the resolver section of [focus-and-dispatch-reads.md](../../architecture/references/focus-and-dispatch-reads.md)
- value-slice: the cause of Slack and Heynote dropping out (rejecting a window that includes the document end) is in the verdict layers of [auto-strategy-probe.md](../../architecture/references/auto-strategy-probe.md). A full `AXValue` read in Slack succeeded in 0.3ms (measured)
- For the fallback, the boundary with the "no reads proportional to document size" invariant must first be settled through the decisions procedure
- Observation points (`.notice`, collected with `log show`): normal apps that drop out at `geometry` (if any, revisit the 4pt threshold), non-browser apps dropping out at `browser class` (https handler utilities — record only), how often the guard and read-back verification disagree, Claude Desktop staying trusted
- force-text has no real-use profile yet — pick a sample app (one that misreports its role) and try `keyboard_family: force_text` on it
- The 2 open questions (reviving keyboard refinement in Slack's wake state, AX pin Visual × demotion) are in the open questions of [strategy-dispatch.md](../../architecture/references/strategy-dispatch.md)
- The kill switch re-enable fault is outside this plan (issue #59)

## Related links

- architecture: [strategy-dispatch.md](../../architecture/references/strategy-dispatch.md), [auto-strategy-probe.md](../../architecture/references/auto-strategy-probe.md), [ax-adapter.md](../../architecture/references/ax-adapter.md), [focus-and-dispatch-reads.md](../../architecture/references/focus-and-dispatch-reads.md), [profiles-and-config.md](../../architecture/references/profiles-and-config.md)
- decisions: [20260818_auto-probe-layer1-deny-list-and-browser-class.md](../../decisions/references/20260818_auto-probe-layer1-deny-list-and-browser-class.md), [20260814_probe-electron-tree-wake.md](../../decisions/references/20260814_probe-electron-tree-wake.md), [20260802_ax-reads-off-main-50ms-timeout.md](../../decisions/references/20260802_ax-reads-off-main-50ms-timeout.md), [20260810_ax-visual-session-path-pinned-no-stateless-fallback.md](../../decisions/references/20260810_ax-visual-session-path-pinned-no-stateless-fallback.md), [20260802_profile-override-model-v1.md](../../decisions/references/20260802_profile-override-model-v1.md)
