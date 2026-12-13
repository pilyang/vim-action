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

## 현재 구조

설정은 전부 YAML이며 **Yams**로 파싱한다. 순수 설정 계층(스키마 타입·파서·로더·시딩 정책)은 `Packages/VimActionCore`의 **`VimActionConfig` 타깃**이다 — 의존은 `VimEngine` + Yams뿐이고 **Yams는 이 타깃에만** 붙는다. 앱 타깃은 파싱 결과 스냅샷을 소비하며, 설정 키 표현→`CGKeyCode` 변환·리로드 트리거·번들 리소스 읽기·파일시스템 접근은 앱 몫이다(주입 seam).

디스크 루트는 **`~/.config/vim-action/`** — 개발자가 dotfiles로 관리·직접 편집하는 대상이라 `~/Library/Application Support`가 아니다. 리로드는 **메뉴바 'Reload Config' 수동 트리거**다 — 파일 감시(자동 감지)는 없다. 재시작 없는 반영은 유지되고, 리로드 실패는 사용자가 방금 클릭한 자리에서 가시화한다.

**번들 기본값은 계층이 아니라 초기값이다.** 앱은 실행 시 번들 리소스를 `~/.config/vim-action/`에 **파일 단위로 시딩**한다 — 없는 파일만 복사하고, **이미 있으면 내용을 보지 않고 그대로 둔다**. 동봉 대상은 config.yaml(주력 앱 + VS Code류 off 목록)과 기본 프로파일(Slack·Notion)이며, 후자는 설치 즉시 위험 해소 + 사용자가 프로파일을 작성할 때의 실물 예시(문서 역할)를 겸한다.

따라서 **읽기는 사용자 파일 1계층이고 병합이 없다**:

- `~/.config/vim-action/config.yaml` — 파싱 결과가 곧 최종값.
- `~/.config/vim-action/profiles/<bundle-id>.yaml` — 앱 하나당 파일 하나, 그것이 곧 최종값.
- "기본값"은 값의 **부재**로 표현된다 — 파일·항목이 없으면 코드 폴백(매퍼 키 테이블, scroll은 AX 뷰포트 → 상수 15/30 사다리)이 그대로 쓰인다. 값의 출처 계층이라는 개념은 없다. **scroll 값만은 M5부터 의미가 하나 늘었다**: 명시하면 AX 뷰포트 정확값보다 우선하며 그 extent는 AX 읽기 자체가 생략된다 — AX가 뷰포트를 오보하는 앱(번들 Notion 프로파일 12/24가 실사례)의 명시적 워크어라운드를 겸한다 ([20260806_scroll-line-count-priority-ladder.md](../../decisions/references/20260806_scroll-line-count-priority-ladder.md)).

수용한 대가: 이후 버전이 **기존 파일 안의 항목을 갱신하지 못한다**(새로 추가되는 프로파일 *파일*은 시딩으로 들어온다). 사용자가 지운 프로파일 파일은 다음 실행에 부활하므로, 프로파일을 안 쓰려면 파일 삭제가 아니라 내용을 비우거나 `config.yaml`에서 그 앱을 off한다.

역할 분담:

- **`config.yaml`이 앱별 on/off를 단일 소유한다.** 프로파일에는 `enabled` 필드가 없다.
- **`profiles/`는 특수 앱의 동작 고도화 전용** — 대부분의 앱은 프로파일 파일이 필요 없어야 정상이다.

## 스키마 v1 (M4에서 전부 파싱·실행 배선까지 구현)

**config.yaml**:

```yaml
apps:                              # bundle-id → bool 맵 (목록이 아니라 맵 —
  com.mitchellh.ghostty: false     # 앱별로 on·off를 같은 자리에서 지정한다)
  com.exafunction.windsurf: true   # 여기 없는 앱은 없는 것 — 기본값 판단은 앱 게이트 몫
```

**profiles/\<bundle-id\>.yaml** — 필드 여섯(`name`·`strategy`·`keyboard_family`·`scroll`·`motions`·`actions`), `enabled` 없음:

