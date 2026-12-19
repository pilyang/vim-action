---
last-verified: 2026-12-13
paths:
  - Packages/VimActionCore/Sources/VimActionConfig
  - VimAction/ConfigStore.swift
  - VimAction/ConfigFileSystem.swift
  - VimAction/ConfigPaths.swift
  - VimAction/BundledConfig.swift
  - VimAction/BundledConfig
  - VimAction/ResolvedProfile.swift
  - VimAction/ProfileScaffold.swift
  - VimAction/Preferences.swift
---

# Profiles and config

## Flow

```mermaid
flowchart LR
    B["3 bundled yaml files<br/>(BundledConfig)"] -->|"seed: missing files only"| F["~/.config/vim-action/<br/>config.yaml, profiles/&lt;bundle-id&gt;.yaml"]
    F --> L["VimActionConfig loader<br/>(Yams)"]
    L -->|"snapshot + ConfigWarning/ConfigError"| S["ConfigStore"]
    S -->|"apps: false entries"| G["FrontmostAppGate<br/>disabledBundleIDs"]
    S -->|"converted once at load"| R["ResolvedProfile"]
    R -->|"profileProvider → DispatchContext"| A["adapters and mappers"]
    M["menu bar 'Reload Config'"] --> S
    T["menu bar 'Disable for This App'"] -->|"settingAppEnabled line edit"| F
```

## Components

| Item | Responsibility |
|---|---|
| `VimActionConfig` target | Schema types, parser, loader, seeding policy and `settingAppEnabled`. Its only dependencies are `VimEngine` and Yams, and Yams is attached to this target alone |
| `ConfigStore` (`@MainActor @Observable`) | The live seam implementations (`ConfigLoader.FileSystem.live`, `ConfigSeeder.FileSystem.live`), reading bundle resources, and the single point of os.log for warnings and errors (category `config`) |
| `ResolvedProfile` | Converts `AppProfile` once at load into a Sendable value for execution. `ConfigKeyStroke`→`KeyStroke` is exhaustive, and append inheritance is baked in through `motionOverride(for:)` |
| App target | Key notation → `CGKeyCode` conversion, reload triggers, bundle resources, the real file system |

- `VimActionConfig` knows neither os.log nor the file system. It returns warnings and errors as values (`ConfigWarning`/`ConfigError`), and reads and writes only through injected closure seams
- The mappers do not know the config vocabulary (`VimActionConfig`). They see only `ResolvedProfile`
- `ConfigStore` init does no IO (it is also created under XCTest and in previews). The only IO is `seedAndLoad()` (bootstrap, behind the XCTest guard) and `reload()` (menu)

> **why:** The config layer is an SPM target so that it is tested in the same headless `swift test` loop as the engine, without the real `~/.config`, and so that the Yams dependency stays inside the target boundary. Putting it in the app target only gained reuse of `KeyStroke`, so it was rejected.

## Files and the read model

- The root is `~/.config/vim-action/`. One `config.yaml` and one `profiles/<bundle-id>.yaml` per app; each is the final value on its own
- Seeding is per file. It copies only files that are missing, and does not look inside a file that exists. What ships is `config.yaml` (an off list of terminals and editors with Vim extensions) and the Slack and Notion profiles
- There is no merging. A default is expressed by the absence of a value, and the code fallback (the mapper key table, the scroll ladder) is used. There is no notion of layers that a value comes from
- `config.yaml` alone owns per-app on/off. `profiles/` is only for behaviour overrides of special apps; most apps should need no profile
- The accepted cost: later versions cannot update entries inside existing files. New profile files come in through seeding
- A deleted profile file comes back on the next launch. To stop using a profile, empty its content or turn that app off in `config.yaml`

> **why:** The file is the SSOT and the user is its editor. With merging, the user could not delete a default, and "values not in my file" would apply. Related decision: [20260802_config-files-user-owned-yaml.md](../../decisions/references/20260802_config-files-user-owned-yaml.md)

## Schema v1

`config.yaml` is a single `apps:` map of bundle-id → bool. An app not in the map is on by default (the verdict belongs to the app gate).

