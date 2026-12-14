# 배포 타깃은 macOS 14.0 — 코드 무변경 하한, CI 하한 게이트, cask arm64 가드

- **결정일**: 2026-08-12

## 결정

- `MACOSX_DEPLOYMENT_TARGET` 을 26.5 에서 14.0 으로 내린다
- CI 하한 게이트 잡(`app-build-floor`: 14.0 오버라이드 빌드 + pbxproj 값 단언)으로 하한이 조용히 올라가는 것을 막는다
- Homebrew cask 는 `depends_on macos: :sonoma` 와 `depends_on arch: :arm64` 를 함께 둔다

## 근거

- 26.5 는 의도된 하한이 아니라 Xcode 가 프로젝트 생성 때 넣은 당시 SDK 기본값이다. 코드에 `@available`/`if #available` 이 없다
- 오버라이드 프로브 실측: 14.0 은 빌드 성공·경고 0건, 13.0 은 `@Observable`(8개 파일)과 `@Environment(\.openSettings)` 로 실패. 코드 변경 없이 닿는 하한이 14.0 이다
- 26.5 로 빌드하면 `LSMinimumSystemVersion`·`minos` 가 26.5 로 박혀, 그 미만 macOS 에서는 DMG 설치까지 되고 실행만 거부된다
- appcast 의 `sparkle:minimumSystemVersion` 은 `generate_appcast` 가 `LSMinimumSystemVersion` 에서 자동 파생한다(라이브 appcast 로 확인). 따로 맞출 것이 없다
- 릴리스 바이너리는 arm64 전용이다. Sonoma 는 Intel Mac 도 지원하므로 하한만 내리면 Intel 사용자가 brew 설치에 성공하고 실행만 거부된다. 그래서 cask 에 arch 가드를 함께 둔다. 실질 지원 대상은 Apple Silicon + macOS 14+

## 기각한 대안

| 대안 | 기각 이유 |
|---|---|
| 13.0 지원 (`ObservableObject` 전환) | 8개 파일 + `openSettings` 대체로 범위가 크고 수요 근거가 없다 |
| CI 게이트를 구버전 `macos-14` 러너 빌드로 | 그 러너의 Xcode 는 `swift-tools-version: 6.2` 를 파싱하지 못한다 |
| cask `depends_on` 을 min-14 릴리스 전에 변경 | 26.5 산출물을 Sonoma 사용자가 설치해 실행 거부당한다 |
| release.yml 에 `depends_on` 갱신 자동화 | 일회성 변경이라 파이프라인에 넣지 않는다 |
| `Package.swift` 에 `.macOS(.v14)` 선언 | 선언이 없어도 SPM 기본 하한이 더 낮다. 지금 필요 없는 제약이다 |
