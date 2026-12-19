---
last-verified: 2026-12-13
paths:
  - VimAction/ModeIndicatorController.swift
  - VimAction/ModeIndicatorColor.swift
  - VimAction/ModeIndicatorGeometryReader.swift
  - VimAction/ModeIndicatorLayout.swift
  - VimAction/ModeIndicatorPanel.swift
  - VimAction/ModeIndicatorBorderPanel.swift
---

# On-screen mode indicator (overlay)

## Display model

| Layer | When | Where |
|---|---|---|
| Flash | Every mode change (including entering Insert), fades out after ~1 second | Below the caret. Without a caret, the element → window ladder |
| Persistent display | While not in Insert (Normal, Visual, V-LINE) | By style: badge (default, at the element corner) / window border (the focused window rect) / screen border (the display holding the focused window) |

- The persistent display can be turned off in Settings ("Only when the mode changes") — then only the flash remains
- The two border styles are an accent-colored frame + a label at the top-right corner. Whatever the style, the flash follows the caret/element ladder
- All of it is turned off by the one toggle in the Settings Indicator tab
- Updates are event-driven only — no timer polling and no repositioning on every key
- There are three colors, one per mode (Normal, Insert, Visual — VISUAL and V-LINE share one), and opacity is the color's alpha. All three unset is the default, and then the system accent color is used
- Insert has no persistent display, so the Insert color is seen only in the INSERT flash
- The pill background, the border stroke and the corner label use that color; the text stays opaque

> **why:** The menu bar glyph is out of sight. There are two layers to cover both confirming a change and noticing the mode afterwards; flash-only and the borders are opt-out alternatives. Related decision: [20260914_mode-indicator-display-policy.md](../../decisions/references/20260914_mode-indicator-display-policy.md)

## Flow

```mermaid
graph LR
    T1["① EventTapController.updateMode<br/>(synchronous part of the tap callback)"] --> R
    T2["② FocusedElementResolver<br/>focus, app activation, window move/resize"] --> R
    T3["③ AppState.trackIndicatorLadder<br/>(withObservationTracking re-arm)"] --> R
    T4["④ isEnabled, isPersistentEnabled, style.didSet (Settings)"] --> R
    T5["⑤ didChangeScreenParameters"] --> R
    R["ModeIndicatorController.reconcile<br/>presentation (pure) + token/pending coalescing"]
    R -->|dedicated queue .utility| G["ModeIndicatorGeometryReader.read(pid, includesCaret, includesWindow)<br/>element rect → (if none, or window border) window rect, caret rect if flash"]
    G -->|only rects hop to main| L["ModeIndicatorLayout (pure)<br/>panelFrame(ladder), windowBorderLayout, screenBorderLayout"]
    L --> P["flash panel / badge panel / border panel<br/>3 non-activating NSPanels"]
```

| # | Trigger | Path | What it does |
|---|---|---|---|
| ① | Mode change | `updateMode` → `onModeChange` → `modeDidChange` | Flash + persistent display, always reads (caret included) |
| ② | Focused element change, app activation, window move, resize | `FocusedElementResolver.onFocusGeometryChanged` → (through `EventTapController`) → `anchorDidChange` | Reads only when the persistent display should be visible (no caret) |
| ③ | Ladder change (tap failure, master off, kill switch, per-app disabled, Secure Input, config reload) | `AppState.trackIndicatorLadder()` re-arm loop → `stateDidChange` | Reads only when what to show has actually changed |
| ④ | Settings toggle, persistent display, style | didSet of `isEnabled`, `isPersistentEnabled` and `style` (the three colors are not here) | Decides again from the last inputs — see the settings change table below |
| ⑤ | Display reconfiguration | `NSApplication.didChangeScreenParametersNotification` → `anchorDidChange` | Same as ② |