| Profile field | Value | Meaning |
|---|---|---|
| `name` | string | For display |
| `strategy` | `accessibility` / `keyboard` / `auto` | Unset means `AppProfile.defaultStrategy` (`auto`). auto is decided by the probe ([auto-strategy-probe.md](auto-strategy-probe.md)) |
| `keyboard_family` | `key_mapping` (default) / `force_text` | force_text bypasses the element filtering of keyboard execution and always emits the TextArea sequences. Explicit only; automatic detection never picks it |
| `scroll` | `half_page_lines` / `full_page_lines`, integer 1...200 | When set, it wins over the exact AX viewport value, and that extent skips the AX read |
| `motions` | motion name → key sequence or `disabled` | Per-motion override. Propagates automatically to movement, editing and Visual |
| `actions` | `open_line`, `paste`, `undo`, `redo`, `scroll` → key sequence or `disabled` | Replaces only that action's own keys. `scroll` accepts only `disabled` |

```yaml
motions:
  document_end: [cmd-down]
  document_start: disabled   # gg, dgg and vgg all become honest skips
actions:
  open_line: [shift-return]  # o = line end + Shift-Return, O = line start + Shift-Return + up
```

- Disable means the same at execution as a mapper `nil` (unsupported skip). No silent unlogged swallow arises
- An empty array `[]` is not a disable but warn+ignore. It guards against typos and protects the mapper invariant "supported ⟹ not an empty sequence"
- There is no axis to override the same motion separately for movement, editing and Visual. An action changes only its own keys, and a position prefix always goes through the motion lookup
- The append-only motions (`charRightForAppend`/`lineEndForAppend`) are not in the vocabulary and inherit the override or disable of `char_right`/`line_end`
- Overridden `undo`, `redo` and `paste` are still held back on non-QWERTY layouts. The layout guard does not look at the profile (overly conservative, accepted)
- All keywords are lowercase snake_case. A token is `[modifier-]key`, and the modifiers are `cmd`/`opt`/`ctrl`/`shift` (in any order)
- Key names in v1, 11 of them: `left` `right` `up` `down` `return` `escape` `tab` `home` `end` `page_up` `page_down`. Character keys are excluded in v1
- Not exposed in YAML: `chunkStrokes`/`chunkInterval` (the safety device of the execution abort latch — code constants), the master toggle and the Normal escape option (see the boundary below)

> **why:** Per-motion overrides, replacing only an action's own keys, using the mapping value for disable, the reasons for lowercase notation and the rejected alternatives: [20260802_profile-override-model-v1.md](../../decisions/references/20260802_profile-override-model-v1.md). The scroll priority doubles as the workaround for apps whose AX misreports the viewport (bundled Notion 12/24) — if AX won, users would lose the means to fix it in misreporting apps

## Loader robustness

| Input | Handling |
|---|---|
| Unknown key, motion name, action name or key token; non-lowercase token | Only that entry is warn+ignored. Forward compatibility — the remaining field (`per_element`) folds into this |
| `strategy` or `keyboard_family` value outside the vocabulary | That entry gets an `invalidValue` warning and is ignored. Sibling fields and the file survive |
| scroll out of range or not an integer | That entry is warn+ignored |
| One token inside a sequence is broken | The whole entry (motion or action) is dropped. No half-right sequence is built |
| The whole file fails to parse | Only that file is treated as absent + an error is returned |
| Duplicate keys inside one mapping | The whole file fails. Yams `compose` throws with no lenient option (accepted in v1 — getting around it means writing event-level parsing by hand) |

- Duplicate keys are common in hand editing, and the whole file then counts as missing. For `config.yaml`, every app that was turned off comes back on. So the app does not leave this error only in the log; it shows it to the user

## Applying and reloading

- Warnings and errors are always shown as of the latest load
- A snapshot is applied when there are no errors or on the first load. The first load applies even a partial snapshot (there is no previous valid one); a later reload that fails keeps the previous valid one
- The menu always has a config status line (`configStatusText`). An NSAlert appears only when 'Reload Config' fails (`NSApp.activate` first). Errors at startup do not pop up
- In bootstrap, the config load comes before the tap install. This closes the window in which the tap stands with an empty gate
- Per-app off goes to `FrontmostAppGate.disabledBundleIDs` (`AppState` pushes it on load and reload). The pure verdict is `isDisabled(_:disabledBundleIDs:)`

