# Settings storage boundary — files are YAML, app state is UserDefaults, UI writes are line edits only

- **Decided**: 2026-08-09

## Decision

- Settings the user wants to manage as files (per-app on/off, profiles) are YAML
- State the app writes itself and Settings toggles (the master toggle, the Normal escape option, etc.) are UserDefaults
- System-owned state (the login item's `SMAppService` status, Sparkle automatic checks) is mirrored on neither side
- The UI does not re-serialize the user's YAML. The only writes allowed are line edits (replace a value token / insert one line / append a block at the end of the file)
- The only write entry point is the menu bar's 'Disable for This App'. The Settings window goes no further than showing and opening the file
- Line edits come as a set with three safety contracts. If any one is missing, there is no ground for allowing the write
  - Do not write in the error state (running on the last valid config)
  - When ambiguous, `nil` = do not touch. Just before returning, parse the result and prove "apps map == original + this entry"
  - Wherever it gets blocked, fall back to a notification + opening `config.yaml`. A click never becomes a silent no-op
- Re-enabling is a value replacement (`false` → `true`), not a line deletion

## Reasons

- The master toggle is a safety path that the kill switch's dedicated thread persists directly. It stays on the simplest storage, untangled from file IO and serialization
- If Settings toggles were YAML, the UI would have to write YAML and the write surface would widen
- Users change system-owned state in System Settings without notice, so a mirror is bound to drift
- Yams cannot preserve comments, key order or formatting. Re-serialization destroys the files of users who edit them by hand
- Why line edits were needed: "turn off Vim in this app" was a 7-step round trip, menu bar → Settings window → editor → menu bar
- The most serious failure: if an edit creates a duplicate key, Yams `compose` throws, the whole `config.yaml` becomes invalid, and every app that was turned off is turned on
- The self-verification blocks before the file is touched, and it is tested headlessly and deterministically inside `VimActionConfig`

## Rejected alternatives

| Alternative | Why rejected |
|---|---|
| All user-intent settings in YAML (the escape option included) | Widens the UI write surface |
| The UI never writes YAML (the first choice) | The main flow is a 7-step round trip. The feared failure (destroyed comments) does not happen with line edits |
| Re-serializing writes | Destroys comments, order and formatting |
| App-level rollback (write → reload → rewrite the original on error) | It reverts after the write has already happened, and the rollback write itself can fail |
| Re-enabling by deleting the line | The trailing comment on that line is lost |
| Reusing `ConfigSeeder.seed` | It is the "never modify an existing file" path, the opposite purpose. Only the write seam is shared |
| Precisely judging YAML quoting rules | Blocked with a `[A-Za-z0-9._-]` whitelist instead. Every real bundle id passes, and ambiguous ones get `nil` |

Reopen when: before widening line edits to profile entries, first check whether the safety contracts can hold. `apps:` closes on a single bool line, but sequence values do not.