```yaml
name: Notion                      # 선택 — 표시용
strategy: accessibility           # 선택 — accessibility|keyboard|auto. auto = 프로브 판정
                                  #   (auto-strategy-probe.md).
                                  #   미지정 = 번들 기본 auto(defaultStrategy 단일 상수 —
                                  #   2026-08-14 도그푸딩 게이트 통과 후 전환 완료)
keyboard_family: force_text       # 선택 — key_mapping(기본)|force_text. keyboard 실행의
                                  #   요소 걸러내기를 우회(항상 TextArea 시퀀스) — 명시 전용,
                                  #   자동 감지는 절대 선택하지 않는다
scroll:
  half_page_lines: 20             # 기본 15 — 앱 뷰포트에 맞춘 근사값 재정의 (유효 1...200)
  full_page_lines: 40             # 기본 30 (유효 1...200)
motions:                          # 모션 단위: 시퀀스 재정의 또는 disabled
  document_end: [cmd-down]
  document_start: disabled        # 이 모션을 쓰는 어휘 전부(gg·dgg·vgg)가 정직한 스킵
actions:                          # 명령 계열: 그 액션 자신의 키 교체 또는 disabled
  open_line: [shift-return]       #   o/O의 줄바꿈 키만 교체 — Return=전송 앱 (Slack류)
```

**disable은 별도 목록이 아니라 매핑 값 `disabled`다**: "그 앱에서 이 항목은 아무 동작도 하지 않는다"를 재정의와 같은 자리·같은 강건성 규칙으로 표현한다. 실행 의미는 매퍼 `nil`(미지원 스킵)과 동일 — 무로그 삼킴은 생기지 않는다. **빈 배열 `[]`은 disable이 아니라 warn+무시**(오타 가드, "지원 ⟹ 빈 시퀀스 아님" 매퍼 불변식 보호). `actions` v1 어휘는 `VimAction` 케이스 파생 5종 — `open_line`·`paste`·`undo`·`redo`·`scroll`.

**액션 시퀀스는 그 액션 자신의 키만 교체한다** — 위치를 잡는 모션 접두는 계속 `motions`가 소유한다. `open_line: [shift-return]`이면 `o = 줄 끝 + Shift-Return`, `O = 줄 시작 + Shift-Return + 위`가 되어 둘의 구성이 보존된다(전체 시퀀스 교체였다면 `open_line` 하나가 o·O를 함께 덮으므로 `O`가 `o`로 붕괴한다). 대상은 자기 키를 가진 넷(`open_line`=Return, `paste`=Cmd-V, `undo`=Cmd-Z, `redo`=Shift-Cmd-Z)이고, **`scroll`은 `disabled`만 받는다** — 게시 스트로크가 곧 `line_down`/`line_up` 모션이라 재정의는 모션 쪽 몫이며 시퀀스 값은 warn+무시다. 재정의된 `undo`·`redo`·`paste`도 비-QWERTY에서는 여전히 보류된다(레이아웃 가드가 프로파일을 보지 않는 과보수 — 수용).

**모션 재정의·disable은 모션 단위이며 자동 전파된다**: 편집(Shift+모션 선택)·Visual(`selectionStrokes`)이 모션 매핑을 재사용하는 구조라, 재정의 조회를 `MotionKeyMapper` 조회의 단일 지점에 얹으면 `G`를 고칠 때(또는 끌 때) `dG`·`vG`가 함께 따라온다. 같은 모션을 이동·편집·Visual에서 **따로** 재정의하는 축은 없다(액션이 재정의하는 것은 위 문단의 자기 키뿐이고, 위치 접두는 항상 이 단일 지점을 탄다). **append 전용 모션(`charRightForAppend`/`lineEndForAppend` — a/A)은 어휘에 노출하지 않는다** — `char_right`/`line_end` 재정의·disable을 자동으로 상속한다(사용자 관점에서 `$`와 `A`의 줄 끝은 같은 개념).

**키워드 표기**: 전부 소문자 snake_case. 키 스트로크 토큰은 `[modifier-]key` — modifier는 `cmd`/`opt`/`ctrl`/`shift`(순서 무관), 키 이름 v1 11종: `left` `right` `up` `down` `return` `escape` `tab` `home` `end` `page_up` `page_down`. 문자 키(`cmd-z` 류)는 레이아웃 의존이라 v1 제외. 비소문자 토큰(`Cmd-Down`)은 미지 키워드와 같은 warn+무시(대소문자 관용 없음).