| Settings change (④) | Result |
|---|---|
| Toggle off / on | Hidden at once / back at once |
| Persistent display off | `showsBadge` folds and it takes the same path as Insert — zero AX round trips on anchor events |
| Style change | The style carried in `Presentation` makes `desired != current`, so if there is a persistent display it reads again and draws the new form. The previous form is hidden at once |

## Components

| Component | Isolation | Responsibility |
|---|---|---|
| `ModeIndicatorController` (owned by `AppState`) | `@MainActor @Observable` | Where the five triggers meet. One verdict `presentation(isEnabled:isPersistentEnabled:style:inputs:)` (pure) and one coordinator `reconcile(flashes:rereadGeometry:)`. Owner of the six settings and the dedicated queue |
| `ModeIndicatorGeometryReader` | `nonisolated` | Takes only a pid and reads the element, window and caret rects. The 50ms timeout is inherited from `AXRead` |
| `ModeIndicatorLayout` | `nonisolated` pure | Anchor ladder, caret validity, placement, flip and clamp, border layouts |
| `ModeIndicatorColor` | `nonisolated` pure | Stored string ↔ color, the mode → color table |
| `ModeIndicatorPanel` × 2 | `@MainActor` | The flash and badge pills |
| `ModeIndicatorBorderPanel` × 1 | `@MainActor` | One panel shared by the window and screen borders |

- The controller's six settings: `isEnabled`, `isPersistentEnabled`, `style: ModeIndicatorPresentationStyle`, `normalColor`, `insertColor`, `visualColor`
- The dedicated queue is `dev.pilyang.VimAction.mode-indicator-geometry` (`.utility`)
- A single `pending` slot holds only the latest request, and only one read runs at a time. Triggers that change the display bump `token`, which discards reads that land late
- Hiding the persistent display panels happens in one place, `hidePersistentPanels(keeping:)`. `borderPanelStyle` remembers which style the border panel is currently shown in
- Only color changes are taken by `repaintColors()` instead of `reconcile` — it pushes the color of `current.mode` straight into the three panels on screen
- The label string `Mode.overlayLabel` and whether each mode has a persistent display, `Mode.showsPersistentBadge` (false only for Insert), live in `AppState.swift`. The persistent-display-off setting is only ANDed with this value in the verdict
- `ModeIndicatorPresentationStyle` (`badge`/`windowBorder`/`screenBorder`; the raw string is the UserDefaults value; `usesBorderPanel` groups the two borders) lives in `ModeIndicatorController.swift`. It is a different axis from the pill appearance enum `ModeIndicatorStyle` (flash/badge)

### Anchor ladder and placement

| Pill | `Ladder` | Rungs |
|---|---|---|
| Flash | `caretFirst` | caret → element → window → none |
| Persistent display | `elementFirst` | element → window → none |

| Rung | Placement |
|---|---|
| Caret | Below the caret, left-aligned, 4pt |
| Element | Outside the element at the top right, 4pt |
| Window | Inside the window at the top right, 12/6pt |

- Only a rect with area counts as a rung. After placement comes the AX→AppKit flip, then the clamp
- Caret validity (`isUsableCaret`) is owned by the pure layer: height > 0 (zero width allowed), different from the element rect, and overlapping the element rect when the element rect is usable
- `screenBorderLayout`: the `visibleFrame` of the screen holding the persistent ladder's anchor, and the label frame at the top right inside it (inset = stroke width 4 + 8)
- `windowBorderLayout`: the window rect itself without a ladder (flip only, no clamp) and a label under the same rule. nil when there is no window or it has no area (no fallback)
- The window border label is pushed inside the anchor screen's `visibleFrame` and then once more inside the window frame (for windows narrower than the label)
- The caller passes the screens as an array of `Screen` (frame + visibleFrame)

### Geometry read

