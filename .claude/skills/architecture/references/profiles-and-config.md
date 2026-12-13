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

# 프로파일과 설정

## 흐름

```mermaid
flowchart LR
    B["번들 yaml 3개<br/>(BundledConfig)"] -->|"seed: 없는 파일만"| F["~/.config/vim-action/<br/>config.yaml · profiles/&lt;bundle-id&gt;.yaml"]
    F --> L["VimActionConfig 로더<br/>(Yams)"]
    L -->|"스냅샷 + ConfigWarning/ConfigError"| S["ConfigStore"]
    S -->|"apps: false 항목"| G["FrontmostAppGate<br/>disabledBundleIDs"]
    S -->|"로드 시 1회 변환"| R["ResolvedProfile"]
    R -->|"profileProvider → DispatchContext"| A["어댑터 · 매퍼"]
    M["메뉴바 'Reload Config'"] --> S
    T["메뉴바 'Disable for This App'"] -->|"settingAppEnabled 라인 편집"| F
```

## 컴포넌트

| 항목 | 책임 |
|---|---|
| `VimActionConfig` 타깃 | 스키마 타입·파서·로더·시딩 정책·`settingAppEnabled`. 의존은 `VimEngine` + Yams 뿐이고 Yams 는 이 타깃에만 붙는다 |
| `ConfigStore` (`@MainActor @Observable`) | seam 실구현(`ConfigLoader.FileSystem.live`·`ConfigSeeder.FileSystem.live`), 번들 리소스 읽기, 경고·에러 os.log 의 단일 지점(카테고리 `config`) |
| `ResolvedProfile` | `AppProfile` 을 로드 시 1회 실행용 Sendable 값으로 변환한다. `ConfigKeyStroke`→`KeyStroke` 는 exhaustive, append 상속은 `motionOverride(for:)` 경유로 베이킹한다 |
| 앱 타깃 | 키 표현 → `CGKeyCode` 변환, 리로드 트리거, 번들 리소스, 실제 파일시스템 |

- `VimActionConfig` 는 os.log 도 파일시스템도 모른다. 경고·에러는 값(`ConfigWarning`/`ConfigError`)으로 반환하고, 읽기·쓰기는 주입된 클로저 seam 으로만 한다
- 매퍼는 설정 어휘(`VimActionConfig`)를 모른다. `ResolvedProfile` 만 본다
- `ConfigStore` init 은 IO 를 하지 않는다(XCTest·프리뷰에서도 생성된다). IO 는 `seedAndLoad()`(bootstrap, XCTest 가드 뒤)와 `reload()`(메뉴)뿐이다

> **why:** 설정 계층이 SPM 타깃인 것은 엔진과 같은 `swift test` headless 루프로 실제 `~/.config` 없이 테스트하고, Yams 의존을 타깃 경계 안에 가두기 위해서다. 앱 타깃에 두는 안은 `KeyStroke` 재사용 이점뿐이라 기각했다.

## 파일과 읽기 모델

- 루트는 `~/.config/vim-action/` 이다. `config.yaml` 하나, 앱당 `profiles/<bundle-id>.yaml` 하나가 각각 그 자체로 최종값이다
- 시딩은 파일 단위다. 없는 파일만 복사하고 있으면 내용을 보지 않는다. 동봉 대상은 `config.yaml`(터미널·Vim 확장 에디터류 off 목록)과 Slack·Notion 프로파일이다
- 병합은 없다. 기본값은 값의 부재로 표현되고 코드 폴백(매퍼 키 테이블, scroll 사다리)이 쓰인다. 값의 출처 계층이라는 개념이 없다
- `config.yaml` 이 앱별 on/off 를 단일 소유한다. `profiles/` 는 특수 앱의 동작 재정의 전용이고, 대부분의 앱은 프로파일이 필요 없어야 정상이다
- 수용한 대가: 이후 버전은 기존 파일 안의 항목을 갱신하지 못한다. 새 프로파일 파일은 시딩으로 들어온다
- 지운 프로파일 파일은 다음 실행에 부활한다. 프로파일을 안 쓰려면 내용을 비우거나 `config.yaml` 에서 그 앱을 off 한다

> **why:** 파일이 SSOT 이고 사용자가 편집자다. 병합이면 사용자가 기본값을 지울 수 없고 "내 파일에 없는 값"이 적용된다. 관련 결정: [20260802_config-files-user-owned-yaml.md](../../decisions/references/20260802_config-files-user-owned-yaml.md)

