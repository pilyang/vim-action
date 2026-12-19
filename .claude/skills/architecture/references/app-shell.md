---
last-verified: 2026-12-13
paths:
  - VimAction/VimActionApp.swift
  - VimAction/AppState.swift
  - VimAction/SettingsView.swift
  - VimAction/DockIconController.swift
  - VimAction/LaunchAtLoginController.swift
  - VimAction/UpdaterViews.swift
  - VimAction/AccessibilityPermissionMonitor.swift
---

# App shell

An `LSUIElement` menu bar background app. It is a SwiftUI `MenuBarExtra` + `Settings` scene, and normally has no Dock icon and no app menu. The menu bar glyph priority is covered by [reentrancy-and-safety.md](reentrancy-and-safety.md), and the config-related menu items by [profiles-and-config.md](profiles-and-config.md).

> **why:** As a background utility, the principle is "visible only when needed". The Dock icon shares the lifetime of the Settings window, the permission request is kept to AX alone, and state the system owns is queried again rather than mirrored.

## Settings window open/close and the Dock icon

```mermaid
flowchart LR
    O["Settings window opens"] --> A["SettingsView.onAppear<br/>(TabView root)"]
    O --> W["SettingsWindowReader<br/>viewDidMoveToWindow"]
    A --> D["AppState.settingsWindowDidAppear()"]
    D --> P["DockIconController: .regular + NSApp.activate"]
    D --> L["LaunchAtLoginController.refresh()"]
    D --> F["onboarding flag lowered"]
    W -->|"settingsWindowDidConnect(_:)"| K["reference window (weak)"]
    C["NSWindow.willCloseNotification"] -->|"closing window === reference window"| Q["DockIconController: .accessory"]
```

| Signal | Means | Reason |
|---|---|---|
| Promotion | `SettingsView.onAppear` | As an `.accessory` app, the window never becomes key, so `didBecomeKey` does not arrive. This is the only public signal that arrives on every reopen |
| Reference window capture | `SettingsWindowReader` (`NSViewRepresentable`, `.background` of the `TabView` root) hands over its own `NSWindow` directly | The view is inside that window, so by definition it is the Settings window. No predicate, enumeration or timing guess |
| Demotion | `willCloseNotification`, but only when the closing window is the one handed over | Sparkle opens titled ordinary `NSWindow`s, so a predicate check gives false positives |

- `.regular` exposes the Dock icon and the top app menu as one set. There is no API that turns on the icon alone (accepted — it also brings the benefit that ⌘W and ⌘Q work normally)
- Only promotion is accompanied by `NSApp.activate`. Otherwise the window stays buried behind other apps and only the icon appears. Demotion does not get it
- If no window was handed over, there is no demotion. An icon left behind is the fail-safe side
- `settingsWindowDidAppear()` doubles as the Dock hook, onboarding wrap-up and login item re-query, so it is idempotent
- The open hook and the reader are attached to the `TabView` root. Placed inside one tab, the hook does not fire when another tab opens by default
- Under XCTest and in previews, `DockIconController.forCurrentEnvironment()` creates an inert variant (no subscription to live window notifications, no policy change)

## Settings window — `TabView` with 4 tabs, fixed at 460×560

| Tab | Contents |
|---|---|
| General | Permission status + Behavior (launch at login, Normal escape) + Updates toggle + a collapsed `DisclosureGroup` "Diagnostics" |
| Indicator (`text.cursor`) | The on-screen mode indicator section + the "Colors" section. Values, persistence and on-screen effect are owned by `ModeIndicatorController`; the view only binds ([mode-indicator-overlay.md](mode-indicator-overlay.md)) |
| Apps | Config file status ([profiles-and-config.md](profiles-and-config.md)) |
| About | Version + check for updates + links |

- General comes first in tab order, but the default selection is Apps. Only the first window opened by launch onboarding is General
- The permission section sits at the very top of General when not granted, and moves to a single line after Behavior and Updates once granted
- Indicator first section: the indicator toggle, and below it the "Show" Picker (only on change / also during Normal and Visual — `.disabled` when the toggle is off)
- Indicator first section: the "Indicator style" Picker (badge / window border / screen border — `.disabled` when the toggle is off or there is no persistent display)
- "Colors": Normal, Insert and Visual `ColorPicker`s (in that order, `supportsOpacity: true`) and "Reset to system accent" (clears all three; `.disabled` when all three are unset). The whole section is `.disabled` by the toggle
- An unset color shows the sRGB interpretation of the accent color at that moment. A value equal to the effective color is not assigned to the controller, so merely opening the panel does not freeze the accent color into a snapshot
- Without an explicit height, the greedy grouped `Form` freezes the window at an arbitrary height. Overflowing content scrolls inside the grouped Form itself

> **why:** The reason for coming back is almost always to check the config file status, so the default tab is Apps. Permissions are not a tab of their own because after granting they are one line, and before granting discoverability is solved by the pushes below, not by a tab.