**로더 강건성 규칙**: 미지 키·미지 모션명·미지 액션명·미지 키 토큰은 해당 항목만 warn+무시(전방 호환 — `per_element` 등 남은 M5 필드가 여기로 접힌다), 어휘 밖 `strategy`·`keyboard_family` 값은 항목 `invalidValue` warn+무시(형제 필드와 파일이 생존한다), scroll 값은 1...200 정수만 유효(벗어나면 항목 warn+무시), 파일 통째 파싱 실패는 그 파일만 부재 취급 + error 반환(리로드에선 직전 유효 설정 유지 + 사용자 가시 에러). 시퀀스 안의 토큰 하나가 깨지면 그 항목(모션이든 액션이든) 전체를 버린다 — 반쯤 맞는 시퀀스를 만들지 않는다.

**한 매핑 안의 키 중복은 항목 단위로 접히지 않고 파일 통째 실패다** — Yams `compose`가 관용 옵션 없이 던지기 때문이고, 우회하려면 이벤트 단위 파싱을 직접 짜야 해서 v1에서는 수용한다. 손편집에서 흔한 실수인데 그 파일이 통째로 없는 것이 되므로(예: `config.yaml`이 날아가면 off로 지정한 앱들이 전부 켜진 상태가 된다), **앱은 이 error를 로그에만 남기지 말고 사용자에게 보이게 해야 한다**.

`VimActionConfig`는 os.log도 파일시스템도 모른다: **경고·에러는 로그가 아니라 값으로 반환**하고(`ConfigWarning`/`ConfigError`), 읽기·쓰기는 주입된 클로저 seam으로만 한다. 로깅과 실제 IO는 앱 몫이다.

**YAML 비노출**: `chunkStrokes`/`chunkInterval`(실행 중단 래치의 안전장치 파라미터 — 튜닝은 코드 상수로), 마스터 토글·Normal 탈출 옵션(아래 경계).

## 앱측 소비 구조 (M4 세션 B 배선)