## 스키마 v1

`config.yaml` 은 `apps:` bundle-id → bool 맵 하나다. 맵에 없는 앱은 기본 on 이다(판정은 앱 게이트 몫).

| 프로파일 필드 | 값 | 의미 |
|---|---|---|
| `name` | 문자열 | 표시용 |
| `strategy` | `accessibility` / `keyboard` / `auto` | 미지정이면 `AppProfile.defaultStrategy`(`auto`). auto 는 프로브 판정이다 ([auto-strategy-probe.md](auto-strategy-probe.md)) |
| `keyboard_family` | `key_mapping`(기본) / `force_text` | force_text 는 keyboard 실행의 요소 걸러내기를 우회해 항상 TextArea 시퀀스를 낸다. 명시 전용이고 자동 감지는 절대 고르지 않는다 |
| `scroll` | `half_page_lines` / `full_page_lines`, 1...200 정수 | 명시하면 AX 뷰포트 정확값보다 우선하고 그 extent 는 AX 읽기를 생략한다 |
| `motions` | 모션명 → 키 시퀀스 또는 `disabled` | 모션 단위 재정의. 이동·편집·Visual 에 자동 전파된다 |
| `actions` | `open_line`·`paste`·`undo`·`redo`·`scroll` → 키 시퀀스 또는 `disabled` | 그 액션 자기 키만 교체한다. `scroll` 은 `disabled` 만 받는다 |

```yaml
motions:
  document_end: [cmd-down]
  document_start: disabled   # gg·dgg·vgg 가 전부 정직한 스킵
actions:
  open_line: [shift-return]  # o = 줄 끝 + Shift-Return, O = 줄 시작 + Shift-Return + 위
```

- disable 의 실행 의미는 매퍼 `nil`(미지원 스킵)과 같다. 무로그 삼킴은 생기지 않는다
- 빈 배열 `[]` 은 disable 이 아니라 warn+무시다. 오타 가드이자 "지원 ⟹ 빈 시퀀스 아님" 매퍼 불변식 보호다
- 같은 모션을 이동·편집·Visual 에서 따로 재정의하는 축은 없다. 액션이 바꾸는 것은 자기 키뿐이고 위치 접두는 항상 모션 조회를 탄다
- append 전용 모션(`charRightForAppend`/`lineEndForAppend`)은 어휘에 없고 `char_right`/`line_end` 의 재정의·disable 을 상속한다
- 재정의된 `undo`·`redo`·`paste` 도 비-QWERTY 에서는 보류된다. 레이아웃 가드가 프로파일을 보지 않는다(과보수, 수용)
- 키워드는 전부 소문자 snake_case 다. 토큰은 `[modifier-]key`, modifier 는 `cmd`/`opt`/`ctrl`/`shift`(순서 무관)
- 키 이름 v1 11종: `left` `right` `up` `down` `return` `escape` `tab` `home` `end` `page_up` `page_down`. 문자 키는 v1 에서 제외한다
- YAML 비노출: `chunkStrokes`/`chunkInterval`(실행 중단 래치의 안전장치 — 코드 상수), 마스터 토글·Normal 탈출 옵션(아래 경계)

> **why:** 모션 단위·자기 키 교체·disable 의 매핑 값 통일, 소문자 표기의 근거와 기각한 대안: [20260802_profile-override-model-v1.md](../../decisions/references/20260802_profile-override-model-v1.md). scroll 우선순위는 AX 가 뷰포트를 오보하는 앱(번들 Notion 12/24)의 워크어라운드를 겸한다 ([20260806_scroll-line-count-priority-ladder.md](../../decisions/references/20260806_scroll-line-count-priority-ladder.md))

## 로더 강건성

| 입력 | 처리 |
|---|---|
| 미지 키·모션명·액션명·키 토큰, 비소문자 토큰 | 그 항목만 warn+무시. 전방 호환 — 남은 필드(`per_element`)가 여기로 접힌다 |
| 어휘 밖 `strategy`·`keyboard_family` 값 | 그 항목 `invalidValue` warn+무시. 형제 필드와 파일은 산다 |
| scroll 범위 밖·비정수 | 그 항목 warn+무시 |
| 시퀀스 안 토큰 하나가 깨짐 | 그 항목(모션이든 액션이든) 전체를 버린다. 반쯤 맞는 시퀀스를 만들지 않는다 |
| 파일 통째 파싱 실패 | 그 파일만 부재 취급 + error 반환 |
| 한 매핑 안의 키 중복 | 파일 통째 실패. Yams `compose` 가 관용 옵션 없이 던진다(v1 수용 — 우회하려면 이벤트 단위 파싱을 직접 짜야 한다) |

