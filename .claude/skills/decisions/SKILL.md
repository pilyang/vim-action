---
name: decisions
description: >
  VimAction(macOS 전역 Vim 키바인딩 앱)의 무게 있는 기술 결정 — 근거와 기각한 대안 — 을 기록·조회하는 skill.
  Use whenever: (1) 이미 정해진 것을 바꾸거나 되돌리려 할 때 — 구조, 실행 전략, 엔진 출력 계약, 안전장치, 설정 스키마,
  빌드·배포 방식을 건드리기 BEFORE, 사용자가 "decision" 이라고 말하지 않아도 먼저 아래 표를 확인한다;
  (2) 왜 그렇게 정했는지 물을 때 — "왜 X 로 결정했었지?", "예전에 어떻게 하기로 했더라?", "이거 언제 바뀐 거야?";
  (3) 대안을 비교해 하나를 기각했거나, "~하기로 했어", "X 대신 Y 로 바꾸자", "이 결정 기록해줘" 라고 할 때.
  기록은 사용자 승인 후에만 한다. 현재 구조 자체는 architecture skill, 진행 중인 작업은 plans skill 이 담당한다.
---

# Decisions — 되돌리면 안 되는 선택의 근거

목적: 코드·테스트·구조 문서를 다 읽어도 알 수 없는 "왜"를 보존한다.
문서가 늘수록 필요한 결정을 찾기 어려워지고 매번 읽는 양이 늘어난다. 그래서 적게 기록한다. 기록하지 않는 것이 기본값이다.

역할 분담:
- 이 skill: "왜 그렇게 정했는가"
- architecture skill: "지금 구조가 어떤가"
- plans skill: "지금 무엇을 하는 중인가"

## 기록 기준

판정 질문: "이 기록이 없으면, 코드·테스트·architecture·CLAUDE.md 를 다 읽은 작업자가 이것을 실수로 보고 되돌릴까?"

아래 세 조건을 **전부** 만족할 때만 기록한다.

1. 이유가 저장소 어디에서도 읽히지 않는다. 코드, 테스트, architecture, CLAUDE.md 에 근거가 이미 있으면 기록하지 않는다
2. 되돌릴 유인이 실제로 있다. 더 흔하거나 더 그럴듯해 보이는 대안이 존재한다. 대안이 없는 선택은 결정이 아니다
3. 더 가벼운 자리에 담을 수 없다. 아래 표를 위에서부터 시도하고, 끝까지 내려온 것만 여기에 쓴다

| 내용 | 담을 자리 |
|---|---|
| 동작이 이렇다는 사실 | 테스트 (엔진은 `VimEngineTests` 픽스처) |
| 코드 한 지점의 이유 | 코드 주석 |
| 구조 옆에 붙는 이유 1~3줄 | architecture 의 why 노트 |
| 항상 지켜야 하는 규칙 | CLAUDE.md |
| 위 어디에도 안 들어가는 것 | decisions |

마지막 줄에 해당하는 경우: 기각한 대안을 근거와 함께 설명해야 해서 3줄을 넘는다, 여러 구조 문서에 걸친다, 붙일 구조가 없는 방향성 결정이다.

기록하는 것:
- 그럴듯한 대안을 근거를 갖고 기각한 구조·방향 선택
- 실측이 근거인 선택. 측정 조건과 수치를 남긴다
- 코드에 보이지 않는 외부 제약(macOS·TCC 동작, 앱별 AX 구현의 거짓말, 서명·배포 요건 등)이 근거인 선택
- Vim 의 동작과 일부러 다르게 가기로 한 선택. 이유가 남아야 나중에 버그로 고쳐지지 않는다

기록하지 않는 것:
- Vim 동작을 그대로 따르는 것, 기능의 동작 정의 → 테스트나 architecture
- 조절값(타임아웃, 반경, 횟수) → 코드 상수와 그 자리의 주석. 실측으로 대안을 기각한 경우만 위 "실측이 근거인 선택"으로 기록한다
- 도그푸딩에서 본 현상 자체 → 재현 테스트나 architecture 의 불변식·제약
- 진행 순서, PR 분해, 일정 → plans
- 컨벤션 → CLAUDE.md
- 문서·skill 유지보수 규칙 → 해당 SKILL.md 에 직접 반영

## 기록 절차

1. 스스로 기록하지 않는다. 작업 끝에 후보를 "결정 한 줄 + 세 조건을 왜 만족하는지" 로 제안하고, 사용자가 승인한 것만 쓴다. 사용자가 "기록해줘" 라고 해도 기준에 못 미치면 더 가벼운 자리를 먼저 제안한다
2. 후보는 PR 하나에 보통 0개다. 2개 이상이면 기능의 동작 정의가 섞였는지 먼저 의심한다
3. `references/_template.md` 를 복사해 `references/yyyymmdd_<kebab-case-slug>.md` 로 만든다. 날짜는 결정일이고 `date +%Y%m%d` 로 확인한다
4. 문서 하나 = 결정 하나, 40줄 이내. 결정·근거·기각한 대안만 담는다. 검토 과정의 서사, 코드 경로 나열, PR 번호는 넣지 않는다
5. 아래 표의 맞는 영역 섹션에 행을 추가한다. 섹션 안에서는 파일명 순서(= 결정일 순)로 끼워 넣는다
6. 구조에 영향이 있으면 같은 턴에 architecture 의 reference 를 갱신하고 why 노트에서 이 문서를 링크한다

## 결정이 바뀔 때

결정을 바꾸는 것도 기록과 같다. 사용자 승인 후에만 한다. 제안할 때 아래 판정 결과와 처리 방식을 함께 보여주고, 사용자가 다른 쪽을 고르면 그대로 따른다.

판정 — 옛 결정 문서가 릴리스에 나간 적이 있는가:

```bash
git tag --contains $(git log --diff-filter=A --format=%h -1 -- <옛 결정 문서 경로>)
```

출력이 없으면 미릴리스, 태그가 나오면 릴리스됨이다. 아직 커밋되지 않은 문서도 미릴리스다.

| 상황 | 처리 |
|---|---|
| 미릴리스 결정이 바뀜 | 같은 파일을 새 결정으로 다시 쓴다. 주제나 결정일이 달라졌으면 `git mv` 로 이름을 바꾼다 |
| 미릴리스 결정이 사라짐 | 파일과 표의 행을 삭제한다 |
| 릴리스된 결정이 뒤집힘 (일부만 뒤집혀도 같다) | 새 문서를 쓰고, 옛 문서에 마킹 1줄을 넣고, 표에서 옛 행을 지운다. 옛 파일은 남긴다 |

미릴리스 결정을 다시 쓸 때:
- 시행된 적이 없으므로 `이전 결정` 섹션은 쓰지 않는다
- 버린 안이 그럴듯한 대안이면 `기각한 대안` 표에 한 줄로 남긴다

릴리스된 결정을 뒤집을 때:
- 새 문서가 그 주제의 현재 결정 **전체**를 담는다. 옛 문서에서 여전히 유효한 부분과, 여전히 기각 상태인 대안을 새 문서로 옮긴다. 부분 supersede 는 만들지 않는다
- 새 문서의 `이전 결정` 섹션에 옛 문서를 링크하고 무엇이었고 왜 바꿨는지 2~3줄로 적는다
- 옛 문서 맨 위에 `> Superseded by [yyyymmdd_new.md](yyyymmdd_new.md)` 1줄을 넣는다. 본문은 그대로 둔다
- 표의 행에 "(…는 부분 supersede)" 같은 꼬리표를 붙이지 않는다
- 예외 — 옛 문서가 독립된 결정 여럿을 한 파일에 담고 있어 통째로 대체할 수 없으면, 옛 문서를 표에 남기고 그 행을 남은 유효 내용으로 다시 쓴다. 옛 문서 맨 위에는 `> Superseded (부분) by [...](...) — <뒤집힌 부분>` 을 넣는다

