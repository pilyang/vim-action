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

# 앱 셸

`LSUIElement` 메뉴바 백그라운드 앱이다. SwiftUI `MenuBarExtra` + `Settings` 씬이고, 평소에는 Dock 아이콘·앱 메뉴가 없다. 메뉴바 글리프 우선순위는 [reentrancy-and-safety.md](reentrancy-and-safety.md), 설정 관련 메뉴 항목은 [profiles-and-config.md](profiles-and-config.md) 가 다룬다.

> **why:** 백그라운드 유틸리티라 "필요할 때만 보인다"가 원칙이다. Dock 아이콘은 설정 창과 수명을 같이하고, 권한 요청은 AX 하나로 최소화하고, 시스템이 소유한 상태는 미러 없이 재조회한다.

## 설정 창 열림·닫힘과 Dock 아이콘

```mermaid
flowchart LR
    O["설정 창 열림"] --> A["SettingsView.onAppear<br/>(TabView 루트)"]
    O --> W["SettingsWindowReader<br/>viewDidMoveToWindow"]
    A --> D["AppState.settingsWindowDidAppear()"]
    D --> P["DockIconController: .regular + NSApp.activate"]
    D --> L["LaunchAtLoginController.refresh()"]
    D --> F["온보딩 플래그 내림"]
    W -->|"settingsWindowDidConnect(_:)"| K["기준 창 (weak)"]
    C["NSWindow.willCloseNotification"] -->|"닫히는 창 === 기준 창"| Q["DockIconController: .accessory"]
```

| 신호 | 수단 | 이유 |
|---|---|---|
| 승격 | `SettingsView.onAppear` | `.accessory` 앱이라 창이 key 가 되지 않아 `didBecomeKey` 가 오지 않는다. 재오픈마다 오는 유일한 공개 신호다 |
| 기준 창 캡처 | `SettingsWindowReader`(`NSViewRepresentable`, `TabView` 루트 `.background`)가 자기 `NSWindow` 를 직접 전달 | 뷰가 그 창 안에 있으므로 정의상 설정 창이다. 술어·열거·타이밍 추정이 없다 |
| 강등 | `willCloseNotification` 이되 닫히는 창이 넘겨받은 그 창일 때만 | Sparkle 이 titled 일반 `NSWindow` 를 띄우므로 술어 판정은 오탐한다 |

- `.regular` 는 Dock 아이콘과 상단 앱 메뉴를 한 세트로 노출한다. 아이콘만 켜는 API 는 없다(수용 — ⌘W·⌘Q 가 정상 동작하는 이득도 있다)
- 승격에만 `NSApp.activate` 가 따라온다. 안 그러면 창이 다른 앱 뒤에 깔린 채 아이콘만 생긴다. 강등에는 붙이지 않는다
- 창을 못 넘겨받았으면 강등하지 않는다. 아이콘이 남는 쪽이 fail-safe 다
- `settingsWindowDidAppear()` 는 Dock 훅·온보딩 마무리·로그인 항목 재조회를 겸하므로 멱등이다
- 열림 훅과 reader 는 `TabView` 루트에 붙는다. 탭 하나 안에 두면 다른 탭이 기본으로 열릴 때 훅이 뜨지 않는다
- XCTest·프리뷰에서는 `DockIconController.forCurrentEnvironment()` 가 불활성 변형을 만든다(라이브 창 알림 비구독, 정책 무변경)

## 설정 창 — `TabView` 4탭, 460×560 고정

| 탭 | 내용 |
|---|---|
| General | 권한 상태 + Behavior(로그인 시 자동 시작·Normal 탈출) + Updates 토글 + 접힌 `DisclosureGroup` "Diagnostics" |
| Indicator (`text.cursor`) | 온스크린 모드 인디케이터 섹션 + "Colors" 섹션. 값·영속·화면 반영은 `ModeIndicatorController` 소유이고 뷰는 바인딩만 ([mode-indicator-overlay.md](mode-indicator-overlay.md)) |
| Apps | 설정 파일 상태 ([profiles-and-config.md](profiles-and-config.md)) |
| About | 버전 + 업데이트 확인 + 링크 |