- pid → `AXRead.focusedElement` → `AXPosition`+`AXSize`
- `AXFocusedWindow` is read once when the element rect is not usable or when `includesWindow` (= the persistent display in the window border style)
- The caret is read only when `includesCaret` (= the request has a flash): `AXBoundsForRange (loc,1)` with the `loc` of `AXSelectedTextRange` → if that fails and `loc>0`, `(loc-1,1)` → `AXSelectedTextMarkerRange` (an opaque CFType, not converted) + `AXBoundsForTextMarkerRange`
- It stops at the first usable one. Zero-length ranges are not used, and `AXNumberOfCharacters` is not asked first

> **why:** Depending on the app family there is no caret (Chromium browsers return empty for all three), the element rect is nearly universal, and the window rect always exists. The measurement table by app family and the reasons for the caret order: [20260906_mode-indicator-anchor-ladder.md](../../decisions/references/20260906_mode-indicator-anchor-ladder.md)

### Panels

| Panel | Font / window level | Display |
|---|---|---|
| Flash pill | bold 12pt / `.statusBar` | `flash` — 0.15/0.7/0.3s fade |
| Badge pill | semibold 10pt / `.statusBar - 1` | `show` — no animation, no timer |
| Border | Same level as the badge | `show`/`hide` follow the same contract as the badge (idempotent, no animation) |