어느 경우든 파일 이름을 바꾸거나 삭제하거나 표에서 지우기 전에, 그 파일을 가리키는 링크를 찾아 함께 고친다:

```bash
grep -rn "<옛 파일명>" .claude/skills CLAUDE.md
```

architecture 의 why 노트가 옛 문서를 가리키면 새 문서로 바꾼다.

## 조회

- 아래 표에서 관련 문서만 골라 읽는다. 전부 읽지 않는다
- 표에 있는 문서가 현재 유효한 결정이다. 표에 없으면 기록된 결정이 없는 것이다. 코드를 보고 이유를 추측해서 답하지 않는다. 없다고 말한다
- 표에 없는 `references/` 의 파일은 뒤집힌 결정이다. "그때 왜 그랬다가 바뀌었는지" 를 조사할 때만 직접 찾아 읽는다. 삭제된 문서는 git 에서 본다: `git log --diff-filter=D --name-only -- .claude/skills/decisions/references`

## 작성 규칙

- 기본 언어는 한국어. 기술 용어, 타입·함수 이름, 코드 구문은 English 를 유지한다
- 표의 행은 60자 안팎의 결정 한 줄이다. 근거, 대안, 변경 이력은 문서에만 둔다
- bullet 한 항목 = 한 줄. 대안 비교는 표

## 2026-12-13 이전 문서

이 규칙 이전에 쓴 문서와 표의 행은 옛 형식이다: 본문이 길 수 있고, `Superseded (부분)` 마킹이 있고, 표가 4열(`Date / Title / 요약 / Reference`)이며 행에 부분 supersede 꼬리표가 붙어 있다. 정리가 끝날 때까지:

- 옛 문서와 옛 행은 그 결정이 바뀔 때만 건드린다. 형식만 맞추려고 고치지 않는다
- 기존 섹션에 새 행을 넣을 때는 그 표의 4열에 맞춘다. `Date` 는 `MM-DD`, `요약` 은 60자 안팎 한 줄이다. 새 섹션은 2열(`결정 / 문서`)로 만든다
- 옛 문서를 뒤집을 때도 위 "결정이 바뀔 때" 규칙을 그대로 쓴다

## Decision 표

영역별 섹션, 섹션 안은 파일명 순. 맞는 섹션이 없으면 새로 만든다.

### 빌드·설정·배포

| 결정 | 문서 |
|---|---|
| 설정은 ~/.config 의 사용자 소유 YAML — 시딩, 병합 없음, 수동 리로드 | [20260802_config-files-user-owned-yaml.md](references/20260802_config-files-user-owned-yaml.md) |
| App Icon 은 Icon Composer `.icon` 단독 — legacy 는 회색 플레이트 강제 | [20260802_app-icon-icon-composer-only.md](references/20260802_app-icon-icon-composer-only.md) |
| 프로파일 재정의는 모션 단위 + 액션 자기 키, disable 은 매핑 값 | [20260802_profile-override-model-v1.md](references/20260802_profile-override-model-v1.md) |
| 설정 저장소 경계 — 파일=YAML, 앱 상태=UserDefaults, UI 쓰기는 라인 편집뿐 | [20260809_settings-storage-boundary-and-ui-writes.md](references/20260809_settings-storage-boundary-and-ui-writes.md) |
| 배포 타깃은 macOS 14.0 — 코드 무변경 하한, CI 하한 게이트, cask arm64 가드 | [20260812_deployment-target-macos-14.md](references/20260812_deployment-target-macos-14.md) |

### 프로젝트 운영·커뮤니티

| Date | Title | 요약 | Reference |
|---|---|---|---|
| 08-13 | 외부 기여는 이슈 우선 | 이슈 환영 + PR은 사전 논의 필수(오타·문서 예외), AI 관리 체제는 README·CONTRIBUTING에 명시, AI 생성 PR은 테스트·자기 설명 가능 시만 | [20260813_external-contribution-policy.md](references/20260813_external-contribution-policy.md) |
| 08-13 | 이슈 분류는 vim/app × bug/feature | 템플릿 4종이 `area:vim`/`area:app` 자동 부착, 계열별 필수 필드 강제(드롭다운 기각), blank issue 허용 유지 | [20260813_issue-taxonomy-vim-app-split.md](references/20260813_issue-taxonomy-vim-app-split.md) |

### 앱 셸 — 온스크린 모드 인디케이터

| Date | Title | 요약 | Reference |
|---|---|---|---|
| 09-06 | 인디케이터 표시 정책 — 순간 표시 + 비-Insert 상시 배지 | 모든 전환에 캐럿 근처 ~1초 라벨, Normal·Visual·V-LINE 동안 요소 모서리 소형 배지, Insert 무표시 — 메뉴바 사다리 `.mode`일 때만, 텍스트 라벨 필수, 화면 테두리는 선택 스타일 | [20260906_mode-indicator-hybrid-display-policy.md](references/20260906_mode-indicator-hybrid-display-policy.md) |
| 09-06 | 앵커 사다리 — 캐럿→요소→창, 이벤트 기반 갱신 | 순간 표시는 캐럿부터·상시 배지는 요소부터, 키마다 재배치·폴링 없음(20260725 재검토 트리거 회피), AX는 메인 밖 50ms·pid만, 캐럿은 `(loc,1)`→`(loc-1,1)`→텍스트 마커 — 앱 계열별 실측표 포함 | [20260906_mode-indicator-anchor-ladder-event-driven.md](references/20260906_mode-indicator-anchor-ladder-event-driven.md) |
| 09-06 | Chromium 스크린리더 모드 강제 안 함 | `AXEnhancedUserInterface`를 켜면 Chrome·Arc 캐럿이 나옴을 실측했으나 브라우저 전역 완전 모드 비용이 비례하지 않음 — 캐럿 없음 수용·요소 폴백, Electron `AXManualAccessibility` 기상은 유지 | [20260906_no-forced-chromium-screen-reader-mode.md](references/20260906_no-forced-chromium-screen-reader-mode.md) |
| 09-06 | 인디케이터 설정은 UserDefaults | on/off·스타일은 Settings General 토글(20260801 경계 기준), config.yaml 비노출, 기본 on — PRD 초안의 YAML 스타일 항목 대체 | [20260906_mode-indicator-settings-in-userdefaults.md](references/20260906_mode-indicator-settings-in-userdefaults.md) |
| 09-14 | 인디케이터 opt-in 확장 — 순간 표시만 + 창 테두리 | 상시 표시 on/off Bool 키 추가(off면 flash만), 상시 스타일에 포커스 창 테두리(폴백 없음) 추가, 기본값 불변 — 3단 enum 기각(마이그레이션), 자기 pid 경로는 떠 있는 읽기 무효화·flash 만료 | [20260914_mode-indicator-optin-flash-only-and-window-border.md](references/20260914_mode-indicator-optin-flash-only-and-window-border.md) |
| 09-15 | 설정 창에 Indicator 탭 | General / Indicator / Apps / About 4탭 — 인디케이터 항목 셋을 General > Behavior에서 옮기기만(키·문구 불변), "Visual" 이름·About 앞 배치 기각, 08-09 3탭 결정은 탭 수만 대체 | [20260915_settings-window-indicator-tab.md](references/20260915_settings-window-indicator-tab.md) |
| 09-16 | 인디케이터 모드별 색상·투명도 | 모드별 색(알파 포함)을 UserDefaults `#RRGGBBAA` 문자열로, 기본 미설정=강조색, Indicator 탭 ColorPicker+Reset, 색 변경은 재읽기 없이 즉시 재도색 — 단일 색·아카이브 저장·강조색 토글 기각 (INSERT 강조색 고정은 같은 날 Insert 색 결정으로 부분 supersede) | [20260916_mode-indicator-per-mode-colors.md](references/20260916_mode-indicator-per-mode-colors.md) |
| 09-16 | 인디케이터 Insert 색 추가 | Normal / Insert / Visual 셋 — INSERT flash도 사용자 색(상시 표시 없음은 유지), 키 하나 additive·같은 규칙, Picker 순서 Normal/Insert/Visual, Reset은 셋 다 — Insert를 Normal 색으로 그리기 기각 | [20260916_mode-indicator-insert-color.md](references/20260916_mode-indicator-insert-color.md) |

