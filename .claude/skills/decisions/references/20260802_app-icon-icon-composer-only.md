# The App Icon is an Icon Composer `.icon` alone — the legacy path forces a gray plate

- **Decided**: 2026-08-02

## Decision

- The App Icon is wired as the single `VimAction/AppIcon.icon` package. There is no legacy `AppIcon.appiconset`
- The `.icon` package sits **beside** `Assets.xcassets`, not inside it. Xcode treats `.icon` as an independent input on a par with `.xcassets`
- Vectors put into Icon Composer must be outline fills, not strokes. The same constraint applies when the mark is changed

## Reasons

- Measured: macOS 26 forcibly composites legacy icons (icns, appiconset) inside a light gray plate at about 62% size. The image `NSWorkspace.icon(forFile:)` returns and the System Settings list take this form
- A probe bundle built with a full-bleed PNG for comparison only made the icon area larger; the plate remained. As long as it is the legacy path, there is no escaping it
- After wiring `.icon`, the plate disappeared in the same probe and every size from 16 to 128px rendered correctly
- An open stroke path put in as is is implicitly closed, so Liquid Glass applies to a triangle rather than the letter strokes
- The deployment floor is macOS 14 ([20260812_deployment-target-macos-14.md](20260812_deployment-target-macos-14.md)), so on 14~15 it relies on the flattened fallback Xcode generates automatically from `.icon`. There is no record of a device check
- Verification trap: even after an incremental build, the system returns the old icon from its per-bundle-path icon cache. `xcodebuild clean build` resolves it
- Verification trap: a DerivedData development build shows a blank icon in the System Settings list. Copying it to `/Applications` and re-registering with `lsregister` resolves it

## Rejected alternatives

| Alternative | Why rejected |
|---|---|
| Keep the legacy appiconset (the option first chosen the same day) | The gray plate cannot be avoided. "The masking difference is not visible to the eye" was disproved by the measurement above |
| Replace the appiconset with a full-bleed PNG | The plate remains, and only the macOS recommended margin spec is thrown away |
| `.icon` and appiconset side by side | Both are named `AppIcon` and collide |