- **`ConfigStore`**(`@MainActor @Observable`, 앱 타깃)가 설정의 앱측 소유자다: seam 실구현(`ConfigLoader.FileSystem.live`/`ConfigSeeder.FileSystem.live` — `ConfigFileSystem.swift`), 번들 리소스 읽기(`BundledConfig` — `VimAction/BundledConfig/`의 yaml 3개), **경고·에러 os.log의 단일 지점**(`Logger` 카테고리 `config`). init은 IO를 하지 않는다(XCTest·프리뷰에서 AppState가 생성됨) — IO는 `seedAndLoad()`(bootstrap, XCTest 가드 뒤)와 `reload()`(메뉴)뿐.
- **적용 의미론**: 경고·에러는 로드마다 항상 최신 노출, 스냅샷 적용은 에러 없음 또는 **최초 로드**일 때(최초는 부분 스냅샷도 적용 — 직전 유효가 없다). 리로드 실패는 직전 유효 유지. ([결정](../../decisions/references/20260802_config-error-visibility-and-apply-semantics.md))
- **`ResolvedProfile`**: `AppProfile`을 **로드 시 1회** 실행용으로 변환한 Sendable 값 — `ConfigKeyStroke`→`KeyStroke`(exhaustive 변환), append 상속은 `motionOverride(for:)` 경유로 베이킹. 매퍼는 설정 어휘(`VimActionConfig`)를 모른다.
- **디스패치 경로**: `handleKeyDown`이 키 입력 시점에 `profileProvider(frontmostBundleID)`(딕셔너리 읽기 — 콜백 경량)로 스냅샷을 떠 **`DispatchContext`**(family+profile)로 sink에 싣는다. 어댑터 `execute(_:family:profile:isCurrent:)`가 소비.
- **재정의·disable 전파**: 단일 조회 지점은 `MotionKeyMapper.keyStrokes(for:profile:)`(옵셔널 반환) — 편집·Visual은 물론 **명령 접두(paste 위치·o/O·scroll 반복)와 yank collapse까지** 전파되고, disabled는 nil 상향 전파로 복합 액션 통째 스킵. 어댑터 `Mapping.disabledByProfile`이 미지원과 별도 집계(분류는 `.empty` 재조회). `.edit`의 paste-wise 기억은 **게시 확정 뒤에만** 남는다. Visual 세션 메커니즘(진입·wise 전환·collapse)은 리터럴 유지. ([결정](../../decisions/references/20260802_profile-override-propagation-full-lookup.md))
- **앱별 on/off** → `FrontmostAppGate`의 인스턴스 `disabledBundleIDs`(config `apps` 맵의 false 항목, `AppState`가 로드·리로드 때 푸시). 순수 판정은 `isDisabled(_:disabledBundleIDs:)`. **bootstrap에서 설정 로드가 탭 설치보다 먼저다** — 빈 게이트로 탭이 서는 창을 닫는다.
- `scroll` 재정의 → `CommandKeyMapper.lineCount(for:profile:)` — 기본 15/30은 코드 상수 유지.
- **Settings 창은 읽기 전용**: 설정 파일 상태는 **Apps 탭**(창의 기본 탭)의 `Configuration` 섹션이 전부 보여준다 — 상태·에러 목록·경고 수·off 앱·프로파일 목록 + config.yaml/폴더 열기 버튼. 표시와 파일 열기만 하고, **실행 중인 앱 목록이나 앱별 토글은 두지 않는다**(그 플로우는 메뉴바 토글이 덮는다). 탭 구성은 [app-shell.md](app-shell.md).
- **UI가 파일을 쓰는 경로는 메뉴바 토글 하나뿐이다**(`ConfigStore.setAppEnabled`). **재직렬화는 여전히 금지**(Yams dump가 주석·서식을 파괴한다)이고, 허용된 것은 **라인 단위 편집**뿐이다 — 순수 함수 `settingAppEnabled(in:bundleID:enabled:)`(`AppEnableEditor.swift`)가 값 토큰 교체 / 한 줄 삽입 / 파일 끝 `apps:` 블록 추가만 하고, 들여쓰기·후행 주석·후행 개행 유무를 보존한다. 안전 계약 3종이 이 경로의 전제다 ([결정](../../decisions/references/20260809_config-yaml-line-edit-writes.md)):
  - **에러 상태에서는 쓰지 않는다** — 마지막 로드에 `ConfigError`가 있으면(직전 유효 설정으로 도는 중) 스토어가 거부하고, 메뉴 토글은 그 상태에서 `.disabled`다.
  - **애매하면 `nil` = 손대지 않음** — 최상위 `apps:` 중복, 항목 중복, `apps: {}` flow 형태, 인용이 필요한 bundle id(`[A-Za-z0-9._-]` 화이트리스트), 원본이 이미 파싱 불가. **그리고 반환 직전에 결과를 `GlobalConfigParser`로 파싱해 "에러 없음 + apps 맵 == 원본 + 이 항목"을 증명한 뒤에만 돌려준다** — 중복 키가 생기면 config.yaml이 통째로 무효가 되어 off 해둔 앱이 전부 켜지기 때문이다.
  - **실패는 파일 열기로 폴백** — 어느 단계에서 막히든 NSAlert(`NSApp.activate` 선행) + `openConfigFile()`. 토글 클릭이 조용한 무동작이 되지 않는다.
  - 재활성화는 줄 삭제가 아니라 **값 교체**(`false`→`true`)다 — 그 줄의 후행 주석이 살아남는다. 쓰기는 `ConfigSeeder.FileSystem.writeFile` seam만 쓰고 **`seeder.seed()`는 거치지 않는다**(그건 "기존 파일 절대 무수정" 경로라 목적이 정반대).