> **why:** Without partial application on the first load, one broken `config.yaml` would make even the sound profiles be ignored. The app's application layer does not undo the loader's per-file independence.

## Consumption on the dispatch path

- `handleKeyDown` takes a snapshot at key input with `profileProvider(frontmostBundleID)` (a dictionary read — keeps the callback light) and carries it to the sink as `DispatchContext` (family + profile)
- The single lookup point for overrides and disables is `MotionKeyMapper.keyStrokes(for:profile:)` (optional return). It propagates to editing, Visual, command prefixes (paste position, o/O, scroll repeat) and yank collapse
- disabled propagates `nil` upward and skips a compound action as a whole. The Visual session mechanics (entry, wise switch, collapse) stay literal
- The adapter's `Mapping.disabledByProfile` is counted separately from unsupported (classified by re-looking up `.empty`). The paste-wise memory of `.edit` is kept only after the post is confirmed
- The scroll line count is decided by `CommandKeyMapper`: explicit profile value > exact AX value > code constants 15/30

## UI and file writes

- The Settings window is read-only. The `Configuration` section of the Apps tab shows only the status, the error list, the warning count, the apps turned off, the profile list, and opening config.yaml or the folder. There is no list of running apps and no per-app toggle (tab layout in [app-shell.md](app-shell.md))

| Write path | How | Existing file |
|---|---|---|
| Bundle seeding `ConfigSeeder.seed()` | Creates only missing files | Never overwritten |
| Profile scaffold `ConfigStore.prepareProfileFile(for:)` | The same `seed` path | The seeder guards it with `.skippedExisting` |
| Per-app on/off `ConfigStore.setAppEnabled` | `settingAppEnabled(in:bundleID:enabled:)` line edit; uses only the `ConfigSeeder.FileSystem.writeFile` seam and does not go through `seed()` | Only that line changes |

- A line edit is only a value token replacement / a one-line insertion / an `apps:` block appended at the end of the file, and it preserves indentation, trailing comments and whether there is a trailing newline. Re-enabling is a value replacement (`false`→`true`), not a line deletion
- Safety contract ① In the error state (a `ConfigError` on the last load) the store refuses, and the menu toggle is `.disabled` in that state
- Safety contract ② `nil` = leave untouched: a duplicated top-level `apps:`, a duplicated entry, the `apps: {}` flow form, a bundle id outside `[A-Za-z0-9._-]`, an original that already fails to parse
- Safety contract ② Right before returning, the result is parsed with `GlobalConfigParser`, and it is returned only after proving "no errors + apps map == original + this entry"
- Safety contract ③ Whichever step blocks it, it falls back to an NSAlert (`NSApp.activate` first) + `openConfigFile()`
- The scaffold template (`profileScaffoldYAML`) is all comments, so creating it alone changes no behaviour, and there is no automatic reload after creation
- This is the only point where a bundle id becomes a file path, so the scaffold rejects `/`, a leading `.` and the empty string

> **why:** The UI does not replace the editor; it only types the single most frequent line for the user. The reasons for the ban on re-serialization and for the three safety contracts: [20260809_settings-storage-boundary-and-ui-writes.md](../../decisions/references/20260809_settings-storage-boundary-and-ui-writes.md)

## Menu bar items

| Item | Behavior |
|---|---|
| Permission warning row | At the very top when not granted ([app-shell.md](app-shell.md)) |
| Config status line | `configStatusText`, always |
| Reload Config | NSAlert only on failure |
| Open config.yaml | `openConfigFile()` (shared with the Settings button and the Finder fallback) |
| `Frontmost: <bundle-id>` | The target app from the non-self cache |
| Disable for This App | The off side is checked. `isOn` is derived from `disabledBundleIDs`; the write is an `AppState.setAppEnabled` custom `Binding` |
| Copy Bundle ID | `Clipboard.write` |
| Open / Create Profile | The title changes with whether the file exists |

- When the 'Disable for This App' write succeeds, the existing `reloadConfig()` carries it through to the gate push. The write alone does not take effect

> **why:** The target is "the app I was just using", so a round trip through the Settings window is itself the friction this feature removes. The checkmark is on the off side because the default is on and what the user does is pick the apps they will not use and turn them off (the same direction as the `apps:` map).