- 키 중복은 손편집에서 흔한데 그 파일이 통째로 없는 것이 된다. `config.yaml` 이면 off 해 둔 앱이 전부 켜진다. 그래서 앱은 이 error 를 로그에만 남기지 않고 사용자에게 보인다

## 적용과 리로드

- 경고·에러는 로드마다 항상 최신으로 노출한다
- 스냅샷 적용은 에러가 없거나 최초 로드일 때다. 최초는 부분 스냅샷도 적용하고(직전 유효가 없다), 이후 리로드 실패는 직전 유효를 유지한다
- 메뉴에 설정 상태 라인(`configStatusText`)이 상시 있다. NSAlert 는 'Reload Config' 실패 때만 띄운다(`NSApp.activate` 선행). 시작 시 에러는 팝업하지 않는다
- bootstrap 에서 설정 로드가 탭 설치보다 먼저다. 빈 게이트로 탭이 서는 창을 닫는다
- 앱별 off 는 `FrontmostAppGate.disabledBundleIDs` 로 간다(`AppState` 가 로드·리로드 때 푸시). 순수 판정은 `isDisabled(_:disabledBundleIDs:)` 다

> **why:** 최초 로드에 부분 적용이 없으면 `config.yaml` 하나가 깨졌을 때 성한 프로파일까지 전부 무시된다. 로더의 파일 단위 독립성을 앱 적용 계층이 다시 깨지 않는다.

## 디스패치 경로의 소비

- `handleKeyDown` 이 키 입력 시점에 `profileProvider(frontmostBundleID)`(딕셔너리 읽기 — 콜백 경량)로 스냅샷을 떠 `DispatchContext`(family + profile)로 sink 에 싣는다
- 재정의·disable 의 단일 조회 지점은 `MotionKeyMapper.keyStrokes(for:profile:)`(옵셔널 반환)다. 편집·Visual, 명령 접두(paste 위치·o/O·scroll 반복), yank collapse 까지 전파된다
- disabled 는 `nil` 상향 전파로 복합 액션을 통째로 스킵한다. Visual 세션 메커니즘(진입·wise 전환·collapse)은 리터럴 유지다 ([20260802_profile-override-propagation-full-lookup.md](../../decisions/references/20260802_profile-override-propagation-full-lookup.md))
- 어댑터의 `Mapping.disabledByProfile` 이 미지원과 별도로 집계된다(분류는 `.empty` 재조회). `.edit` 의 paste-wise 기억은 게시 확정 뒤에만 남는다
- scroll 줄 수는 `CommandKeyMapper` 가 정한다: 프로파일 명시값 > AX 정확값 > 코드 상수 15/30

## UI 와 파일 쓰기

- Settings 창은 읽기 전용이다. Apps 탭 `Configuration` 섹션이 상태·에러 목록·경고 수·off 앱·프로파일 목록과 config.yaml/폴더 열기만 보여 준다. 실행 중인 앱 목록·앱별 토글은 없다 (탭 구성은 [app-shell.md](app-shell.md))

| 쓰기 경로 | 방식 | 기존 파일 |
|---|---|---|
| 번들 시딩 `ConfigSeeder.seed()` | 없는 파일만 생성 | 절대 덮어쓰지 않는다 |
| 프로파일 scaffold `ConfigStore.prepareProfileFile(for:)` | 같은 `seed` 경로 | 시더가 `.skippedExisting` 으로 지킨다 |
| 앱별 on/off `ConfigStore.setAppEnabled` | `settingAppEnabled(in:bundleID:enabled:)` 라인 편집, `ConfigSeeder.FileSystem.writeFile` seam 만 쓰고 `seed()` 를 거치지 않는다 | 그 줄만 고친다 |

