# The auto probe proves element, geometry, read and settable without changing any value

- **Decided**: 2026-08-18

## Decision

- The verdict is default-deny. After layer 1 ([20260818_auto-probe-layer1-deny-list-and-browser-class.md](20260818_auto-probe-layer1-deny-list-and-browser-class.md)) it proves element → geometry → read/settable in that order, and only passing all of them gives trusted
- Element: there is a focused element and its attribute name list contains `AXSelectedTextRange`. The resolver's family value is not reused; the same check is done again
- Geometry: if the short side of the focused element's `AXSize` is under 4pt, or the size cannot be read, it is untrusted. This rejection is a definite answer, so no retry or tree wake is attempted
- Read/settable: the three reads the execution path uses (`selectedRange`, `characterCount`, the `StringForRange` window) succeed and `AXUIElementIsAttributeSettable(AXSelectedTextRange)` is true
- No value-changing write round trip and no visible consistency check are done
- Whether the app reports the selection truthfully is invisible to the probe (there is no live selection at probe time). The runtime Visual self-verification and the re-check guard right before delegation handle it

## Reasons

- The integrity cost of a round trip: proving that a write applies requires changing the value (an idempotent rewrite passes the read-back even when ignored), and at that moment caret movement, destruction of an active selection, interference with IME composition and typing races become the probe's risks
- A caret ±1 variation is in UTF-16 units and steps into the middle of surrogates, and Notion accepts mid-pair writes without correction (measured)
- "Round trips do not discriminate" is not used as a reason. The samples (TextEdit, Notion) had no "app that reads but cannot write", so that hypothesis could not be tested
- settable separates views that are read-only but selectable (the Mail body, PDFs, console-like views) without changing a value. Its failure direction is keyboard (fully functional), so adopting it is better even without proven discrimination
- The residue where settable=true does not guarantee that a write applies is handled at runtime (read-back verification, runtime demotion)
- Visible consistency (`visible ≥ count`) was measured to give false positives in the normal situation where the whole document is visible (reproduced even in Slack's 65-character composer). Its consumer, scrolling, is blocked downstream by `provenViewport`
- Geometry measured (2026-08-18, Google Docs in Arc): the focused element is an `AXTextArea` of 625×1pt whose value is two zero-width spaces. It passes element, read and settable, and AX range writes are accepted with a matching read-back, yet the on-screen caret does not move. It is a silent lie that the probe, runtime demotion and read-back verification all miss
- Normal text elements are 16pt or more even for a single line (VS Code Monaco 800×23pt, where AX caret writes show on screen). 4pt sits in the wide gap between 1~2pt decoys and real input UI
- Hidden-input editors (canvas rendering + a hidden contenteditable) are a class, not an app, so they can also appear in apps outside browsers, which the browser-class axis misses. Geometry covers them with one app-independent read (warm <1ms)
- Sleeping trees and cold warm-up show up as a missing element, non-exposure or a read failure, not as a 1pt element. Putting a retry or wake on the geometry rejection would make the probe waste up to ~3s

## Rejected alternatives

| Alternative | Why rejected |
|---|---|
| Value-changing write round trip (caret ±1, then restore) | The integrity cost and surrogate collisions. The Docs hidden input passes the read-back too, so it would not be caught anyway |
| Only the three signals (element, read, settable) | The Docs hidden input passes all three signals and both layers of the runtime safety net |
| Reusing the resolver's family value | The family's failure fallback is `.textArea` (the permissive direction), so apps that do not expose an element pass |
| Visible consistency check | False positives on normal fully visible documents, and it duplicates the downstream `provenViewport` |
| `AXValue` content heuristics (only zero-width spaces, a tiny character count) | Incidental features of one Docs case; they do not cover the class |
| Tree-shape heuristics such as an `about:blank` iframe | Tied to browsers and Docs |
| Statically listing VS Code and Cursor | Measured to be honest (AX caret writes show on screen, real offsets are exposed) |