## Non-self cache

- The menu target is `FrontmostAppGate.lastNonSelfBundleID`. The target app is kept even when menu interaction, `NSApp.activate` or the Preferences window bring VimAction to the front
- The pure derivation is `nonSelfTarget(bundleID:processID:selfBundleID:previous:)`, and it updates the (bundleID, pid) pair together. nil or itself keeps the previous value ("unknown right now")
- The pid half (`lastNonSelfProcessID`) is used when the menu's auto verdict display (the "Strategy:" line) looks up the verdict cache ([auto-strategy-probe.md](auto-strategy-probe.md))
- The gate verdict does not look at this cache. The verdict stays on `frontmostBundleID`
- The disabled display of the menu bar glyph (`minus.square`; priority in mitigation ⑤ of [reentrancy-and-safety.md](reentrancy-and-safety.md)) also looks at this cache. So clicking the icon does not make the display flicker, and it always matches the checkmark
- `FrontmostAppGate` is `@Observable` so that the menu and the glyph redraw on cache changes. On the hot path the read is only `access`, which returns at once when there is no tracking scope, and notifications fire only on real transitions through the equality guards of the two `update`s
- `@ObservationIgnored` is required on `observerToken`, which `deinit` touches

## UserDefaults ↔ YAML boundary

| Store | Contents |
|---|---|
| YAML | Per-app on/off, all profiles |
| UserDefaults | `interceptionEnabled` (master toggle), `normalModeEscapeEnabled`, the 6 on-screen indicator keys |
| Owned by the system — no mirror | Launch at login (`SMAppService.mainApp.status`, [app-shell.md](app-shell.md)), Sparkle automatic checks (persisted by Sparkle) |

- Indicator keys (owner `ModeIndicatorController`): `onScreenModeIndicatorEnabled` (default on), `onScreenModeIndicatorPersistentEnabled` (persistent display, default on — off means flash only)
- `onScreenModeIndicatorStyle`: the `ModeIndicatorPresentationStyle` raw string `badge`/`windowBorder`/`screenBorder`, default `badge`; a missing or unknown value means the default
- `onScreenModeIndicatorNormalColor`, `InsertColor` and `VisualColor`: sRGB `#RRGGBBAA`, 8 uppercase digits. An absent key is the default (= the system accent color), and an unreadable value also folds into absent. Resetting to unset deletes the key
- The indicator settings are display preferences, not per-app behaviour definitions — kept in YAML, the Settings UI would have to write YAML

> **why:** The master toggle is a safety path that the kill switch persists directly on its own thread, so it is not made to depend on file IO. The boundary criteria: [20260809_settings-storage-boundary-and-ui-writes.md](../../decisions/references/20260809_settings-storage-boundary-and-ui-writes.md)

## Invariants and contracts

- The config parser depends on Yams alone. No other format or parser is mixed in, and the Yams dependency does not leave the `VimActionConfig` target
- There is no merging. The bundled defaults are only the seeded initial content and are not layered on at runtime
- The seeding path (`ConfigSeeder.seed()`) never overwrites an existing file. Only two things go through the seeder: bundle seeding and scaffold creation
- The only path that modifies an existing file is the per-app on/off line edit; it does not go through the seeder and instead carries the three safety contracts
- The UI does not re-serialize user files. Comments, key order and formatting are preserved on every path
- Per-app on/off exists only in `config.yaml`. The same value does not live in two places
- A config error does not kill the Vim layer as a whole. It is either per-entry ignoring or keeping the previous valid config
- A "no behaviour" produced by config is always an honest skip (the mapper `nil` path). It never creates a silent unlogged swallow

## Open questions

- The `per_element` field (planned). User documentation comes when its schema is settled, and includes the guidance "for an app that keeps getting demoted, set `strategy: keyboard` explicitly" ([auto-strategy-probe.md](auto-strategy-probe.md))
- Why `keyboard_family` is a separate field rather than a `strategy` value: [keyboard-adapter.md](keyboard-adapter.md)
- There is not yet a global off switch after auto became the default (a global strategy key in `config.yaml`)
- Consumer: [strategy-dispatch.md](strategy-dispatch.md) — per-app on/off and profiles are step 1 of strategy selection