- 탭 순서는 General 이 먼저지만 기본 선택은 Apps 다. 런치 온보딩으로 열리는 첫 창만 General 이다
- 권한 섹션은 미허용이면 General 최상단, 허용되면 Behavior·Updates 뒤에 한 줄로 자리를 옮긴다
- Indicator 첫 섹션: 인디케이터 토글, 그 아래 "Show" Picker(전환 시만 / Normal·Visual 동안도 — 토글 off 면 `.disabled`)
- Indicator 첫 섹션: "Indicator style" Picker(배지 / 창 테두리 / 화면 테두리 — 토글 off 거나 상시 표시가 없으면 `.disabled`)
- "Colors": Normal·Insert·Visual `ColorPicker`(그 순서, `supportsOpacity: true`)와 "Reset to system accent"(셋 다 지움, 셋 다 미설정이면 `.disabled`). 섹션 통째로 토글에 `.disabled`
- 미설정 색은 그 시점 강조색의 sRGB 해석을 보여 준다. 실효 색과 같은 값은 컨트롤러에 대입하지 않아, 패널을 열기만 해서는 강조색이 스냅샷으로 굳지 않는다
- 높이를 명시하지 않으면 greedy 한 grouped `Form` 때문에 창이 임의 높이로 굳는다. 넘치는 내용은 그룹 Form 자체가 스크롤한다

> **why:** 재방문 이유가 거의 항상 설정 파일 상태 확인이라 기본 탭이 Apps 다. 권한을 독립 탭으로 두지 않는 것은 부여 후엔 한 줄뿐이고, 부여 전 발견성은 탭이 아니라 아래 push 가 풀기 때문이다.

## 로그인 시 자동 시작 — `SMAppService.mainApp`

- `LaunchAtLoginController`(`@MainActor @Observable`), seam 3종 `currentStatus` / `register` / `unregister`
- opt-in 이고 묵시적 등록 경로가 없다(General > Behavior 토글, 기본 off)
- 상태 SSOT 는 `SMAppService.mainApp.status` 하나이고 UserDefaults 미러를 두지 않는다. `.enabled` 만 on 이다
- 토글 쓰기의 결과도 요청값이 아니라 재조회한 status 가 정한다. 실패하면 토글 원위치 + 인라인 사유 + 로그다
- 재조회 지점은 `settingsWindowDidAppear()`(창 열림마다)다

> **why:** 사용자가 시스템 설정에서 통지 없이 끌 수 있어 미러는 반드시 어긋난다. 경계 기준은 [20260809_settings-storage-boundary-and-ui-writes.md](../../decisions/references/20260809_settings-storage-boundary-and-ui-writes.md)

## 자동 업데이트 — Sparkle 2.x

- 앱 타깃의 첫 원격 SPM 의존이고 2.9.5 로 고정한다
- `SPUStandardUpdaterController` 는 `AppState` 가 소유하되 생성만 하고(`startingUpdater: false`), 시동은 `bootstrap()` 의 XCTest 가드 뒤에서만 한다. 테스트·프리뷰는 appcast 를 조회하지 않는다
- 피드·공개키는 부분 Info.plist(`VimAction/Info.plist`, `GENERATE_INFOPLIST_FILE` 과 병합)가 소유한다. `SUFeedURL` 은 GitHub Releases 고정 URL, `SUPublicEDKey` 는 EdDSA 공개키다
- EdDSA 개인키는 로그인 키체인과 GH Secrets 에만 있다. 레포에 커밋하지 않는다
- UI: 공용 확인 버튼(메뉴바 + About 탭, `canCheckForUpdates` KVO 를 Combine 으로 구독)과 General 탭 자동 확인 토글(값 영속은 Sparkle 소유). 확인 이후 플로우는 전부 Sparkle 표준 UI 다
- 자동 확인 기본값은 Sparkle 표준 동의 프롬프트에 맡긴다