### 이벤트 탭 — 진입·번역·수명

| Date | Title | 요약 | Reference |
|---|---|---|---|
| 07-12 | 단일 이벤트 탭 파이프라인 | 진입점은 단일 CGEventTap, 해석(엔진)과 실행(어댑터) 분리 | [20260712_single-event-tap-pipeline.md](references/20260712_single-event-tap-pipeline.md) |
| 07-12 | 합성 이벤트 마커와 안전장치 | userData 마커 + 단일 ActionExecutor로 무한 루프 방지 | [20260712_synthetic-event-marker-and-failsafe.md](references/20260712_synthetic-event-marker-and-failsafe.md) |
| 07-13 | 탭 자동복구 워치독 | 완전정지·장기스톨 대비 CGEventTapIsEnabled 주기 폴링 | [20260713_tap-reenable-watchdog-polling.md](references/20260713_tap-reenable-watchdog-polling.md) |
| 07-16 | CGEvent→Key 번역 방식 | UCKeyTranslate + ASCII 레이아웃, 번역 불가 nil=통과, @MainActor | [20260716_cgevent-key-translation-ascii-layout.md](references/20260716_cgevent-key-translation-ascii-layout.md) |
| 07-16 | KeyTranslator total function 가드 | keyDown 외 타입은 번역기 내부 가드로 nil | [20260716_keytranslator-total-function-keydown-guard.md](references/20260716_keytranslator-total-function-keydown-guard.md) |
| 07-17 | KeyTranslator 레이아웃 캐싱 | 레이아웃 Data 캐시 + 분산 노티 무효화, 실패 시 캐시 폐기 | [20260717_keytranslator-layout-caching.md](references/20260717_keytranslator-layout-caching.md) |
| 07-18 | 가로채기 마스터 토글 의미론 | off=tapEnable(false)+엔진 리셋, 설정은 컨트롤러 프로퍼티 SSOT | [20260718_interception-toggle-semantics.md](references/20260718_interception-toggle-semantics.md) |
| 07-19 | 워치독 스톨 게이트 | 워치독은 스톨 종료 후 복구 전담 — 스톨 중 재활성화 보류 | [20260719_watchdog-stall-gate-post-stall-recovery.md](references/20260719_watchdog-stall-gate-post-stall-recovery.md) |
| 07-19 | Secure Input 전용 상태 | OS 억제는 전용 상태로 표시, 우선순위 고장>토글off>SEI | [20260719_secure-input-status.md](references/20260719_secure-input-status.md) |
| 07-25 | 탭 메인 런루프 유지 확정 | 전용 스레드 전환 기각(3-에이전트 리뷰), 재검토 트리거 3종 명시 | [20260725_tap-main-runloop-retention.md](references/20260725_tap-main-runloop-retention.md) |
| 07-25 | 콜백 경량 불변식 | 탭 콜백 동기 구간은 번역+엔진 step+캐시 읽기로 제한 | [20260725_callback-light-invariant.md](references/20260725_callback-light-invariant.md) |
| 07-25 | 마커 가드는 콜백 최우선 판정 | 마커 확인은 handleKeyDown 최상단 — 상태 무관 불변식 | [20260725_marker-guard-highest-precedence.md](references/20260725_marker-guard-highest-precedence.md) |
| 07-26 | Secure Input은 배달만 억제 | 실측 — SEI는 활성화를 안 막음, .secureInput은 .failed 하위 구분으로 재정의 | [20260726_secure-input-suppresses-delivery-not-enablement.md](references/20260726_secure-input-suppresses-delivery-not-enablement.md) |

### 엔진 — 모드·문법·취소