- 메뉴바 메뉴: **미허용 시 최상단 권한 경고 행**([app-shell.md](app-shell.md)) + **설정 상태 라인 상시**(`configStatusText`) + **'Reload Config'**(실패 시에만 NSAlert — `NSApp.activate` 선행, 시작 시 에러는 팝업 없음) + **'Open config.yaml'** + **최전면 앱 항목 3종** — `Frontmost: <bundle-id>` 표시 줄 + **'Disable for This App' 토글** + 'Copy Bundle ID'(`Clipboard.write`) + 'Open/Create Profile'(파일 유무에 따라 제목이 바뀐다).
  - 토글은 **끄는 쪽이 체크된다** — 기본이 on이고 사용자가 하는 일은 쓰지 않을 앱을 골라 끄는 것이라, 체크마크가 "내가 손대 둔 앱"을 뜻해야 읽힌다(`apps:` 맵과 같은 방향). `isOn`은 `disabledBundleIDs` 파생 + `AppState.setAppEnabled` 커스텀 `Binding`이고, 성공하면 기존 `reloadConfig()`가 게이트 푸시까지 잇는다 — 쓰기만으로는 반영되지 않는다.
  - **대상은 `FrontmostAppGate.lastNonSelfBundleID`(비자신 캐시)다** — 메뉴 조작·`NSApp.activate`·Preferences 창이 VimAction 자신을 최전면으로 만들어도 대상 앱이 유지된다. 순수 파생은 `nonSelfTarget(bundleID:processID:selfBundleID:previous:)`이고 **(bundleID, pid) 짝을 함께 갱신**하며, nil·자기 자신은 직전 값을 유지한다("대상 없음"이 아니라 "지금은 알 수 없다"). pid 짝(`lastNonSelfProcessID`)은 메뉴바의 auto 판정 표시가 소비한다([auto-strategy-probe.md](auto-strategy-probe.md), [20260814_menu-verdict-pid-from-gate-non-self-pair.md](../../decisions/references/20260814_menu-verdict-pid-from-gate-non-self-pair.md)). **게이트 판정은 이 캐시를 보지 않는다** — 판정은 계속 `frontmostBundleID`다.
  - **메뉴바 글리프의 disabled 표시도 같은 캐시를 본다** — `minus.square` 인디케이터(우선순위와 근거는 [reentrancy-and-safety.md](reentrancy-and-safety.md) 완화책 ⑤)의 판정은 `lastNonSelfBundleID`이고, 그래서 아이콘을 눌러 VimAction이 최전면이 돼도 표시가 흔들리지 않고 바로 아래 'Disable for This App' 체크마크와 **항상 일치한다**. 표시 축(비자신 캐시)과 판정 축(최전면)의 분리가 여기까지 적용된다 ([결정](../../decisions/references/20260814_menubar-disabled-app-indicator.md)).
  - 메뉴와 글리프가 캐시 변화를 그리려면 관찰이 필요해 **`FrontmostAppGate`가 `@Observable`이다**. 핫 패스가 무거워지지는 않는다(읽기는 추적 스코프 없을 때 즉시 반환하는 `access`뿐, 발화는 두 `update`의 동등성 가드로 실제 전이에만). `deinit`이 만지는 `observerToken`에는 `@ObservationIgnored`가 필수다.
  - scaffold 쓰기는 `ConfigStore.prepareProfileFile(for:)` 하나이고 **시딩과 같은 `ConfigSeeder.seed` 경로를 탄다** — 기존 파일은 시더가 `.skippedExisting`으로 지키므로 "절대 무수정"이 재구현되지 않는다. 템플릿(`profileScaffoldYAML`)은 **전부 주석이라 생성만으로는 동작이 바뀌지 않고**, 생성 후 자동 리로드도 하지 않는다. bundle id가 파일 경로가 되는 유일한 지점이라 `/`·선행 `.`·빈 문자열은 거부한다.

## UserDefaults↔YAML 경계

**"사용자가 파일로 관리하고 싶은 설정"은 YAML, "앱이 스스로 쓰는 상태"는 UserDefaults.**