> **why:** 직접 배포라 스토어 업데이트 채널이 없고, Sparkle 은 정적 appcast 하나로 서버가 필요 없으며, 샌드박스 해제 상태라 XPC 구성도 필요 없다. 자체 구현(다운로드·검증·교체의 재발명)과 brew 업그레이드 의존(DMG 설치자가 채널을 잃는다)은 기각했다.

업데이트 다이얼로그의 변경사항:

- appcast 아이템에 인라인된 `<description sparkle:format="markdown">` 이고, 원문은 릴리스 태그의 annotated tag 본문이다
- 릴리스 워크플로가 빌드 전에 본문을 뽑아 DMG 와 같은 basename 의 `.md` 로 두면 `generate_appcast --embed-release-notes` 가 임베드한다. 링크 방식은 URL 이 `SUFeedURL` 기준으로 만들어져 깨진다
- "You're up to date" 알림의 Version History 버튼은 `--full-release-notes-url` 이 심는 `sparkle:fullReleaseNotesLink`(GitHub Releases 목록)다
- appcast 는 릴리스마다 아이템 1개라 여러 버전을 건너뛴 사용자는 최신 버전 노트만 본다. 노트 작성 규칙은 `CLAUDE.md` 가 소유한다

## 권한과 온보딩

- 권한은 빌드 엔타이틀먼트가 아니라 런타임 TCC 다. App Sandbox 는 해제(Developer ID 직접 배포)다 — CGEventTap·AX 가 샌드박스에서 불가하다
- 온보딩은 Accessibility 만 요청한다. General 탭 권한 섹션 + 1초 폴링이 부여를 감지해 재시작 없이 탭을 설치한다. Input Monitoring 은 필요가 입증될 때만 추가한다
- 미허용 발견성은 push 2종이다: 런치 시 1회 설정 창 자동 오픈(General 탭) + 미허용인 동안 메뉴 최상단 경고 행(`Grant Permission…` / `Open System Settings`)
- 자동 오픈은 `@Environment(\.openSettings)` 를 `MenuBarExtra` 의 `label:` 뷰(`MenuBarLabel`)에서 부른다. 메뉴 콘텐츠는 열기 전엔 생성되지 않지만 라벨은 런치 때 렌더된다
- `NSApp.sendAction(Selector(("showSettingsWindow:")))` 는 macOS 14 부터 무동작이다
- 1회성은 `UserDefaults` 의 `didShowOnboarding` 키 **존재**로 판정한다(`shouldPresentOnboarding`). 값으로 보면 미설정 키가 `false` 와 구분되지 않는다
- 플래그는 지시 자리가 아니라 창이 뜬 자리에서 내려간다. 그 사이에 `SettingsView.init` 이 읽어 General 탭으로 열지 정하고, 오픈이 조용히 실패하면 다음 실행에 다시 시도한다

> **why:** TCC 요구는 탭 종류로 갈린다 — active tap 은 Accessibility, listen-only 는 Input Monitoring 이다. 제품이 키를 삼키고 대체해야 하므로 active tap 이고, 그래서 AX 하나면 충분하다.

> **why:** `AXIsProcessTrustedWithOptions` 프롬프트는 TCC 상태당 1회만 뜬다. 그래서 경고 행에 `Grant Permission…` 만 두면 두 번째 클릭이 조용한 무동작이 되고, 항상 열리는 `Open System Settings` 딥링크를 나란히 둔다.

## 불변식·계약

- Dock 아이콘 강등은 넘겨받은 창의 동일성으로만 판정한다. 술어·열거 판정은 금지이고, 실패 방향은 아이콘이 남는 쪽이다
- 시스템이 소유하는 상태(로그인 항목 status, Sparkle 자동 확인)는 앱이 미러를 두지 않는다 ([profiles-and-config.md](profiles-and-config.md) UserDefaults ↔ YAML 경계)
- `AppState` init 은 IO 를 하지 않는다. 시동·IO 는 `bootstrap()` 의 XCTest 가드 뒤다
- 설정 창 열림 훅은 `TabView` 루트에 있고 멱등이다

## 관련

- 시스템 내 위치: [system-overview.md](system-overview.md)