- 라인 편집은 값 토큰 교체 / 한 줄 삽입 / 파일 끝 `apps:` 블록 추가뿐이고, 들여쓰기·후행 주석·후행 개행 유무를 보존한다. 재활성화는 줄 삭제가 아니라 값 교체(`false`→`true`)다
- 안전 계약 ① 에러 상태(마지막 로드에 `ConfigError`)면 스토어가 거부하고, 메뉴 토글은 그 상태에서 `.disabled` 다
- 안전 계약 ② `nil` = 손대지 않음: 최상위 `apps:` 중복, 항목 중복, `apps: {}` flow 형태, `[A-Za-z0-9._-]` 밖의 bundle id, 원본이 이미 파싱 불가
- 안전 계약 ② 반환 직전에 결과를 `GlobalConfigParser` 로 파싱해 "에러 없음 + apps 맵 == 원본 + 이 항목"을 증명한 뒤에만 돌려준다
- 안전 계약 ③ 어느 단계에서 막히든 NSAlert(`NSApp.activate` 선행) + `openConfigFile()` 로 폴백한다
- scaffold 템플릿(`profileScaffoldYAML`)은 전부 주석이라 생성만으로는 동작이 바뀌지 않고, 생성 후 자동 리로드도 없다
- bundle id 가 파일 경로가 되는 유일한 지점이라 scaffold 는 `/`·선행 `.`·빈 문자열을 거부한다

> **why:** UI 는 편집자를 대체하지 않고 가장 잦은 한 줄만 대신 쳐 준다. 재직렬화 금지와 안전 계약 3종의 근거: [20260809_settings-storage-boundary-and-ui-writes.md](../../decisions/references/20260809_settings-storage-boundary-and-ui-writes.md)

## 메뉴바 항목

| 항목 | 동작 |
|---|---|
| 권한 경고 행 | 미허용 시 최상단 ([app-shell.md](app-shell.md)) |
| 설정 상태 라인 | `configStatusText`, 상시 |
| Reload Config | 실패 시에만 NSAlert |
| Open config.yaml | `openConfigFile()` (Settings 버튼과 Finder 폴백 공유) |
| `Frontmost: <bundle-id>` | 비자신 캐시의 대상 앱 |
| Disable for This App | 끄는 쪽이 체크된다. `isOn` 은 `disabledBundleIDs` 파생, 쓰기는 `AppState.setAppEnabled` 커스텀 `Binding` |
| Copy Bundle ID | `Clipboard.write` |
| Open / Create Profile | 파일 유무에 따라 제목이 바뀐다 |

- 'Disable for This App' 쓰기가 성공하면 기존 `reloadConfig()` 가 게이트 푸시까지 잇는다. 쓰기만으로는 반영되지 않는다

> **why:** 대상이 "지금 쓰던 앱"이라 Settings 창을 오가는 왕복 자체가 이 기능이 없애려는 마찰이다. 체크마크가 끄는 쪽인 것은 기본이 on 이고 사용자가 하는 일이 쓰지 않을 앱을 골라 끄는 것이라서다(`apps:` 맵과 같은 방향).

## 비자신 캐시

- 메뉴 대상은 `FrontmostAppGate.lastNonSelfBundleID` 다. 메뉴 조작·`NSApp.activate`·Preferences 창이 VimAction 을 최전면으로 만들어도 대상 앱이 유지된다
- 순수 파생은 `nonSelfTarget(bundleID:processID:selfBundleID:previous:)` 이고 (bundleID, pid) 짝을 함께 갱신한다. nil·자기 자신은 직전 값을 유지한다("지금은 알 수 없다")
- pid 짝(`lastNonSelfProcessID`)은 메뉴의 auto 판정 표시("Strategy:" 줄)가 판정 캐시를 조회할 때 쓴다 ([auto-strategy-probe.md](auto-strategy-probe.md))
- 게이트 판정은 이 캐시를 보지 않는다. 판정은 계속 `frontmostBundleID` 다
- 메뉴바 글리프의 disabled 표시(`minus.square`, 우선순위는 [reentrancy-and-safety.md](reentrancy-and-safety.md) 완화책 ⑤)도 이 캐시를 본다. 그래서 아이콘을 눌러도 표시가 흔들리지 않고 체크마크와 항상 일치한다
- 메뉴와 글리프가 캐시 변화를 그리도록 `FrontmostAppGate` 는 `@Observable` 이다. 핫 패스 읽기는 추적 스코프가 없으면 즉시 반환하는 `access` 뿐이고, 발화는 두 `update` 의 동등성 가드로 실제 전이에만 돈다
- `deinit` 이 만지는 `observerToken` 에는 `@ObservationIgnored` 가 필수다

## UserDefaults ↔ YAML 경계