- UserDefaults 잔류: `interceptionEnabled`(마스터 토글 — 킬스위치가 전용 스레드에서 직접 영속하는 안전 경로라 파일 IO에 의존시키지 않는다), `normalModeEscapeEnabled`(기존 Settings UI 토글 유지), `onScreenModeIndicatorEnabled`(온스크린 모드 인디케이터 on/off, 기본 on)·`onScreenModeIndicatorPersistentEnabled`(상시 표시 on/off — off면 순간 표시만, 기본 on)·`onScreenModeIndicatorStyle`(상시 표시 스타일 — `ModeIndicatorPresentationStyle`의 raw 문자열 `badge`/`windowBorder`/`screenBorder`, 기본 `badge`, 없는 값·모르는 값은 기본)·`onScreenModeIndicatorNormalColor`·`onScreenModeIndicatorInsertColor`·`onScreenModeIndicatorVisualColor`(모드별 인디케이터 색 — sRGB `#RRGGBBAA` 대문자 8자리, **키 부재가 기본**이고 그것이 "시스템 강조색"을 뜻한다; 못 읽는 값도 부재로 접히고, 미설정으로 되돌리면 키를 지운다) — 여섯 다 표시 취향이지 앱별 동작 정의가 아니고, YAML로 두면 Settings UI가 YAML을 써야 한다. 소유자는 `ModeIndicatorController` ([20260906_mode-indicator-settings-in-userdefaults.md](../../decisions/references/20260906_mode-indicator-settings-in-userdefaults.md), [20260914_mode-indicator-optin-flash-only-and-window-border.md](../../decisions/references/20260914_mode-indicator-optin-flash-only-and-window-border.md), [20260916_mode-indicator-per-mode-colors.md](../../decisions/references/20260916_mode-indicator-per-mode-colors.md), [20260916_mode-indicator-insert-color.md](../../decisions/references/20260916_mode-indicator-insert-color.md)).
- YAML: 앱별 on/off, 프로파일 전부.
- **어느 쪽도 아닌 셋째 칸이 있다 — 시스템이 소유하는 상태.** 로그인 시 자동 시작은 `SMAppService.mainApp.status`가 SSOT이고 앱은 값을 저장하지 않는다(사용자가 시스템 설정에서 통지 없이 바꾸므로 미러는 반드시 어긋난다 — [app-shell.md](app-shell.md)). Sparkle 자동 확인도 같은 성격으로, 값의 영속은 Sparkle이 소유한다.

## 불변식·계약

- 설정 파서는 Yams 단일 의존 — 다른 포맷/파서를 섞지 않으며, Yams 의존은 `VimActionConfig` 타깃 밖으로 나가지 않는다.
- 병합은 없다 — 사용자 파일이 곧 최종값이고, 번들 기본값은 시딩된 초기 내용일 뿐 런타임에 얹히지 않는다.
- **시딩 경로**는 파일 단위이며 기존 파일을 절대 덮어쓰지 않는다 — 이 진술은 `ConfigSeeder.seed()`에 한정된다. 앱별 on/off 쓰기는 있는 파일을 고치는 유일한 경로이고 시더를 타지 않는다(대신 위 안전 계약 3종을 갖는다). 시더를 타는 것은 번들 기본값 시딩과 프로파일 scaffold 생성 둘뿐이다.
- **UI는 사용자 파일을 재직렬화하지 않는다** — 쓰기는 라인 편집뿐이고, 주석·키 순서·서식은 어떤 경로에서도 보존된다.
- 앱별 on/off는 config.yaml에만 존재한다 — 같은 값이 두 곳에 살지 않는다.
- 설정 오류는 절대 Vim 레이어를 통째로 죽이지 않는다 — 항목 단위 무시 또는 직전 유효 설정 유지.
- 설정이 만드는 "동작 없음"은 항상 정직한 스킵(매퍼 `nil` 경로)이다 — 무로그 삼킴을 만들지 않는다.

## 근거 요약

번들 기본값으로 바로 동작하되 사용자가 그것을 온전히 소유해야 하고(지우는 것까지), 파일을 직접 편집하는 사용자가 재시작 없이 반영을 봐야 한다. 루트가 `~/.config`인 것도, 번들 기본값이 병합이 아니라 시딩인 것도 같은 전제(파일이 SSOT, 사용자가 편집자)에서 나온다 — 사용자가 여는 파일에 실제로 적용 중인 값이 전부 적혀 있다. UI 쓰기가 라인 편집으로만 열린 것도 같은 전제의 연장이다: UI는 편집자를 대체하지 않고 가장 잦은 한 줄만 대신 쳐 준다.

