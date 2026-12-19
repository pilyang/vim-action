# The indicator anchor is a caret → element → window ladder, updated only on events

- **Decided**: 2026-09-06

## Decision

- The anchor is chosen by a precision ladder (caret → focused element → focused window → none). The flash starts from the caret and the persistent display from the element, and the persistent display does not follow the caret
- Updates happen only on events — mode switches, focused element changes, app activation, window move/resize, display reconfiguration. There is no repositioning per key and no polling
- AX reads happen on an indicator-only queue, off the main thread and the callback, with only the pid passed across. Only a rect comes back
- The caret is read in the order `AXBoundsForRange (loc,1)` → `(loc-1,1)` → text markers. Zero-length ranges are not used
- `AXEnhancedUserInterface` is not set on any app. Chromium browsers accept having no caret and drop to the element level

## Reasons

- Measured (2026-09-06, real device, 2 displays). One read takes 2~40ms, first contact with an app 30~45ms

| App (text engine) | Element rect | `AXBoundsForRange` | Text marker | Notes |
|---|---|---|---|---|
| TextEdit and Notes body, Safari address bar (AppKit) | Y | Y | – | A zero-length range returns the rect one line up |
| Safari page input, textarea and contenteditable (WebKit) | Y | Y | Y | Exact even at length 0 |
| Chrome and Arc (Chromium default AX mode) | Y | N | N | Inline text boxes are loaded only in full mode, so range rects are empty |
| Slack composer (Electron, `AXManualAccessibility` on) | Y | N | Y | A contenteditable root, so no range rect. With a selection at the end of the content, the marker degrades to the element rect |
| Notion blocks (Electron) | Y | N | Y | |
| Ghostty | Y (the whole surface) | N | N | |

- A non-activating `NSPanel` prototype (200ms period) cycled through 7 apps to run the ladder. Even on a secondary display to the left of the main display (negative AX x), a global flip using the main screen's height alone aligned the pixels, and it never once took the frontmost app away
- The caret anchor is the best UX, but depending on the app family it does not exist. Element rects are practically universal and the window rect always exists. So it is defined as one ladder instead of choosing per app
- Persistent caret tracking would need AX re-read on every key, which hits the review condition ("constant load on main") of the [tap main run loop decision](20260725_tap-main-runloop-and-callback-light.md). Mouse wheel scrolling cannot be observed, so the badge would drift. A flash that disappears after 1 second has no such drift
- Chromium exposes the caret when `AXEnhancedUserInterface=true` is set (the return value is NotImplemented, but it takes effect). Still, it is a VoiceOver flag, so every tab of the browser goes into full AX mode, and web apps may change behaviour when they detect a screen reader. It is not proportionate for one badge. Electron's `AXManualAccessibility` is a per-app opt-in that the auto probe already sets, so it is not new contact

## Rejected alternatives

| Alternative | Why rejected |
|---|---|
| The persistent display keeps tracking the caret | The review condition above and scroll drift. Tracking based on `kAXSelectedTextChanged` also misses scrolling and fires differently per app |
| Element-only anchor | In large text areas the switch feedback is far from where the eye is |
| Window-only anchor | Cannot say which input field |
| Per-display coordinate conversion | A global flip was measured to be enough |
| Reading on the resolver `readQueue` or the post queue (the first plan written) | Both load the key dispatch path. In a cold app this read can take up to 11 AX calls × 50ms and starves the focus family cache |
| Exposing it as a per-app opt-in setting | On hold — demand has not been shown. Add it additively if it appears |
