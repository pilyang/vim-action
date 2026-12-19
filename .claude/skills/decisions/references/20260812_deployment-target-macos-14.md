# The deployment target is macOS 14.0 — the floor that needs no code change, a CI floor gate, an arm64 guard in the cask

- **Decided**: 2026-08-12

## Decision

- Lower `MACOSX_DEPLOYMENT_TARGET` from 26.5 to 14.0
- A CI floor gate job (`app-build-floor`: a build with the 14.0 override + an assertion on the pbxproj value) keeps the floor from rising silently
- The Homebrew cask carries both `depends_on macos: :sonoma` and `depends_on arch: :arm64`

## Reasons

- 26.5 was not an intended floor but the SDK default that Xcode put in when the project was created. The code has no `@available`/`if #available`
- Override probe measured: 14.0 builds with 0 warnings; 13.0 fails on `@Observable` (8 files) and `@Environment(\.openSettings)`. The floor reachable without code changes is 14.0
- Building with 26.5 bakes 26.5 into `LSMinimumSystemVersion` and `minos`, so on older macOS the DMG installs and only launching is refused
- The appcast's `sparkle:minimumSystemVersion` is derived automatically by `generate_appcast` from `LSMinimumSystemVersion` (confirmed with the live appcast). There is nothing to align separately
- Release binaries are arm64 only. Sonoma also supports Intel Macs, so lowering only the floor would let Intel users install through brew successfully and then be refused at launch. Hence the arch guard in the cask as well. The effective support target is Apple Silicon + macOS 14+

## Rejected alternatives

| Alternative | Why rejected |
|---|---|
| Supporting 13.0 (switching to `ObservableObject`) | 8 files + an `openSettings` replacement is a large scope, with no evidence of demand |
| The CI gate as a build on the older `macos-14` runner | That runner's Xcode cannot parse `swift-tools-version: 6.2` |
| Changing the cask's `depends_on` before the min-14 release | Sonoma users would install the 26.5 build and be refused at launch |
| Automating the `depends_on` update in release.yml | It is a one-time change, so it is not put in the pipeline |
| Declaring `.macOS(.v14)` in `Package.swift` | Without the declaration the SPM default floor is lower anyway. A constraint not needed now |