| 저장소 | 내용 |
|---|---|
| YAML | 앱별 on/off, 프로파일 전부 |
| UserDefaults | `interceptionEnabled`(마스터 토글), `normalModeEscapeEnabled`, 온스크린 인디케이터 6키 |
| 시스템 소유 — 미러 없음 | 로그인 시 자동 시작(`SMAppService.mainApp.status`, [app-shell.md](app-shell.md)), Sparkle 자동 확인(영속은 Sparkle) |

- 인디케이터 키(소유자 `ModeIndicatorController`): `onScreenModeIndicatorEnabled`(기본 on), `onScreenModeIndicatorPersistentEnabled`(상시 표시, 기본 on — off 면 순간 표시만)
- `onScreenModeIndicatorStyle`: `ModeIndicatorPresentationStyle` raw 문자열 `badge`/`windowBorder`/`screenBorder`, 기본 `badge`, 없는 값·모르는 값은 기본
- `onScreenModeIndicatorNormalColor`·`InsertColor`·`VisualColor`: sRGB `#RRGGBBAA` 대문자 8자리. 키 부재가 기본(= 시스템 강조색)이고 못 읽는 값도 부재로 접힌다. 미설정으로 되돌리면 키를 지운다
- 인디케이터 설정은 표시 취향이지 앱별 동작 정의가 아니다 ([20260906_mode-indicator-settings-in-userdefaults.md](../../decisions/references/20260906_mode-indicator-settings-in-userdefaults.md), [20260914_mode-indicator-optin-flash-only-and-window-border.md](../../decisions/references/20260914_mode-indicator-optin-flash-only-and-window-border.md), [20260916_mode-indicator-per-mode-colors.md](../../decisions/references/20260916_mode-indicator-per-mode-colors.md), [20260916_mode-indicator-insert-color.md](../../decisions/references/20260916_mode-indicator-insert-color.md))

> **why:** 마스터 토글은 킬스위치가 전용 스레드에서 직접 영속하는 안전 경로라 파일 IO 에 의존시키지 않는다. 경계 기준: [20260809_settings-storage-boundary-and-ui-writes.md](../../decisions/references/20260809_settings-storage-boundary-and-ui-writes.md)

## 불변식·계약

- 설정 파서는 Yams 단일 의존이다. 다른 포맷·파서를 섞지 않고, Yams 의존은 `VimActionConfig` 타깃 밖으로 나가지 않는다
- 병합은 없다. 번들 기본값은 시딩된 초기 내용일 뿐 런타임에 얹히지 않는다
- 시딩 경로(`ConfigSeeder.seed()`)는 기존 파일을 절대 덮어쓰지 않는다. 시더를 타는 것은 번들 시딩과 scaffold 생성 둘뿐이다
- 있는 파일을 고치는 유일한 경로는 앱별 on/off 라인 편집이고, 시더를 타지 않는 대신 안전 계약 3종을 갖는다
- UI 는 사용자 파일을 재직렬화하지 않는다. 주석·키 순서·서식은 어떤 경로에서도 보존된다
- 앱별 on/off 는 `config.yaml` 에만 존재한다. 같은 값이 두 곳에 살지 않는다
- 설정 오류는 Vim 레이어를 통째로 죽이지 않는다. 항목 단위 무시 또는 직전 유효 설정 유지다
- 설정이 만드는 "동작 없음"은 항상 정직한 스킵(매퍼 `nil` 경로)이다. 무로그 삼킴을 만들지 않는다

## 미결

- `per_element` 필드 (예정). 사용자 문서화는 그 스키마가 확정될 때 하고, "강등이 반복되는 앱은 `strategy: keyboard` 명시" 안내를 포함한다 ([20260813_auto-trusted-runtime-demotion-and-observability.md](../../decisions/references/20260813_auto-trusted-runtime-demotion-and-observability.md))
- `strategy`·`keyboard_family` 의 정식 파싱 근거: [20260813_auto-parsing-in-d2.md](../../decisions/references/20260813_auto-parsing-in-d2.md), [20260813_force-text-keyboard-family-substitution.md](../../decisions/references/20260813_force-text-keyboard-family-substitution.md)
- auto 기본화 이후의 전역 off 수단(`config.yaml` 전역 전략 키)은 아직 없다
- 소비자: [strategy-dispatch.md](strategy-dispatch.md) — 앱별 on/off·프로파일이 전략 선택 1단계다
