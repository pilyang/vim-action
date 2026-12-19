# Config is user-owned YAML in ~/.config — seeding, no merging, manual reload

- **Decided**: 2026-08-02

## Decision

- All config is YAML, parsed by Yams alone. The root is `~/.config/vim-action/` (`config.yaml` + `profiles/<bundle-id>.yaml`)
- Bundled defaults (`config.yaml` + the Slack and Notion profiles) are seeded per file, copying only files that do not exist. An existing file is left as it is, without looking at its content
- Reading is a single layer of user files, with no merging. A default is expressed by the absence of a value, and a code constant falls back
- Per-app on/off lives only in the `apps` bundle-id → bool map of `config.yaml`. Profiles have no `enabled`; they are only for overriding the behaviour of special apps
- Reload is the manual 'Reload Config' trigger in the menu bar. On failure, the last valid config is kept and the user is told right where they clicked
- An unknown key or vocabulary item is warned about and ignored for that entry only. A config typo does not kill the whole Vim layer

## Reasons

- The main users are developers who edit and version their config directly as dotfiles. The file is the SSOT and the user is the editor
- With a merging layer, the user can only override defaults, never delete them. The real blocking point was that there was no vocabulary to turn the bundled Slack `open_line: disabled` back on
- With seeding, the file the user opens contains every value in effect. There is no value "turned on somewhere though it isn't in my file"
- With on/off in profiles, every disabled app gets a file and `profiles/` becomes a "graveyard of disabled-app files", and a priority rule between the two places must be defined and tested
- Bundling the Slack and Notion profiles clears Slack's `o` risk (Return=send) and Notion's misreported scroll line count right at install, and gives a real example when writing profiles
- A manual trigger also meets "applied without a restart". File watching needs atomic-save node replacement, debouncing and multiple watches, and has nowhere to show a background failure
- Hand editing routinely brings typos and fields written ahead for the future, so per-entry tolerance and keeping the last valid config are needed
- Accepted cost: later versions cannot update entries **inside** existing files (new profile files do arrive). A profile file the user deleted comes back on the next launch. If it becomes a problem, a "new defaults" notice or a migration is added on top additively

## Rejected alternatives

| Alternative | Why rejected |
|---|---|
| `~/Library/Application Support/VimAction/` (the option first chosen) | The macOS convention, but hidden in Finder and a long path, so unsuited to a file edited directly |
| Honour `$XDG_CONFIG_HOME` | Few users set it on macOS. Open it additively if needed |
| Per-key merging over three layers: bundle → config → profile (the option first chosen) | Defaults cannot be deleted |
| Keep merging + add an `enabled` value to `actions` | Values not in my file apply, and the vocabulary for turning things back on grows |
| Seeding per root directory (copy everything only when absent) | Default profiles added by later versions never reach existing users |
| Per-profile `enabled` | File proliferation and the cost of a two-layer priority rule |
| An `apps: {disabled: [...]}` list | Cannot express per-app values (turning an app the bundle disabled back on with `true`) |
| Bundled defaults are `config.yaml` only | The Slack and Notion risks remain right after install |
| Automatic reload by file watching (the option first chosen) | Infrastructure and edge-case cost; failures cannot be made visible. If manual is proven to be a hassle, add it on top additively while keeping manual |