- `ModeIndicatorStyle` sets the pill's font, padding, radius and window level. Each of the two pills is created lazily on its first display
- The pill's `flash`/`show` take the color along, and `setColor(_:)` swaps only the color without touching geometry
- The border panel is **one** panel covering the frame the caller gives (the window rect or the display's `visibleFrame`), drawing both the border (`ModeIndicatorBorderView`) and the corner label (a `ModeIndicatorPillView(style: .badge)` subview)
- The border corner radius is twice the stroke width, common to both styles. `setColor(_:)` sets the color of the stroke and the label in one place
- The border panel is created lazily on its first display after a border style is chosen. The two styles share one instance, and the controller remembers which form it is in
- `ModeIndicatorPanel.makeOverlayPanel(level:)` is the **only** place the non-activating panel setup is created: `NSPanel(.borderless, .nonactivatingPanel)`, `ignoresMouseEvents`, `hidesOnDeactivate = false`, `collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]`

### Color

- The storage format is sRGB `#RRGGBBAA`, 8 uppercase digits (`color(fromHex:)`, `hex(from:)`). Only a leading `#` and 8 hex digits are accepted, case is tolerated, and everything else folds into unset
- Serialization converts to sRGB, then clamps the components to `0...1` and rounds them
- The mode → color table (`color(for:normal:insert:visual:)`): `.normal` → Normal, `.insert` → Insert, `.visualChar`/`.visualLine` → Visual

## Invariants and constraints

- **The hooks are called in the synchronous part of the tap callback.** What happens there is limited to the verdict (pure), assigning `pending` and one `queue.async`. Every AX call and every `NSScreen` query comes after the queue/main hop
- **AX runs only on the dedicated queue, and only the pid crosses over.** `AXUIElement` does not cross the queue boundary; only rects come back
- **The resolver's `readQueue` is not reused** — in a cold app this read can take up to 11 AX calls × 50ms when a flash adds the caret variants, and the resolver queue feeds the focus family cache that key dispatch depends on
- **The persistent display does not follow the caret.** The caret is read only for requests with a flash (`pendingFlash`), and `pump()` passes that need to the reader explicitly as `includesCaret`
- The only path that raises a flash (`modeDidChange`) always bumps the token and starts a new read, so a flash is never drawn from a read started without the caret. Budget: one flash costs at most 5 more AX calls
- **The window rect follows the same rule** — `includesWindow` is true only when `showsBadge && style == .windowBorder`, so Insert and flash-only requests do not make the three window round trips
- The style is carried in the `inFlight.request == desired` comparison, so a read started without the window is not reused for a window border request
- **Caret validity is one set, `isUsableCaret`.** The reader also uses the same predicate to decide whether to try the next variant — with two sets, the ladder would drop what the reader handed over
- The quirk where `(loc-1,1)` at the start of a line is a newline character and the rect lands at the end of the previous line is accepted. Chromium browsers quietly drop to the element rung — `AXEnhancedUserInterface` is not set
- **The display condition is the same as the menu bar ladder.** When `MenuBarIndicator.resolve` is not `.mode`, all three panels are `hide()`n at once. If the ladder is left during a read, that read is discarded by the token mismatch
- **Hiding the persistent display happens in one place, `hidePersistentPanels(keeping:)`, whatever the style.** Every reason the badge hides (Insert, leaving the ladder, toggle off, no pid, own pid, no anchor, style change) applies to the borders too
- When the style changes, the panel of the previous form is hidden at once in `reconcile`, and the new form is drawn after the read lands
- The two borders share the border panel, so even when `keeping` is a border, it is hidden if it differs from the form currently shown (`borderPanelStyle`) — switching window↔screen border follows the same contract
- **The own-pid path is the Settings window's path.** While the Settings window is open or the menu bar icon is clicked, VimAction is frontmost, so the resolver attaches to our pid
- Then `reconcile` neither reads nor touches `current`. It does, however, erase lies (hides the persistent display in Insert; hides the previous form when the style or persistent display setting changes)
- And it **invalidates the read in flight**: bumps the token, empties `pending` and expires the pending flash. A read in flight toward the previous app must not land and bring back what was just hidden (only `finish` clears `inFlight`)
- So the Picker's new form is drawn on the anchor event when the user returns to the app (`anchorDidChange` — the app activation notification arrives even when the pid is the same). If a path came back through `stateDidChange` alone, `current` would already hold that value and nothing would be redrawn, which breaks
- **VimAction's own pid is not used as an anchor.** The ladder runs on the non-self cache axis, so it is still `.mode` — left alone, the badge would attach to our own Settings window. It is not hidden either (flickering every time the menu opens is worse)
- **The ladder observation loop is level-triggered.** `onChange` is called at willSet (and, on the kill switch path, even off main), so there it only schedules a hop, and the re-arm reads the current value again and converges
- So `reconcile` compares only with its own current display (`current`), not with the previous event
- The observation block must only produce values and have no side effects. Calling a controller method inside it tracks the internal state too, and the loop wakes itself — so every stored property other than `isEnabled`, `isPersistentEnabled` and `style` is `@ObservationIgnored`
- **Flash requests live separately from `pending`.** Held together, an anchor or ladder event arriving during the read would overwrite it and a legitimate flash would vanish (Esc right after Cmd-Tab)
- A flash that could not be drawn for lack of an anchor is **discarded** — held on to, it would ride a much later anchor event and flash at the wrong time
- The flash ladder contains the persistent ladder, so "no flash frame = no anchor". The reverse (a caret but no element or window) shows only the flash and hides the persistent display
- **A reconcile in which nothing changed does not bump the token, and if the same state is being read with the same token, no new read is started** (`needsGeometryRead` is the pure owner of that check)
- Without the latter, every mode change would read twice — the ladder loop's re-arm is scheduled at the willSet of `mode` and arrives before the change's read lands, and the pending flash makes the check true
- **Panels never activate the app.** Only `orderFrontRegardless()` is used, with nothing from the `makeKey…` or `NSApp.activate` families — if activated, `FrontmostAppGate`'s frontmost cache would be overwritten with ourselves. The border panel that covers the screen is also `ignoresMouseEvents`, so it does not eat clicks
- **The pid comes from the resolver** (`EventTapController.observedProcessID`) — it targets the same app as the dispatch path. Not `FrontmostAppGate`
- **The coordinate conversion is one global flip**: `y' = NSScreen.screens[0].frame.maxY - (y + h)`. It holds unchanged on secondary displays (negative AX x)
- **Clamp to `visibleFrame`, choose the screen by `frame`.** When an app whose text view fills the window is maximized, the "outside above the element" rule sends the pill behind the menu bar or the notch. If the screen choice also used `visibleFrame`, an anchor inside the menu bar strip would not find its own display and would jump to the main screen
- The screen border is on the same axis: pick the screen whose `frame` overlaps the anchor rect (element or window) (no further AX reads; the first screen if none), and frame that screen's `visibleFrame` — framing `frame` would hide the top edge behind the menu bar and the bottom edge behind the Dock
- The window border does not use this axis — it frames the window rect as is (cut off by however much leaves the screen) and only pushes the label
- **No retry when there is no anchor** — that is the answer, and the next anchor event calls it again
- **A color change does not cause a geometry re-read.** Colors are not carried in `Presentation` (carried there, they would cost an AX round trip with unchanged geometry) and `needsGeometryRead` does not look at them either — the didSet of the three colors is only persistence + `repaintColors()`
- So colors take effect at once even on the own-pid path (with the Settings window open) — `current` is still the display of the previous app left on screen, and the repaint runs with that value
- **`Presentation` carries the mode, not the label** — to push a color into a panel on screen, it has to know which mode it is showing. `label` is derived from `mode.overlayLabel`, so equality means the same
- **The text color is derived from the effective background color (the user's color, or the accent color when unset)** — text is black only on light colors where white text contrast falls below 3:1 (yellow 1.41:1, green, orange, graphite)
- The text color check ignores alpha — it computes luminance from the three components alone, so even on a translucent background the label is opaque black or white
- Color is never the only distinction — the label text is always there, and the border's corner label is the same pill view, so there is one rule
- **That the flash is drawn above the badge is guaranteed by the difference in window level** (flash `.statusBar`, persistent display `.statusBar - 1`). In apps without a caret the flash covers the badge completely
- In apps with a caret the flash is below the caret and the badge at the element corner, so for 1 second after a change two identical labels are visible together — a direct result of the decision that the flash starts from the caret
- The pure layer (verdict, read coalescing, ladder, placement, color conversion, contrast) is pinned by the tables in `ModeIndicatorLayoutTests`, `ModeIndicatorControllerTests` and `ModeIndicatorColorTests`
- Under tests it does nothing — the wiring is behind the XCTest guard of `bootstrap()`, the verdict is blocked when no input has ever been pushed, and panels are created only on first display
- Tests call the own-pid path directly on that premise (it neither reads nor draws, so only `token` is observed — which is why `token` is `private(set)`)

> **why:** The rules for hooks and AX placement come from the invariant that keeps the tap callback light. Persistent caret tracking that repositions on every key would meet the "constant load on main" review condition. Related decision: [20260725_tap-main-runloop-and-callback-light.md](../../decisions/references/20260725_tap-main-runloop-and-callback-light.md)

### Known limitations

- **While the kill switch is tripped, the persistent display stays.** It trips when main is frozen, so `orderOut` cannot be called — meanwhile the badge (or border) keeps claiming "NORMAL"
- **Entering Secure Input is observed only by the watchdog polling**, so the persistent display disappears one tick late (the same delay as the menu bar)
- **Following a window drag is only as good as the notifications.** Window geometry change notifications arrive in bunches, and the 1-in-flight coalescing folds the burst — with the window border, a lag of the border trailing the window is visible
- **For a window spanning two displays, the label's screen is chosen in `NSScreen.screens` order** — not by largest intersection
- **The caret of a Visual selection is the selection start (`loc`)** — with the selection extended backwards, the flash appears below the selection start
- **A border over a full-screen app has its top edge lowered by the height of the menu bar strip** — `visibleFrame` excludes that strip even when the menu bar auto-hides

## Related

- Display ladder: [reentrancy-and-safety.md](reentrancy-and-safety.md) (menu bar glyph priority) — the overlay is the second consumer of that ladder
- pid source, read queue discipline, resolver notifications: [focus-and-dispatch-reads.md](focus-and-dispatch-reads.md)
- App shell, settings toggles, Pickers, UserDefaults keys: [app-shell.md](app-shell.md), [profiles-and-config.md](profiles-and-config.md)
