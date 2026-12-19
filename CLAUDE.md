# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

# VimAction

A macOS menu-bar background app that provides system-wide Vim key bindings (Swift/SwiftUI, Xcode).

<!-- context-kit:workflow:start -->
## Project skills (required workflow)

- To understand the structure or a flow, or before starting work that affects the structure, read the current structure with the **architecture skill** first. When that work finishes, update the structure documents in the same turn. Update them even when no decision is recorded.
- Before changing something already decided, or when the reason is in question, look at the table of the **decisions skill** first. Do not record decisions on your own: at the end of the work propose candidates, and record only what is approved. Not recording is the default.
- At the start of a session or when picking work up, check the active plans with the **plans skill** first. Recording a plan for multi-session work, updating its progress and cleaning it up when finished also go through the plans skill.
- Facts about Vim behaviour and the definition of how a feature behaves live in the tests, tuning values in the code constants and their comments, conventions and always-on rules in this file — none of them is recorded in decisions.
<!-- context-kit:workflow:end -->
- The rules of the three skills above (each `SKILL.md`, `references/_template.md`, this section) are maintained with [context-kit](https://github.com/pilyang/context-kit). To bring the rules up to the latest baseline, use context-kit's upgrade; what this repository deliberately does differently goes in each skill's "Project adjustments" section.

## Common commands

```bash
# Engine (pure Swift) tests — the fastest feedback loop
swift test --package-path Packages/VimActionCore

# A single engine test
swift test --package-path Packages/VimActionCore --filter <TestClassOrMethodName>

# App unit tests (UI tests excluded)
xcodebuild test -project VimAction.xcodeproj -scheme VimAction \
  -destination 'platform=macOS' -only-testing:VimActionTests

# App build only (same as CI — compile check without signing)
xcodebuild build -project VimAction.xcodeproj -scheme VimAction \
  -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO

# Watch the dogfooding logs — `.debug` is not kept in the log store, so `log show` cannot be used to judge it,
# and zsh shadows `log`, so the absolute path is required.
/usr/bin/log stream --level debug --predicate 'subsystem == "dev.pilyang.VimAction"'
```

CI (GitHub Actions) runs two jobs, the engine tests and the app build above, on every pull request and every push to main.
**The build-warning baseline is zero** — when a new warning appears, deal with it on the spot.

## Commit and release tag conventions (since 2026-08-11)

- **Commit messages are in English** — the `feat(scope): ...` form, type and body all lowercase English (feat, fix, docs, chore and so on).
- **Release tags are in English too** — the tag name is `vX.Y.Z`; the annotated tag message and the release notes are all English.
- **The source of the release notes is the annotated tag body** — always create it with `git tag -a vX.Y.Z`; the title line is `VimAction X.Y.Z`, and the changes go in the body after a blank line. This body appears as it is in the **app's update dialog** (rendered as markdown) and at the **top of the GitHub Release body**. The release workflow rejects a lightweight tag or an empty body before building. The title line does not go into the notes (the release gets its own title).
- **Keep the release notes short** — they are read in the update dialog, where long prose goes unread. Aim for **one or two paragraphs**, covering only the changes users can see, in the users' language. Do not try to cover every change in the release — the full list is appended automatically to the GitHub Release as "What's Changed". Leave out commit type prefixes (`feat:`), pull request numbers and trailers (`Co-authored-by:`). The notes are rendered as markdown, so a `#`, `>` or `1.` at the start of a line unintentionally becomes a heading, a quote or a list.
- **Pull request titles and bodies are in English too** (since 2026-08-15).
- The older style in the git history (uppercase `FEAT(...)` plus Korean) predates this rule — follow this rule, not the style of the history.

## The big picture of the architecture

Key input enters only through a single `CGEventTap` → `KeyTranslator` normalizes the CGEvent into a `Key` → the pure Swift **mode engine** (`VimEngine` in `Packages/VimActionCore`, no macOS dependency) interprets the `Key` as an abstract `VimAction` → the **strategy dispatcher** picks, per app/element, Accessibility (AXUIElement) execution or Keyboard (synthetic event) execution → all output goes through the single `ActionExecutor`, which attaches the reentrancy marker to synthetic events to prevent infinite loops.

Core invariant: interpretation (the engine) and execution (the adapters) are separate — the engine knows nothing about how things are executed. Engine logic is tested with `swift test`, without macOS. The references of the architecture skill are the single source for the detailed structure and invariants.

## What to know when writing tests

**Injection seams**: synthetic output is verified by injecting a collector into `ActionExecutor(postEvent:)` and checking key codes, flags and markers (creating a CGEvent needs no TCC, so this works headless). For the config layer, inject in-memory implementations into `ConfigLoader.FileSystem` and `ConfigSeeder.FileSystem` — **no test may touch the real `~/.config`.**

**Defaults change under XCTest**: the execution sink and `FrontmostAppGate` are swapped for harmless ones under XCTest. Left as they are, tests would inject real arrow keys into the machine, or, when tests run in Ghostty (the main terminal, so this is the normal workflow), the app gate would switch on and flip the decision tests wholesale. Tests that verify behaviour inject their own through `init`.

**Assertion trap — `defaults.bool(forKey:)` returns `false` for an unset key too.** When verifying persistence, unless `object(forKey:) != nil` comes first, the test passes even if the persistence code is deleted entirely (in M1, four places were actually in this state). For the same reason, when verifying that a file is "not overwritten", assert **whether the write seam was called**, not the content — a regression that overwrites with the same bytes is not caught by comparing content.

## Swift 6 language mode — three remaining spots

The probe (2026-09-16) found these three Swift 6 strict-concurrency violations left in the app sources. The rest of the app sources are clean.

- `AccessibilityPermissionMonitor.swift` — references `kAXTrustedCheckOptionPrompt` (a global `var`)
- `EventTapController.swift` — sends a non-Sendable `CGEvent` across a concurrency boundary (with a recommendation to import CoreGraphics `@preconcurrency`)
- `ModeIndicatorPanel.swift` — accesses the main-actor-isolated `alphaValue` and `orderOut` from the fade-out `completionHandler` (a Sendable closure)

**The `SWIFT_VERSION=6.0` override cannot be used as the probe** — a command-line setting also compiles the SPM dependency Yams in Swift 6 mode, and the build stops on Yams errors before reaching the app target. Instead, keep Swift 5 mode and pass `SWIFT_STRICT_CONCURRENCY=complete`: the same problems come out as warnings and the build runs to the end. Doing it as a **command-line override** instead of editing the pbxproj rules out forgetting to revert it. `clean` is required — an incremental build skips compilation and shows zero warnings:

```bash
xcodebuild clean build -project VimAction.xcodeproj -scheme VimAction \
  -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO SWIFT_STRICT_CONCURRENCY=complete \
  2>&1 | grep "warning:" | grep "$PWD/VimAction/" | sort -u
```

## Accessibility (TCC) permission — care in local development

At runtime the app asks TCC for **the Accessibility permission only** (no Input Monitoring needed, App Sandbox off).

**For dogfooding, a Developer ID–signed build is recommended** (since 2026-08-10 — this machine's keychain has a Developer ID Application certificate). The signing identity is stable, so even when the app is replaced in `/Applications`, **the TCC grant survives rebuilds** and the reset procedure below is unnecessary:

```bash
# Replace /Applications/VimAction.app with the built .app, then launch it
xcodebuild build -project VimAction.xcodeproj -scheme VimAction -configuration Release \
  -destination 'platform=macOS' \
  CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM=X6DU3VVLRZ \
  CODE_SIGN_IDENTITY="Developer ID Application" ENABLE_HARDENED_RUNTIME=YES \
  CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO OTHER_CODE_SIGN_FLAGS=--timestamp
```

When dogfooding with the default local build (ad-hoc signed), **the cdhash changes on every rebuild and invalidates the existing TCC grant** — even when the checkbox in System Settings looks on, it is a stale entry, and `AXIsProcessTrusted()` may be false (menu bar glyph `square.dashed`).

To resolve it:

```bash
# Reset the stale TCC entry, launch the app → grant it again to the current build in System Settings
tccutil reset Accessibility dev.pilyang.VimAction
```

Once it is granted again, the app's one-second polling notices it without a restart and installs the tap.

## Regenerating the README demo media

The media in `docs/assets/` (demo.gif, how-it-works.gif, menubar-*.png, icon.png) are not remade by hand; they are regenerated with Swift scripts (`render-demo-gif.swift`, `render-howitworks-gif.swift`) from the source recordings and screenshots in `assets/readme/` of the main checkout. Rendering uses only AVFoundation, CoreGraphics and ImageIO and depends on no outside tool such as ffmpeg.

- `assets/readme/` is **not tracked by git**, so backing it up is up to the user.
- `menubar-secure-input.png` is not a real capture: it is the `lock.square` SF Symbol the app uses, rendered over a captured background.
- `icon.png` is the system-rendered icon of the installed `/Applications/VimAction.app`, extracted with `NSWorkspace.shared.icon(forFile:)` — when the app icon changes, extract it again the same way.