| Date | Title | 요약 | Reference |
|---|---|---|---|
| 07-12 | 순수 Swift 모드 엔진 | 모드 엔진은 macOS 의존성 없는 별도 SPM 타깃 | [20260712_pure-swift-mode-engine.md](references/20260712_pure-swift-mode-engine.md) |
| 07-12 | Key 표현·픽스처 포맷 | Key는 base+modifiers(shift는 문자에 흡수), 픽스처는 Swift 테이블 | [20260712_key-representation-and-fixture-format.md](references/20260712_key-representation-and-fixture-format.md) |
| 07-12 | pending 무효 시퀀스 no-op | pending 후 무효 키는 둘 다 버림, 타임아웃 없음 (Vim 동일) | [20260712_pending-invalid-sequence-noop.md](references/20260712_pending-invalid-sequence-noop.md) |
| 07-12 | 미매핑 modifier 조합 passthrough | 매핑 없는 Cmd/Ctrl/Opt 조합은 통과 — 시스템 단축키 보존 | [20260712_unmapped-modifier-passthrough.md](references/20260712_unmapped-modifier-passthrough.md) |
| 07-14 | 멀티키 커맨드 문법 빌더 | pending은 부분 파스 상태, resolve는 extend/complete/cancel 스텝 | [20260714_multikey-command-grammar-builder.md](references/20260714_multikey-command-grammar-builder.md) |
| 07-14 | Normal 모드 modifier 탈출 옵션 | 미매핑 콤보는 pending 폐기+Insert 탈출+통과, Ctrl 제외, 기본 on | [20260714_normal-mode-escape-modifiers.md](references/20260714_normal-mode-escape-modifiers.md) |
| 07-17 | 취소 최우선 순서의 전제 | 탈출 콤보 선행은 modifier 매핑 부재가 전제 (Esc swallow는 20260801 부분 supersede) | [20260717_cancellation-first-ordering-premise.md](references/20260717_cancellation-first-ordering-premise.md) |
| 07-24 | Ctrl 매핑 취소 충돌 해소 | 매핑된 Ctrl 콤보만 탈출 판정 제외 — 테이블 파생 단일 소스 | [20260724_ctrl-combo-mapped-exception-cancellation.md](references/20260724_ctrl-combo-mapped-exception-cancellation.md) |
| 07-24 | Ctrl-[ Esc 별칭 | handle() 초입에서 Esc로 치환 — 세 모드 완전 별칭, 엔진 정규화 | [20260724_ctrl-bracket-escape-normalization.md](references/20260724_ctrl-bracket-escape-normalization.md) |
| 08-01 | Normal 빈 상태 Esc는 passthrough | pending 있으면 폐기+swallow, 없으면 통과 — Esc 연타로 앱에 취소 전달 | [20260801_normal-esc-passthrough-when-empty.md](references/20260801_normal-esc-passthrough-when-empty.md) |
| 08-13 | modifier 콤보 swallow 비채택 | 3택 확장 기각(passthrough-only는 토글 off가 이미 제공, swallow는 시스템 단축키 차단) — 2택 유지 + 토글 도움말로 오해 해소 | [20260813_normal-mode-modifier-swallow-not-added.md](references/20260813_normal-mode-modifier-swallow-not-added.md) |

### 엔진 — 출력 계약 (VimAction 어휘)

| 결정 | 문서 |
|---|---|
| Visual 은 selection 계열 액션으로 출력하고 진입·전환·이탈을 명시 신호로 낸다 | [20260723_visual-output-contract.md](references/20260723_visual-output-contract.md) |
| 카운트는 Vim 의미를 출력으로 표현할 수 있는가로 처리를 정한다 | [20260902_count-policy-expressibility.md](references/20260902_count-policy-expressibility.md) |

### 킬스위치·폭주 방어

| Date | Title | 요약 | Reference |
|---|---|---|---|
| 07-25 | 예외 폭주 자동 off | 시간 주입 순수 카운터(1초/5회), 효과는 소프트 off didSet 재사용 | [20260725_failure-burst-autodisable-shape.md](references/20260725_failure-burst-autodisable-shape.md) |
| 07-26 | 킬스위치 탭은 전용 스레드 | 전용 Thread+자체 CFRunLoop — 메인 스톨 중 배달 보장 | [20260726_kill-switch-dedicated-runloop-thread.md](references/20260726_kill-switch-dedicated-runloop-thread.md) |
| 07-26 | 킬스위치 탭 위치·폴백 | HID 능동 탭 우선 + 세션 폴백, 설치 순서가 계약 (비루트 HID 실측) | [20260726_kill-switch-hid-tap-session-fallback.md](references/20260726_kill-switch-hid-tap-session-fallback.md) |
| 07-26 | 킬스위치 발동 의미론 | 단방향 off + 2겹 효과 + 킬 요청 래치 (오토리핏 가드는 20260801 부분 supersede) | [20260726_kill-switch-trigger-semantics.md](references/20260726_kill-switch-trigger-semantics.md) |
| 07-26 | 실행 실패 보고 단위 | 보고는 원인 키 입력 1건당 최대 1회 — 어댑터가 시퀀스 실패를 폴딩 | [20260726_execution-failure-report-granularity.md](references/20260726_execution-failure-report-granularity.md) |
| 07-26 | 킬 콤보 삼킴은 발동과 독립 | 오토리핏 콤보도 삼킴 (술어 분리·미발동은 20260801 부분 supersede) | [20260726_kill-combo-swallow-independent-of-fire.md](references/20260726_kill-combo-swallow-independent-of-fire.md) |
| 07-26 | 킬스위치 off 영속은 홉과 독립 | 킬 경로 직접 영속 — SIGKILL 생존 실측 | [20260726_kill-switch-off-persistence-off-main.md](references/20260726_kill-switch-off-persistence-off-main.md) |
| 07-26 | 킬 탭 활성화 검증·강등 | tapEnable 뒤 tapIsEnabled 검증, 실패 시 fault + failed 강등 | [20260726_kill-tap-enable-verification.md](references/20260726_kill-tap-enable-verification.md) |
| 07-26 | 미지원 액션은 실패 아님 | 실패 의미론은 "실행 시도 후 깨짐"으로 한정 — 미구현은 스킵+로그 | [20260726_unsupported-action-not-failure.md](references/20260726_unsupported-action-not-failure.md) |
| 07-30 | 실행 중단 래치는 세대 카운터 | beginRun() 세대 비교, 해제 API 없음, 무효화 3주체, 마커 가드 뒤 | [20260730_execution-abort-generation-latch.md](references/20260730_execution-abort-generation-latch.md) |
| 07-30 | 청크 게시 + 페이싱 | 8타 청크·첫 청크 즉시·이후 2ms, 원자 그룹 3종 | [20260730_chunked-posting-with-pacing.md](references/20260730_chunked-posting-with-pacing.md) |
| 08-01 | 킬 콤보 오토리핏도 발동 | shouldFire 제거 — 삼킨 콤보는 전부 발동, 1회성은 래치 test-and-set | [20260801_kill-combo-autorepeat-fires.md](references/20260801_kill-combo-autorepeat-fires.md) |

### 실행 계층 — 배선·매퍼·키 시퀀스

| Date | Title | 요약 | Reference |
|---|---|---|---|
| 07-25 | Keyboard-first MVP 빌드 순서 | 실행은 Keyboard 어댑터 먼저, AX+auto는 이후 (디스패치 구조 불변) | [20260725_keyboard-first-mvp-build-order.md](references/20260725_keyboard-first-mvp-build-order.md) |
| 07-26 | ActionExecutor 격리·게시 계약 | nonisolated+Sendable, 이벤트는 post 호출자와 같은 직렬 큐에서 생성 | [20260726_action-executor-nonisolated-sendable.md](references/20260726_action-executor-nonisolated-sendable.md) |
| 07-26 | M2 앱 게이트는 엔진 전 통과 | disable 앱은 번역·엔진 전 원본 통과+모드 동결, bundleID는 알림 캐시 | [20260726_m2-app-gate-pre-engine-passthrough.md](references/20260726_m2-app-gate-pre-engine-passthrough.md) |
| 07-26 | M2 실행 배선 형태 | 컨트롤러는 주입된 sink 클로저만 안다, 테스트에선 무해 바꿔치기 | [20260726_m2-execution-wiring-shape.md](references/20260726_m2-execution-wiring-shape.md) |
| 07-26 | 모션 키스트로크 매핑 계약 | 순수 매퍼 Motion→[KeyStroke], 배열 반환이 계약 | [20260726_motion-keystroke-mapping-contract.md](references/20260726_motion-keystroke-mapping-contract.md) |
| 07-26 | w·^(I) 매핑 3타 조합 | 단어 끝 지나친 뒤 시작 복귀 — 수용 엣지 3종 기록 | [20260726_word-forward-first-nonblank-multi-stroke.md](references/20260726_word-forward-first-nonblank-multi-stroke.md) |
| 07-27 | 편집 키스트로크 매핑 계약 | EditKeyMapper (op,range,family)→[KeyStroke]? — Shift 선택 후 오퍼레이터 1타 | [20260727_edit-keystroke-mapping-contract.md](references/20260727_edit-keystroke-mapping-contract.md) |
| 07-27 | linewise 개행 반올림 | delete/yank는 개행 포함·change는 줄 유지, 문서 끝 빈 줄 수용 | [20260727_linewise-newline-rounding.md](references/20260727_linewise-newline-rounding.md) |
| 07-27 | yank collapse는 왼쪽 | Cmd-C 뒤 ← 1타로 범위 시작에 붙임 — 방향 분기 불필요 | [20260727_yank-collapse-to-range-start.md](references/20260727_yank-collapse-to-range-start.md) |
| 07-27 | 오퍼레이터 키 ANSI 고정 | Cmd-X/C는 ANSI 키코드 고정 = QWERTY 가정 (역조회 이연은 20260806 부분 supersede — ANSI는 논리 키코드로 유지) | [20260727_operator-key-ansi-layout-assumption.md](references/20260727_operator-key-ansi-layout-assumption.md) |
| 07-27 | iw 앵커는 단어 끝 경유 3타 | Opt-← 1타는 앞 단어 삭제 위험 — ^와 같은 복귀 패턴으로 교체 (수용 엣지는 20260803 부분 supersede, 3타는 읽기 실패 시 상시 경로) | [20260727_inner-word-anchor-via-word-end.md](references/20260727_inner-word-anchor-via-word-end.md) |
| 07-30 | 명령 매퍼 신설 | CommandKeyMapper(o/O·p/P·u/Ctrl-r·스크롤) — 네이티브 위임 계열, NSPasteboard는 주입 seam | [20260730_command-key-mapper-scope.md](references/20260730_command-key-mapper-scope.md) |
| 07-30 | o/O 시퀀스 | o=Cmd-→,Return / O=Cmd-←,Return,↑ — 수용 엣지 4종 | [20260730_openline-return-sequence.md](references/20260730_openline-return-sequence.md) |
| 07-30 | paste wise 끝 개행 휴리스틱 | 클립보드 끝 개행으로 charwise/linewise, linewise p는 꼬리 보정 | [20260730_paste-wise-trailing-newline-heuristic.md](references/20260730_paste-wise-trailing-newline-heuristic.md) |
| 07-30 | 스크롤은 화살표 반복 | 페이지 키는 죽은 기능(실측) — ↓/↑ 반복(half 15·full 30) | [20260730_scroll-arrow-repetition.md](references/20260730_scroll-arrow-repetition.md) |
| 07-30 | paste wise는 우리 편집을 기억 | 줄 단위 편집을 changeCount와 기억 — 휴리스틱은 외부 복사 전담으로 강등 (기억 대상 한정은 20260806 부분 supersede) | [20260730_paste-wise-from-our-own-edit.md](references/20260730_paste-wise-from-our-own-edit.md) |
| 08-01 | 비-QWERTY 레이아웃 가드 | 행동 검사(Z/X/C/V 번역 확인)로 판별 (통째 보류는 20260806 역조회로 부분 supersede — 가드는 최후 방어선) | [20260801_non-qwerty-command-key-layout-guard.md](references/20260801_non-qwerty-command-key-layout-guard.md) |
| 08-02 | 프로파일 재정의 전파는 조회 전면 | 단일 지점=MotionKeyMapper(옵셔널) — 명령 접두·yank collapse까지 전파, disabled는 복합 통째 스킵 + .disabledByProfile 분류 | [20260802_profile-override-propagation-full-lookup.md](references/20260802_profile-override-propagation-full-lookup.md) |
| 08-06 | paste wise 기억은 편집 전반 | 클립보드 쓰기 편집 전부 기록(change=charwise 포함) — 휴리스틱은 외부 복사 전담, 델타-1 불변 | [20260806_paste-wise-memory-covers-all-edits.md](references/20260806_paste-wise-memory-covers-all-edits.md) |
| 08-06 | `.selection` wise는 확정 스트림 추적 | 게시 확정된 begin/switch의 wise를 PasteWiseResolver가 note — 화면 진실 추적(엔진 확장·앵커 병합 기각) | [20260806_selection-wise-from-confirmed-stream.md](references/20260806_selection-wise-from-confirmed-stream.md) |
| 08-06 | 줄 끝 charwise `p`는 접두 생략 | 읽기가 줄 끝 증명 시 `→` 없이 `Cmd-V` — 줄 끝 커서 모델 네 번째 적용, paste가 읽기 셋째 소비자 | [20260806_charwise-paste-line-end-no-prefix.md](references/20260806_charwise-paste-line-end-no-prefix.md) |
| 08-06 | `.paste` 그룹도 페이싱 | Notion 0간격 버스트가 linewise 접두 화살표를 드롭(로그 판독) — 정확화 그룹과 같은 5ms 대응, 20260805 부분 supersede | [20260806_paste-groups-stroke-pacing.md](references/20260806_paste-groups-stroke-pacing.md) |
| 08-06 | 스크롤 줄 수 우선순위 사다리 | 프로파일 명시값 > AX 뷰포트 > 상수 15/30 (extent별 독립) — 명시 extent는 술어가 읽기 생략 | [20260806_scroll-line-count-priority-ladder.md](references/20260806_scroll-line-count-priority-ladder.md) |
| 08-06 | 뷰포트 줄 수 클램프만·무페이싱 | `min(max(1,n),200)`(파서 상한 정렬·음수 트랩 가드), half=n/2·full=n−2(Vim 겹침), 스크롤 페이싱 없음 유지 | [20260806_scroll-viewport-clamp-no-pacing.md](references/20260806_scroll-viewport-clamp-no-pacing.md) |
| 08-06 | 비-QWERTY 역조회 치환 | KeyTranslator가 z/x/c/v 키코드 역조회 캐시, 어댑터가 게시 직전 6/7/8/9 치환(QWERTY는 생략) — layoutBlocked는 역조회 실패 시 최후 방어선 | [20260806_non-qwerty-command-key-reverse-lookup.md](references/20260806_non-qwerty-command-key-reverse-lookup.md) |
| 08-31 | 편집 그룹도 페이싱 — 단일 청크 한정 | Notion 버스트에서 선택 착지 전 Cmd-C가 블록 전체 복사(`y$` 실측, D/C는 파괴적) — ≤8타 편집 그룹만 5ms 페이싱, 카운트 버스트·하이브리드 위임분은 현행, 20260805 부분 supersede | [20260831_edit-group-stroke-pacing.md](references/20260831_edit-group-stroke-pacing.md) |

### 실행 계층 — Visual 시퀀스

| Date | Title | 요약 | Reference |
|---|---|---|---|
| 07-28 | charwise Visual 진입은 1문자 선택 | v는 Shift-→ 1타 즉시 선택 — inclusive 시맨틱 | [20260728_visual-charwise-entry-inclusive-selection.md](references/20260728_visual-charwise-entry-inclusive-selection.md) |
| 07-28 | Visual 확장은 무상태 | extendSelection은 모션+Shift가 전부 — linewise 반올림 미적용 (앵커 상태·linewise 스킵은 20260804 부분 supersede — 무상태는 읽기 실패 폴백 전담) | [20260728_visual-extend-stateless-no-linewise-rounding.md](references/20260728_visual-extend-stateless-no-linewise-rounding.md) |
| 07-28 | switchSelectionWise 반올림 | v→V는 포커스 끝만 반올림, V→v는 역연산 없어 nil 스킵 (20260804 부분 supersede — 앵커 반올림·조건부 V→v, 현행 시퀀스는 폴백) | [20260728_visual-switch-wise-focus-end-rounding.md](references/20260728_visual-switch-wise-focus-end-rounding.md) |
| 07-28 | Visual collapse는 ← 1타 단일화 | clearSelection이 collapse 전담, .selection yank는 Cmd-C만 | [20260728_visual-clear-selection-collapse-left.md](references/20260728_visual-clear-selection-collapse-left.md) |
| 08-04 | Visual 후진은 키보드 재앵커 | 접고 재확장(side 모델) — 후진형은 원점 이동 없음, 크로싱은 수용 엣지, AX 쓰기 기각 (접두는 08-05 단축으로 부분 supersede) | [20260804_visual-backward-keyboard-reanchor.md](references/20260804_visual-backward-keyboard-reanchor.md) |
| 08-04 | 앵커 상태는 게시 큐 협력자 | PasteWiseResolver 동형 주입 — 앵커·wise·side·pid·원캐럿, 수립은 진입 게시 직전 읽기 | [20260804_visual-anchor-state-collaborator.md](references/20260804_visual-anchor-state-collaborator.md) |
| 08-04 | 앵커 무효화는 읽기 자가 검증 | 앵커 쪽 끝+pid 비교, 전용 신호 없음 — 헛실패 방향이 현행 강등이라 안전 | [20260804_visual-anchor-read-self-validation.md](references/20260804_visual-anchor-read-self-validation.md) |
| 08-04 | V→v는 조건부 지원 | 원캐럿+줄 거리 다 알 때만 재선택(위치 상대), 모르면 현행 nil 유지 | [20260804_visual-switch-charwise-conditional.md](references/20260804_visual-switch-charwise-conditional.md) |
| 08-04 | V 세션 charwise 모션은 스킵 | wise 알면 h l w b e 0 ^ $ 무게시(.skipped) — Vim 범위 무변화가 정확, desync는 무해 no-op | [20260804_visual-linewise-motion-range-noop.md](references/20260804_visual-linewise-motion-range-noop.md) |
| 08-05 | 정확화 그룹 한정 스트로크 페이싱 | refined 다타 그룹만 스트로크 사이 5ms(Notion 버스트 드롭 실측) — 스크롤·카운트·폴백은 타이밍까지 현행 (범위는 20260806 paste 추가로 부분 supersede) | [20260805_visual-refined-group-stroke-pacing.md](references/20260805_visual-refined-group-stroke-pacing.md) |
| 08-05 | 재앵커 접두는 collapse 1타 | `←,→`·`←,↓` → `→`(선택 존재 시 동치, 코드 경로 보장) — 깨지는 앱 발견 시 2타 복귀 | [20260805_reanchor-prefix-collapse-shortcut.md](references/20260805_reanchor-prefix-collapse-shortcut.md) |

### 실행 계층 — AX 어댑터

| 결정 | 문서 |
|---|---|
| AX 는 위치·범위만 쓰고 명령은 위임 — 쓰기 → 게시 순서와 되읽어 검증 | [20260809_ax-writes-position-delegates-commands.md](references/20260809_ax-writes-position-delegates-commands.md) |
| AX 오프셋은 캐럿 모델·논리 줄, 표가 침묵하면 Vim 정확값 | [20260810_ax-offset-semantics-caret-model-vim-exact.md](references/20260810_ax-offset-semantics-caret-model-vim-exact.md) |
| AX Visual 세션은 진입 시 경로 고정 — 세션 중 무상태 폴백 금지 | [20260810_ax-visual-session-path-pinned-no-stateless-fallback.md](references/20260810_ax-visual-session-path-pinned-no-stateless-fallback.md) |
| AX 쓰기 실패는 화이트리스트 분류·폴백 없음·`.success` 외 중단 | [20260813_ax-write-failure-whitelist-no-fallback-axes.md](references/20260813_ax-write-failure-whitelist-no-fallback-axes.md) |

### 실행 계층 — auto 전략·프로브·force-text (M5 D2 설계)

| Date | Title | 요약 | Reference |
|---|---|---|---|
| 08-13 | `auto` 파싱은 D2에서 | PR-E 배정을 앞당김 — auto 프로브의 유일 소비자가 D2라 파싱 없이는 opt-in 도그푸딩 불가 | [20260813_auto-parsing-in-d2.md](references/20260813_auto-parsing-in-d2.md) |
| 08-13 | 번들 기본 auto 전환은 D2 마지막 단계 | opt-in 도그푸딩 게이트 → 별도 커밋 전환(문제 시 전환만 철회) — `defaultStrategy` 단일 상수, `.empty` 센티널은 keyboard 유지 | [20260813_bundled-default-strategy-auto-flip-gated.md](references/20260813_bundled-default-strategy-auto-flip-gated.md) |
| 08-13 | auto 프로브 — 비동기 캐시, pid 수명 | 별도 협력자 + 전용 큐, 판정 캐시 키 = pid(재시작 = 재프로브, 번들ID/pid 이원 캐시 경합 봉쇄), 트리거는 첫 vim 키 디스패치, 실효 전략은 콜백에서 순수 함수로 접어 DispatchContext 탑재 | [20260813_auto-probe-async-cached-verdict-pid-lifetime.md](references/20260813_auto-probe-async-cached-verdict-pid-lifetime.md) |
| 08-13 | 거짓말 감지 — 읽기·settable 실증 | default-deny 계층(거부 목록→요소 실증→읽기+`IsAttributeSettable`) — 값 변경 왕복 제외(무결성 비용, "판별력 0" 근거는 철회), visible 제외, 선택 진실성 축은 런타임 검출 (신호 3종 전제는 20260818 기하 신호로 부분 supersede) | [20260813_ax-lie-detection-read-attestation-settable.md](references/20260813_ax-lie-detection-read-attestation-settable.md) |
| 08-13 | auto trusted 런타임 강등 + 관측 | `.axUnavailable` 연속 N(잠정 3)이면 pid 수명 강등(무로그 죽은 키 봉쇄 — 검토 3건 수렴), verify 불일치는 관측만(오강등 방지), 관측 3종 + 메뉴바 판정 표시(레벨은 20260814 `.notice` 승격), 프로파일 명시 권고 안내는 PR-E 문서 | [20260813_auto-trusted-runtime-demotion-and-observability.md](references/20260813_auto-trusted-runtime-demotion-and-observability.md) |
| 08-13 | AX 신뢰 거부 목록 | 코드 상수 `{notion.id}` — 등재 기준은 "신호가 못 잡음이 실측된 거짓말", auto에만 적용(명시 accessibility가 이김 + override `.info`), YAML 비노출 (계층 1 단일 목록 전제는 20260818 브라우저 클래스로 부분 supersede) | [20260813_ax-trust-deny-list-code-constant.md](references/20260813_ax-trust-deny-list-code-constant.md) |
| 08-13 | force-text — 자동 폴백 없음·치환은 keyboard 쪽만 | 20260712 유지 확인 + `keyboard_family: key_mapping\|force_text`(snake_case) — 실효 family 치환은 걸러내기·매퍼·위임분만, `usesAXWrite`·AX 강등은 원본 family(AX로 새면 비텍스트에 AX 쓰기) | [20260813_force-text-keyboard-family-substitution.md](references/20260813_force-text-keyboard-family-substitution.md) |
| 08-13 | AX Visual `.selection` 편집 위임 가드 | `Cmd-X`/`Cmd-C` 위임 직전 선택 재검증 1회(기존 술어 재사용) — 앱의 범위 재정규화 위 파괴 경로 봉쇄, "다음 Visual 액션 검증"이 파괴 단계 앞에서만 비던 구멍 | [20260813_visual-selection-edit-pre-delegation-guard.md](references/20260813_visual-selection-edit-pre-delegation-guard.md) |
| 08-13 | Electron 트리 기상 채택 — pid당 1회 | `AXManualAccessibility=true` + 유계 재시도, 첫 vim 키 앱에만(비례성) — 기존 "Slack·VS Code 미노출"은 수면 상태 측정(순환 반증), 기상 Slack은 왕복 10/10 "AX 신뢰 가능" (트리거·재시도는 20260814 부분 supersede) | [20260813_electron-tree-wake-on-probe-failure.md](references/20260813_electron-tree-wake-on-probe-failure.md) |
| 08-14 | 메뉴 판정 pid는 게이트 비자신 짝 | `lastNonSelfProcessID` — 번들과 한 짝 갱신(가드 앞·시드 단일 조회), 메뉴 열림의 자기 pid 오표시 봉쇄, 디스패치 경로는 계속 리졸버 pid | [20260814_menu-verdict-pid-from-gate-non-self-pair.md](references/20260814_menu-verdict-pid-from-gate-non-self-pair.md) |
| 08-14 | Visual 가드 불일치 로그는 상시 관측 | 재검토 조건("가드 불일치가 잦으면 수렴 폴링 재검토")의 판정 데이터 — 릴리스 도그푸딩에서 회수 가능해야 해 illegalArgument 전례 적용, 읽기 실패 스킵은 DEBUG 유지 (레벨은 같은 날 `.notice` 승격으로 부분 supersede) | [20260814_visual-guard-mismatch-log-info.md](references/20260814_visual-guard-mismatch-log-info.md) |
| 08-14 | 프로브 기상은 콜드 형태 실패 전반 + 백오프 | 도그푸딩 실측 — Chromium auto-disable은 "요소는 보이는데 읽기만 콜드"인 반콜드로 나타나 기존 트리거(요소 실증 한정)로는 기상 불발·프로브 2회 연속 탈락. 기상 실행은 예산 4회·200/400/800/1600ms 백오프 | [20260814_probe-wake-on-cold-form-and-backoff.md](references/20260814_probe-wake-on-cold-form-and-backoff.md) |
| 08-14 | 사후 판독 관측은 `.notice` + 프로브 완료 로그 | macOS는 `.info`를 영속하지 않음이 실측됨(도그푸딩 하루치 증발) — 관측 세트 전부 `.notice` 승격(Bool+번들 ID뿐이라 무해, 지원 흐름 겸용), untrusted 프로브 완료는 신호 Bool 4종+기상+재프로브 횟수 1줄 | [20260814_observation-notice-promotion-and-probe-completion-log.md](references/20260814_observation-notice-promotion-and-probe-completion-log.md) |
| 08-18 | 브라우저 클래스는 auto 불신 — 계층 1 동적 축 | https 핸들러 등록 앱(LaunchServices)은 AX 접촉 없이 untrusted(`.browser` 종단, 명시 accessibility가 이김) — pid 판정이 브라우저의 URL바/웹 콘텐츠 이질성을 못 담음이 실측(Arc URL바 trusted → Docs 조용한 거짓말), per-element는 PR-E 이월 | [20260818_browser-class-auto-untrusted.md](references/20260818_browser-class-auto-untrusted.md) |
| 08-18 | 숨은 입력은 기하로 걸러냄 — `AXSize` 짧은 변 <4pt | 프로브 신호 5종(요소·기하·읽기·settable), `.geometry` 탈락은 확정 답변(재시도·기상 없음) — Docs 숨은 contenteditable 625×1pt가 신호 3종·안전망 2겹 전부 통과함이 실측, VS Code(800×23, 정직)는 무영향 | [20260818_hidden-input-geometry-signal.md](references/20260818_hidden-input-geometry-signal.md) |

### 수용 엣지 — 도그푸딩 실측 (대부분 M4 프로파일·M5 AX가 해소 예정)

| Date | Title | 요약 | Reference |
|---|---|---|---|
| 07-26 | Shift 새어 들어감 종결 | 이벤트 flags 명시 대입으로 충분 — 전역 채널 기각, 재발 시 재개 | [20260726_shift-leak-event-flags-sufficient.md](references/20260726_shift-leak-event-flags-sufficient.md) |
| 07-26 | 탭 들여쓰기 ^·I 엣지 | Chromium 계열 퇴행 수용 — 고정 시퀀스 부재, M5 AX 해소 | [20260726_tab-indent-first-nonblank-chromium-edge.md](references/20260726_tab-indent-first-nonblank-chromium-edge.md) |
| 07-26 | undo 단위 실측 — u=Cmd-Z 유지 | 합성 시퀀스는 1 undo 단위 실증, change만 분리 수용 | [20260726_undo-unit-cmdz-policy.md](references/20260726_undo-unit-cmdz-policy.md) |
| 07-27 | Notion Shift-Cmd-↑/↓ 충돌 수용 | 블록 이동 충돌로 6조합 파괴적 오동작 — M4 프로파일이 해소 | [20260727_notion-cmd-shift-vertical-conflict.md](references/20260727_notion-cmd-shift-vertical-conflict.md) |
| 07-28 | linewise 시각 줄 엣지 | 소프트 랩에서 dd/cc가 화면 행 단위 — keyboard 경로 한정으로 유효(AX 경로는 20260808 논리 줄로 부분 supersede) | [20260728_linewise-visual-line-wrap-accepted-edge.md](references/20260728_linewise-visual-line-wrap-accepted-edge.md) |
| 07-28 | charwise Visual 후진 원점 이동 | 진입 Shift-→가 원점을 P+1로 — vb·vh 빈 선택 (수용 결정은 20260804 재앵커로 부분 supersede — 읽기 실패 폴백만 잔존) | [20260728_visual-charwise-backward-origin-shift.md](references/20260728_visual-charwise-backward-origin-shift.md) |
| 08-06 | Slack 스크롤 화살표 컴포저 이탈 수용 | `↑` 포화 후 메시지 선택 이동은 Slack 네이티브 동작 — 코드 특례 없음, 아프면 사용자 프로파일 몫 | [20260806_slack-scroll-arrow-composer-escape-accepted.md](references/20260806_slack-scroll-arrow-composer-escape-accepted.md) |
| 08-08 | 마지막 줄 linewise `p`는 `P`로 퇴행 | `→` 문서 끝 포화 + 멱등 보정자의 교환(훼손 대신 위치 오차) — `ddp`에서 재현, keyboard 경로에선 미해소·D1b `.paste` 하이브리드가 포화 자체를 없앤다 | [20260808_last-line-linewise-paste-degrades-to-P.md](references/20260808_last-line-linewise-paste-degrades-to-P.md) |

### 전략 디스패치·요소 리졸버

| Date | Title | 요약 | Reference |
|---|---|---|---|
| 07-12 | AX/Keyboard 전략 디스패치 | 앱별 프로파일 + AX 자동 감지로 전략 선택, force-text는 명시 전용 | [20260712_ax-keyboard-strategy-dispatch.md](references/20260712_ax-keyboard-strategy-dispatch.md) |
| 08-01 | TextField 전용 편집 시퀀스 폐기 | .textField도 TextArea 시퀀스 — 전용 분기는 role 오보고 시 개악 | [20260801_textfield-edit-sequences-scrapped.md](references/20260801_textfield-edit-sequences-scrapped.md) |
| 08-01 | 리졸버 폴백은 .textArea | AX 실패·타임아웃·미지 role은 전부 .textArea — 걸러내기는 확실할 때만 | [20260801_resolver-fallback-defaults-to-text-area.md](references/20260801_resolver-fallback-defaults-to-text-area.md) |
| 08-01 | 계열 판별자는 AXSelectedTextRange 노출 | role 화이트리스트 붕괴(실측) — 속성 이름 목록만 유효, role은 Area/Field 구분만 | [20260801_element-family-classification-table.md](references/20260801_element-family-classification-table.md) |
| 08-01 | focusedRole 캐시 — AX는 메인 밖 | 읽기는 전용 큐 50ms(3ms 캡은 콜드 6/6 실패), 계열은 키 입력 시점 스냅샷 | [20260801_focused-role-cache-shape.md](references/20260801_focused-role-cache-shape.md) |
| 08-01 | 앱 전환 직후는 미확정 창 | 레이스 실증 — 4번째 케이스 .unresolved, 걸러내기는 nonText와 같은 편 | [20260801_unresolved-window-after-app-switch.md](references/20260801_unresolved-window-after-app-switch.md) |
| 08-01 | 캐시 충분성 1차 확정 | 라이브 AX 읽기 필요 케이스 없음 — 갱신 2경로 실측, M5에서 재확인 | [20260801_cache-only-callback-confirmed-sufficient.md](references/20260801_cache-only-callback-confirmed-sufficient.md) |
| 08-01 | 비텍스트 걸러내기 범위 | .nonText 스킵은 편집·Visual·명령 위임만 — move·scroll 유지, 게이트는 어댑터 1곳 | [20260801_non-text-filter-keeps-motion-and-scroll.md](references/20260801_non-text-filter-keeps-motion-and-scroll.md) |
| 08-02 | 디스패치 경로 AX 읽기 형태 | 게시 큐 위 lazy 읽기(콜백·메인 무접촉 유지), 창 프리미티브(AXValue 전체 금지), 실패는 무상태 폴백 | [20260802_dispatch-read-on-posting-queue.md](references/20260802_dispatch-read-on-posting-queue.md) |
| 08-02 | AX 타임아웃 50ms 단일 상수 | 3ms 캡 supersede(웜 Notion 16ms 실측) — 탭을 지키는 건 캡 값이 아니라 배치, 실패 반환 캡+2ms 바운드 확인 | [20260802_ax-read-timeout-50ms-supersedes-3ms.md](references/20260802_ax-read-timeout-50ms-supersedes-3ms.md) |
| 08-02 | 캐럿 주변 읽기 API 모양 | `FocusedText` 4필드(`windowRange` 필수), 창 ±256 고정, pid 출처는 리졸버(게이트 아님), 실패는 액션 단위로 기억되는 단일 nil | [20260802_focused-text-read-api-shape.md](references/20260802_focused-text-read-api-shape.md) |
| 08-02 | 읽기 소비는 매퍼 술어 2함수 | `keyStrokes`에 text를 넣지 않는다(nil 의미 중첩·classify 3프로브·사유 모르는 자리의 로그) — `consultsFocusedText`/`collapsesToNothing`이 값을 받고, cw 리타깃은 시퀀스와 같은 함수를 공유 | [20260802_read-consumption-via-mapper-predicates.md](references/20260802_read-consumption-via-mapper-predicates.md) |
| 08-02 | 0폭 포화 편집 억제 (엣지 5 해소) | 증명된 6종만 액션 통째 스킵(`.skipped` 재사용), 카운트 규칙 없음 — w·^·줄 경계·`.selection`은 각각 다른 이유로 보류 (charRight/문서 끝 행은 20260803 부분 supersede) | [20260802_empty-selection-edit-suppression.md](references/20260802_empty-selection-edit-suppression.md) |
| 08-03 | 재조립은 분기의 근거만 (레이스) | 읽기로 시퀀스를 고르되 스트로크 수는 정하지 않는다 — 낡은 읽기의 최악이 현행 동작을 넘지 않게, 오프셋 비례 스트로크 금지 | [20260803_refinement-branches-not-stroke-counts.md](references/20260803_refinement-branches-not-stroke-counts.md) |
| 08-03 | `keyStrokes(text:)` + 3-프로브 | 재조립이 시그니처를 바꾼다 — `collapsesToNothing` 접힘, 편집 전용 `classifyEdit`이 프로브 순서를 구조로 강제(텍스트→builtIn, builtIn은 text 미수신) | [20260803_edit-keystrokes-takes-focused-text.md](references/20260803_edit-keystrokes-takes-focused-text.md) |
| 08-03 | 경계 포화 정확화 표 (엣지 2·3·4·`^`) | 첫 줄 `dk`·첫 비공백 `^`는 무효 스킵, 마지막 단어 `dw`는 `e` 1타, 마지막 줄 `dgg`는 `cgg` 접두 재사용 — 읽기를 묻는 범위는 최소로만 확장 | [20260803_boundary-saturation-refinement-table.md](references/20260803_boundary-saturation-refinement-table.md) |
| 08-03 | 줄 끝 charwise = Vim 커서 모델 (엣지 1) | 줄 끝 `x`는 `Shift-←`로 마지막 글자 삭제(그 한 자리로 범위 한정), 빈 줄은 무효, 아니면 clamp — 문서 끝 억제를 덮어씀. 유일하게 "현행 이하"가 아닌 재조립 (모션 밖 확대 금지 한정은 20260803 단어 어휘로 부분 완화) | [20260803_line-end-charwise-vim-cursor-model.md](references/20260803_line-end-charwise-vim-cursor-model.md) |
| 08-03 | 소프트 랩은 창 읽기로 해소 불가 | 증명 실패(랩 문단 > 창 반경)·중단 불가 원자 그룹·낡은 오프셋 셋 — 수용 엣지 유지, `dd`·`dj`는 읽기 0건. 단락 바인딩 실측이 재개 조건 | [20260803_soft-wrap-linewise-not-resolved-by-window-read.md](references/20260803_soft-wrap-linewise-not-resolved-by-window-read.md) |
| 08-03 | 단어 질의는 로컬 술어 (오프셋 없음) | Vim 런 4클래스(blank/keyword/punctuation/other, 개행은 종결자) + 캐럿 ±1자 술어 3종 — 오프셋을 안 쓰니 `Opt-→` 정합·잘린 단어 난점이 소멸 | [20260803_word-run-local-predicates-no-offsets.md](references/20260803_word-run-local-predicates-no-offsets.md) |
| 08-03 | `iw`·`cw` 재조립은 상수 1타 | 스트로크 수 원칙 예외 없이 유지 — 1자 런/런 끝만 1타로 정확화, 낡은 읽기 최악이 현행보다 작아지고 원자 그룹도 4타→2타. `cw`와 진짜 `ce`·`de`는 리타깃 플래그로 갈림 | [20260803_constant-stroke-word-refinement.md](references/20260803_constant-stroke-word-refinement.md) |
| 08-03 | 줄 끝 커서 모델을 `iw`·`cw`로 완화 | 줄 끝 = 커서가 마지막 글자 위 — `iw`는 `Shift-Opt-←`(키워드 한정), `cw`는 `Shift-←`. 완화가 단어 어휘 안에서 닫히는 것이 근거(모션은 캐럿 모델 유지) | [20260803_line-end-cursor-model-for-word-objects.md](references/20260803_line-end-cursor-model-for-word-objects.md) |
| 08-06 | 뷰포트 줄 수는 `AXLineForIndex` 차 | visible 양 끝 표시 줄 번호 차 — 화살표 단위와 일치(소프트 랩 정확, 개행 세기는 6× 과소 기각), 문서 전체 가시는 오보 가드(`provenViewport`)로 폴백 | [20260806_viewport-lines-via-line-for-index.md](references/20260806_viewport-lines-via-line-for-index.md) |
| 08-06 | 뷰포트 스냅샷은 execute당 1회 | "액션마다 새로" 계약의 명시적 이탈 — 뷰포트 높이는 버스트 불변, 액션별 재읽기는 이득 0에 최악 33×50ms | [20260806_viewport-snapshot-per-execute.md](references/20260806_viewport-snapshot-per-execute.md) |