- 관련 결정: [번들 기본값 시딩](../../decisions/references/20260802_bundled-defaults-seeded-not-merged.md), [Yams·핫 리로드](../../decisions/references/20260712_yaml-three-layer-config.md), [설정 루트](../../decisions/references/20260801_config-root-dot-config.md), [on/off 단일 소유](../../decisions/references/20260801_app-enable-config-yaml-only.md), [config.yaml 스키마 v1](../../decisions/references/20260801_config-yaml-schema-v1.md), [모션 단위 재정의](../../decisions/references/20260801_profile-motion-override-unit.md), [프로파일 v1 필드](../../decisions/references/20260801_profile-schema-v1-fields.md), [UI 읽기 전용](../../decisions/references/20260801_settings-ui-read-only-yaml.md), [UserDefaults 경계](../../decisions/references/20260801_userdefaults-yaml-ownership.md), [코드 위치 VimActionConfig](../../decisions/references/20260802_config-layer-vimactionconfig-target.md), [disable은 매핑 값](../../decisions/references/20260802_profile-disable-via-mapping-keyword.md), [키워드 소문자](../../decisions/references/20260802_config-keyword-notation-lowercase.md), [번들 프로파일 동봉](../../decisions/references/20260802_bundled-default-profiles-slack-notion.md), [scroll 상한](../../decisions/references/20260802_scroll-override-bounds.md), [append 모션 base 상속](../../decisions/references/20260802_append-motions-follow-base-override.md), [Package.resolved 커밋](../../decisions/references/20260802_package-resolved-committed.md), [리로드 수동 트리거](../../decisions/references/20260802_config-reload-manual-menubar-trigger.md), [메뉴바 편의 기능 2종](../../decisions/references/20260802_menubar-frontmost-app-conveniences.md), [재정의 전파 조회 전면](../../decisions/references/20260802_profile-override-propagation-full-lookup.md), [에러 가시화·적용 의미론](../../decisions/references/20260802_config-error-visibility-and-apply-semantics.md), [액션 자신의 키 재정의](../../decisions/references/20260802_action-own-key-override.md), [UI 쓰기는 라인 편집만](../../decisions/references/20260809_config-yaml-line-edit-writes.md)

## 미결 질문 (결정 시 decisions에 기록 후 이 파일 갱신)

- M5 필드 잔여분의 정식 스키마 — `strategy`(3값)·`keyboard_family`는 D2 몫으로 확정됐고([20260813_auto-parsing-in-d2.md](../../decisions/references/20260813_auto-parsing-in-d2.md), [20260813_force-text-keyboard-family-substitution.md](../../decisions/references/20260813_force-text-keyboard-family-substitution.md)), `per_element`가 PR-E 몫으로 남아 있다. 사용자 문서화도 PR-E 스키마 확정 시 — 그때 "강등이 반복되는 앱은 `strategy: keyboard` 명시" 안내를 포함한다([20260813_auto-trusted-runtime-demotion-and-observability.md](../../decisions/references/20260813_auto-trusted-runtime-demotion-and-observability.md)). auto 기본화 이후의 전역 off 수단(config.yaml 전역 전략 키)도 PR-E 재검토 항목이다.
- 시딩이 기존 파일 안의 항목을 갱신하지 못하는 것(수용한 대가)이 실제로 문제가 되면: "새 기본값이 생겼다" 알림이나 마이그레이션을 additive로 검토.
- 라인 편집 쓰기를 앱별 on/off 밖으로(프로파일 항목 등) 넓히려는 요구가 실증되면: 같은 안전 계약을 유지할 수 있는지부터 확인 — `apps:`는 값이 bool 하나라 편집 단위가 한 줄로 닫히지만, 시퀀스 값(`motions:`)은 그렇지 않다.
- 수동 리로드가 실사용에서 번거롭다고 실증되면: 파일 감시 자동 리로드를 additive로 재도입 (수동 트리거는 유지 — 리로드 수동 트리거 결정의 재개 조건).

## 관련

- 소비자: [strategy-dispatch.md](strategy-dispatch.md) (앱별 on/off·프로파일이 전략 선택 1단계)
- 요구사항 방향 참고: 워크스페이스 `docs/prd.md` §7.4 (초기 계획 문서 — 신뢰도 낮음, SSOT 아님)