## Launch at login — `SMAppService.mainApp`

- `LaunchAtLoginController` (`@MainActor @Observable`), 3 seams `currentStatus` / `register` / `unregister`
- Opt-in, with no implicit registration path (General > Behavior toggle, default off)
- The state SSOT is `SMAppService.mainApp.status` alone, with no UserDefaults mirror. Only `.enabled` is on
- The result of a toggle write is also decided by the re-queried status, not by the requested value. On failure: the toggle reverts + an inline reason + a log
- The re-query point is `settingsWindowDidAppear()` (every time the window opens)

> **why:** The user can turn it off in System Settings without notice, so a mirror is bound to drift. The boundary criteria: [20260809_settings-storage-boundary-and-ui-writes.md](../../decisions/references/20260809_settings-storage-boundary-and-ui-writes.md)

## Automatic updates — Sparkle 2.x

- The app target's first remote SPM dependency, pinned to 2.9.5
- `SPUStandardUpdaterController` is owned by `AppState` but only created (`startingUpdater: false`); it is started only behind the XCTest guard of `bootstrap()`. Tests and previews do not query the appcast
- The feed and public key are owned by the partial Info.plist (`VimAction/Info.plist`, merged with `GENERATE_INFOPLIST_FILE`). `SUFeedURL` is a fixed GitHub Releases URL, and `SUPublicEDKey` is the EdDSA public key
- The EdDSA private key exists only in the login keychain and GH Secrets. It is not committed to the repository
- UI: a shared check button (menu bar + About tab, subscribing to the `canCheckForUpdates` KVO with Combine) and the automatic check toggle in the General tab (Sparkle owns persisting its value). Everything after the check is Sparkle's standard UI
- The automatic check default is left to Sparkle's standard consent prompt

> **why:** With direct distribution there is no store update channel; Sparkle needs no server, only one static appcast; and with the sandbox off, no XPC setup is needed either. A custom implementation (reinventing download, verification and replacement) and relying on brew upgrade (DMG installers would lose the channel) were rejected.

Release notes in the update dialog:

- They are a `<description sparkle:format="markdown">` inlined in the appcast item, and the source is the annotated tag body of the release tag
- The release workflow extracts the body before the build and places it as a `.md` with the same basename as the DMG, and `generate_appcast --embed-release-notes` embeds it. The link approach breaks because the URL is built relative to `SUFeedURL`
- The Version History button of the "You're up to date" alert is the `sparkle:fullReleaseNotesLink` (the GitHub Releases list) that `--full-release-notes-url` plants
- The appcast has one item per release, so a user who skipped several versions sees only the latest version's notes. The rules for writing notes are owned by `CLAUDE.md`

## Permissions and onboarding

- Permissions are runtime TCC, not build entitlements. App Sandbox is off (direct Developer ID distribution) — CGEventTap and AX are impossible in the sandbox
- Onboarding requests Accessibility only. The General tab permission section + 1-second polling detect the grant and install the tap without a restart. Input Monitoring is added only when the need is proven
- Discoverability when not granted comes from 2 pushes: the Settings window opens automatically once at launch (General tab) + a warning row at the top of the menu while not granted (`Grant Permission…` / `Open System Settings`)
- The automatic open calls `@Environment(\.openSettings)` from the `label:` view of `MenuBarExtra` (`MenuBarLabel`). Menu content is not created until it is opened, but the label is rendered at launch
- `NSApp.sendAction(Selector(("showSettingsWindow:")))` does nothing from macOS 14 on
- The one-time check uses the **presence** of the `didShowOnboarding` key in `UserDefaults` (`shouldPresentOnboarding`). Checked by value, an unset key cannot be told apart from `false`
- The flag is lowered where the window appears, not where it is requested. In between, `SettingsView.init` reads it to decide whether to open on the General tab, and if the open silently fails, the next launch tries again

> **why:** The TCC requirement depends on the tap kind — an active tap needs Accessibility, a listen-only one Input Monitoring. The product must swallow keys and replace them, so it is an active tap, and AX alone is enough.

> **why:** The `AXIsProcessTrustedWithOptions` prompt appears only once per TCC state. So with only `Grant Permission…` in the warning row, the second click would be a silent no-op, and an `Open System Settings` deep link that always opens sits beside it.

## Invariants and contracts

- Dock icon demotion is judged only by the identity of the handed-over window. Predicate or enumeration checks are forbidden, and the failure direction is the icon staying
- The app keeps no mirror of state the system owns (login item status, Sparkle automatic checks) ([profiles-and-config.md](profiles-and-config.md) UserDefaults ↔ YAML boundary)
- `AppState` init does no IO. Startup and IO come behind the XCTest guard of `bootstrap()`
- The Settings window open hook is on the `TabView` root and is idempotent

## Related

- Place in the system: [system-overview.md](system-overview.md)
