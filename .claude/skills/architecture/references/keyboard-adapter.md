---
last-verified: 2026-12-14
paths:
  - VimAction/KeyboardAdapter.swift
  - VimAction/MotionKeyMapper.swift
  - VimAction/EditKeyMapper.swift
  - VimAction/CommandKeyMapper.swift
---

# Keyboard 어댑터

Keyboard 전략은 앱이 이미 아는 키만 합성하므로 어디서나 동작하는 폴백이다. 단 표준 텍스트 키바인딩을 전제하므로, Opt-화살표 콤보가 표준과 다르게 동작하는 앱(TextEdit 등에서 관찰)에서는 모션이 어긋나고 그 대응은 AX 어댑터나 프로파일 재정의의 몫이다. 위험 축 셋(요소 오보고·레이아웃·낡은 읽기)을 각각 default-deny 걸러내기·행동 검사 치환·"분기 근거로만 읽기"로 막는다.

디스패치에서의 위치는 [strategy-dispatch.md](strategy-dispatch.md), 읽기 프리미티브와 파생 질의는 [focus-and-dispatch-reads.md](focus-and-dispatch-reads.md), AX 하이브리드의 위임분 착지는 [ax-adapter.md](ax-adapter.md), 프로파일 재정의 전파는 [profiles-and-config.md](profiles-and-config.md), 청크 게시·중단 래치·원자 그룹은 [reentrancy-and-safety.md](reentrancy-and-safety.md), Visual 세션은 [keyboard-adapter-visual.md](keyboard-adapter-visual.md) 에 있다.

## 흐름

```mermaid
flowchart TD
    A["VimAction"] --> F["beginSelection 이면<br/>세션 wise·세션 경로 망각"]
    F --> D{"actions: disable?"}
    D -->|예| DP[".disabledByProfile"]
    D -->|아니오| G{"걸러내기 게이트<br/>(effectiveFamily)"}
    G -->|걸림| U[".unsupported"]
    G --> L{"레이아웃 게이트<br/>필요 문자를 역조회할 수 있나"}
    L -->|못 함| LB[".layoutBlocked"]
    L --> AX{"usesAXWrite?<br/>(원본 family)"}
    AX -->|예| AXP["AX 쓰기 — ax-adapter.md"]
    AX -->|아니오| M["매퍼 4종 → [KeyStroke]"]
    AXP -.->|unproven 위임| M
    M --> P["게시 직전 키코드 치환<br/>CGEvent 쌍 · flags 명시 대입"]
    P --> Q["청크·페이싱 게시"]
```

## 요소 계열과 걸러내기

- `ElementFamily` 는 `.textArea` / `.textField` / `.nonText` / `.unresolved` 넷이고 리졸버가 보고한다. `.unresolved` 는 앱 전환 직후 첫 읽기가 아직 착지하지 않은 상태로, 폴백 `.textArea` 와 별개 값이다
- 계열은 시퀀스를 다변화하지 않고 걸러낼지만 정한다. `.textField` 는 편집·Visual·붙여넣기·undo 에서 `.textArea` 와 같은 시퀀스다

> **why:** 단일행 필드에서는 같은 시퀀스가 자연 수렴한다. 전용 분기를 두면 role 오보고 때 실패 방향이 비대칭으로 나쁘다.

걸러내기 표 — 계열이 실제로 가르는 전부다:

| 액션 | `.textArea` | `.textField` | `.nonText` | `.unresolved` |
|---|---|---|---|---|
| `.move` · `.scroll` | 게시 | 게시 | **게시** | **게시** |
| `.edit` · Visual 4종 · `.paste` · `.undo` · `.redo` | 게시 | 게시 | `nil` 스킵 | `nil` 스킵 |
| `.openLine` (`o`/`O`) | 게시 | **`nil` 스킵** | `nil` 스킵 | `nil` 스킵 |

- 엔진이 이미 키를 삼킨 뒤라 스킵은 완전 무동작이다
- 걸러내기 스킵은 `.unsupported` 로 집계되고, 요약 로그에 결정된 계열이 실려 "미구현"과 "의도적 걸러내기"가 갈린다

> **why:** 위험 축은 "비텍스트인가"가 아니라 "앱이 이미 아는 명령인가"다 — Finder 에서 `p` 는 파일 붙여넣기이고 화살표는 무해·유용하다. `.unresolved` 가 `.nonText` 와 같은 열인 것은 모르는 동안 위험 어휘를 보류한다는 규칙이고, 모션·스크롤까지 막지 않는 것은 이 창이 앱을 옮길 때마다 열리기 때문이다 ([20260801_element-family-resolution.md](../../decisions/references/20260801_element-family-resolution.md)).

### force-text

- 계열은 둘이다: key-mapping(리졸버를 참조하는 요소 인식, 기본값)과 force-text(항상 TextArea 시퀀스)
- force-text 는 프로파일의 `keyboard_family: force_text` 명시 선택 전용이다. 자동 감지·자동 폴백은 없다
- 구현은 실효 계열 치환이다. `mapping` 진입부의 로컬 `effectiveFamily` 가 keyboard 실행 쪽(걸러내기 게이트·매퍼 호출·매퍼 내부 `.nonText` 봉쇄·하이브리드 위임분 진입점)에만 흐른다
- `usesAXWrite` 와 AX 분기의 계열 판정은 원본 family 다. 치환이 AX 로 새면 비텍스트 요소에 AX 쓰기가 나가고 `.unresolved` 창이 뚫린다
- AX 강등·`unproven` 위임이 낳는 keyboard 실행은 같은 `mapping` 호출 안의 순차 낙하라 치환을 자연히 승계한다(회귀 테스트 `KeyboardAdapterForceTextAXTests`). execute 요약 로그의 계열 표기는 감사 목적으로 원본이다

> **why:** force-text 를 자동으로 고르지 않는 것은 그것이 비텍스트 걸러내기(Finder `dd` 를 막는 층)를 버리기 때문이다 — 자동 선택은 리졸버 오보 1건을 파괴 시퀀스로 승격하고, 도그푸딩 전 기간에 필요했던 사례는 0건이다. 전략(AX/keyboard)과 계열(요소 인식/우회)은 별개 축이라 `strategy` 값이 아니라 `keyboard_family` 필드다.

## 게이트 위치와 비-QWERTY

- 걸러내기 게이트는 `KeyboardAdapter.mapping(for:family:)` 최상단 한 곳이고 매퍼가 아니다. 매퍼 쪽에는 `.nonText → nil` 봉쇄만 남는다
- `actions:` disable·걸러내기·레이아웃 게이트는 부수효과(`recordEdit`·클립보드 선읽기)보다 앞이다. 세션 wise·세션 경로 망각은 기록이 아니라 그보다도 앞이다

> **why:** 게이트가 매퍼면 세 부수효과를 앞설 수 없다 — `.move` 는 family 무관이 계약이고, `.edit` 은 게시 확정 때 `recordEdit` 이 wise 를 기억해 게시하지 않을 편집이 `p` 를 오염시키고, `.paste` 는 매퍼 전에 클립보드를 읽어 걸러내기가 "텍스트 없음"(`.skipped`)으로 오집계된다.

- `KeyTranslator` 가 레이아웃 캐시를 채울 때마다 키코드 `kVK_ANSI_Z/X/C/V` 의 행동 검사(번역 결과가 기대 문자인가 — 레이아웃 ID 화이트리스트 아님)로 `hasQwertyCommandKeys` 를, 키코드 0~50 역조회로 `z/x/c/v` 를 내는 실제 키코드를 둘째 잠금 상자 `commandKeyCodes` 에 캐시한다. 두 값은 갱신 트리거·생명주기가 같아 어긋날 창이 없다
- 문자 명령 키를 합성하는 액션(`.edit`·`.paste`·`.undo`·`.redo`)은 액션마다 레이아웃 상태를 한 번 읽는다. QWERTY 면 통과, 비-QWERTY 면 게시 직전 논리 ANSI 키코드 6/7/8/9 를 역조회 키코드로 치환한다(플래그 보존)
- 역조회에 없는 문자가 필요하면 보류한다(`Mapping.layoutBlocked` — AZERTY 에서 `Cmd-Z` 가 `Cmd-W` 로 나가는 데이터 손실 축의 최후 방어선)
- 매퍼는 ANSI 상수를 논리 키코드로 낸다(매퍼 순수성·골든 무변경). 화살표·Return 만 쓰는 액션은 이 축을 지나지 않는다 ([20260806_non-qwerty-command-key-handling.md](../../decisions/references/20260806_non-qwerty-command-key-handling.md))

## 매퍼 공통 계약

- 키 시퀀스는 네 순수 매퍼(`MotionKeyMapper`·`EditKeyMapper`·`VisualKeyMapper`·`CommandKeyMapper`)가 만들고, 어댑터가 `[KeyStroke]` 를 CGEvent 쌍으로 바꿔 게시한다
- CGEvent 변환은 액션 단위 all-or-nothing 이다. 스트로크 하나라도 생성에 실패하면 액션 전체를 버리고 error 로그를 남긴다(부분 시퀀스는 파괴적)
- 합성 이벤트는 keyDown·keyUp 모두 flags 를 명시 대입한다(빈 flags 포함). 소스 nil 이벤트의 기본 flags 는 실행 시점의 물리 modifier 라 대입이 없으면 새어 들어간다

| 스킵 | 뜻 | 집계 |
|---|---|---|
| 매퍼 `nil` | 미지원 | `.unsupported` + 요약 DEBUG 로그 |
| `.skipped` | 지원하지만 이번 입력에는 게시할 것이 없다 | 사유를 아는 자리의 자체 로그 |
| `.layoutBlocked` | 비-QWERTY 보류 | 별도 요약 |
| `.disabledByProfile` | 프로파일 disable | 별도 요약 |

- 넷이 섞이면 심사자가 구현된 어휘를 미구현으로, 사용자 설정을 버그로 읽는다
- 편집과 Visual 은 분류 프로브가 셋이다(모션·명령은 둘). `classifyEdit`/`classifyVisual` 이 ① 정확화 입력을 넘긴 호출 → ② 정확화 프로브(입력 없이 재조회, 값이 나오면 `.skipped`) → ③ builtIn 프로브(`profile: .empty`, 정확화 입력 없음) 순서로 묻는다
- 그 순서는 구조가 강제한다. 정확화 입력을 받는 자리는 각 함수 안 한 곳뿐이고, `VisualKeyMapper.keyStrokes(...anchor:)` 의 `anchor` 는 기본값이 없어 호출부가 상태를 빠뜨리면 컴파일이 실패한다

> **why:** 매퍼가 읽기를 받으면서 `nil` 이 "미지원"과 "정확화가 증명한 무게시" 두 뜻을 갖는다. 순서가 어긋나면 정확화 결과가 `.unsupported` 로 오집계된다.

## 모션 매퍼 — `MotionKeyMapper`

- 배열 반환이 계약이다. 모션 1개를 N타 조합으로 늘리는 것이 테이블 원소 교체로 된다
- 캐럿 모델이라 프리미티브가 없는 곳은 조합·수렴이다: `w` = `Opt-→,Opt-→,Opt-←`, `^`·`I` = `Cmd-←,Opt-→,Opt-←`, append 계열은 `l`·`$` 와 자연 수렴
- `selectionStrokes(for:)` 는 모션 매핑에 `.maskShift` 를 얹은 것이고 편집의 선택과 Visual 확장이 그대로 재사용한다. 모션 매핑 개선이 편집·Visual 에 동시에 전파된다
- 수용 엣지: 탭 들여쓰기 줄의 `^`·`I` 는 Chromium 계열에서 `0` 으로 퇴행한다(원인과 기각 대안은 `.lineFirstNonBlank` 주석). Chromium 브라우저는 auto 에서 항상 keyboard 경로라 실사용에 남는다

## 편집 매퍼 — `EditKeyMapper`

- 모든 편집은 한 형태다: 범위를 Shift+모션으로 선택한 뒤 오퍼레이터 1타(delete·change = `Cmd-X`, yank = `Cmd-C` + `←` collapse). 모션별 특례는 `cw`→`ce` 하나다
- linewise 반올림은 오퍼레이터별이다(delete/yank 는 개행 포함, change 는 줄 유지). 문서 끝에서는 빈 줄 1개가 남는다
- `iw` 무상태 시퀀스는 3타(`Opt-→,Opt-←` 후 `Shift-Opt-→`)다. 읽기가 성공하면 아래 정확화 표가 갈라내고, 남는 무상태 엣지는 2자 이상의 공백·구두점 런뿐이다
- `.selection`(Visual `d`/`y`/`c`)은 선택 스트로크 없이 오퍼레이터 1타이고 계열 분기 밖이다. yank 도 `←` 를 붙이지 않는다 — collapse 는 뒤따르는 `clearSelection` 이 전담한다
- 단일 청크(≤8타) 편집 그룹은 스트로크 사이 5ms 페이싱이다(`editGroupPaced`). 카운트 버스트(`500x` = 501타 단일 그룹)와 하이브리드 위임분(`[Cmd-X]`/`[Cmd-C, ←]`)은 무페이싱이다

> **why:** 오퍼레이터와 yank collapse `←` 의 의미가 선행 스트로크의 착지에 의존한다. Notion 0간격 버스트에서 선택이 착지하기 전의 `Cmd-C` 가 "선택 없는 `Cmd-C` = 블록 전체 복사" 로 터졌다(`y$` 실측 — `D`/`C` 의 `Cmd-X` 는 같은 축이 파괴적). 하이브리드 위임분은 접두가 AX 쓰기 + 되읽어 검증이라 이 축이 없다 ([20260831_stroke-pacing-scope.md](../../decisions/references/20260831_stroke-pacing-scope.md)).

### 정확화 표

읽기가 증명하면 시퀀스가 갈리고, 증명하지 못하면 무상태 시퀀스가 그대로 나간다.

| 모션 / 범위 | 증명된 조건 | 결과 |
|---|---|---|
| `charRight` | 줄 끝 & 줄에 글자 있음 | `Shift-←` 1타 — **엣지 1** |
| `charRight` / `charLeft` | 남은 글자 `r < count` | `Shift-→ × r` / `Shift-← × r` |
| `wordForward` | 캐럿 뒤 단어 시작 없음 | `Shift-Opt-→` 1타(= `ce`), 카운트 무관 — **엣지 3** |
| `.linewiseMotion(.lineUp, n)` | 위 줄 수 `< n` | 무효 — **엣지 2** |
| `.linewiseMotion(.documentStart)`, `op != .change` | 마지막 줄 | 접두를 `Cmd-→` 로 (= `cgg` 시퀀스) — **엣지 4** |
| `.textObject(.word(.inner))` | 캐럿 런이 1자 / 줄 끝 && 직전이 `keyword` | `Shift-→` 1타 / `Shift-Opt-←` 1타 |
| `wordEndForward`, `cw` 리타깃, `count == 1` | 캐럿이 런의 마지막 글자 / 줄 끝(문서 끝 포함) | `Shift-→` 1타 / `Shift-←` 1타 |
| 무효 (Vim no-op) | `charRight` 줄 끝 & 빈 줄 · `charLeft` 줄 시작(문서 시작 포함) · `wordEndForward` 문서 끝 · `wordBackward` 문서 시작 · `lineEnd`/`lineStart` 줄 끝/시작 · `lineFirstNonBlank` 캐럿이 첫 비공백 · `cw` 리타깃 빈 문서 | 스킵 |

- 전부 캐럿(`selection.length == 0`)일 때만 발동한다. 살아 있는 선택은 출발점을 증명할 수 없다
- 무효는 매퍼 `nil` → 어댑터 `.skipped` 이고 선택 스트로크도 나가지 않는다. 기본값이 "증명 못 함 = 현행 시퀀스"라 조용한 억제·조용한 재조립이 생기지 않는다
- `cw` 행의 판정은 시퀀스와 같은 `cw` 리타깃 함수를 거치고, 그 함수가 리타깃 여부까지 돌려준다. 진짜 `ce`·`de` 는 `cw` 행에 들어오지 않는다
- 줄 끝에서만 Vim 블록 커서 모델을 따른다: `charRight`(엣지 1)와 단어 어휘 `iw`·`cw`. 단어 어휘는 "커서가 놓인 대상"을 고르는 어휘라 모델 선택이 액션 안에서 닫히고, 모션은 계속 캐럿 모델이다
- `iw` 의 줄 끝만 `keyword` 한정인 것은 `Opt-←` 가 구두점을 건너뛰기 때문이다

> **why:** 모션까지 넓히지 않는 것은 모든 모션의 줄 끝 의미가 한 칸씩 밀려 캐럿 모델 위의 실행 계층을 다시 써야 하기 때문이다. 문서 끝도 줄 끝이라 `x`·`cw` 는 문서 끝에서도 동작한다(마지막 줄만 다른 규칙 금지) — 무효는 빈 줄·빈 문서뿐이다. 줄 끝 `iw` 를 `.invalid` 로 막는 안은 기각했다: `.invalid` 는 "Vim 에서 무효"만 뜻하는데 줄 끝 `diw` 는 Vim 에서 직전 단어를 지우는 유효한 명령이다.

> **why:** 재조립 결과는 위치 상대·현행의 부분집합·상수 1타 중 하나다. 오프셋 비례 스트로크가 없어 `execute` 사이의 낡은 읽기에서도 최악이 현행을 넘지 않고, 재조립이 현행보다 길어지지 않아 원자 그룹·청크 규칙에 새로 걸리는 것이 없다. 유일한 예외는 엣지 1 의 방향 반전(왼쪽 1글자, 명시 수용)이다 ([20260803_keyboard-refinement-stale-read-direction.md](../../decisions/references/20260803_keyboard-refinement-stale-read-direction.md)).

### 편집 수용 엣지

- 문서 경계 포화 엣지(줄 끝 `x` 의 줄 병합, 첫 줄 `dk` 의 아래 줄 삭제, 마지막 단어 `dw` 의 선택 반전, 마지막 줄 `dgg` 누락, 0폭 `Cmd-X`)는 정확화 표가 읽기 성공 경로에서만 해소한다. 읽기가 실패하는 앱(Slack·VS Code 는 항상)에는 남는다
- 소프트 랩 문단의 linewise(`dd`·`cc`·`yy`·`dj`·`dk`)는 화면 행 단위다. 정확화의 줄 판정도 논리 줄 기준이라 랩 문단 중간에서는 서지 않는다(놓치는 방향) ([20260803_keyboard-linewise-visual-lines-soft-wrap-accepted.md](../../decisions/references/20260803_keyboard-linewise-visual-lines-soft-wrap-accepted.md))
- Notion 은 `Shift-Cmd-↑/↓` 를 블록 이동에 할당해 `dG`·`cG`·`yG`·`dgg`·`cgg`·`ygg` 와 Visual `vgg`·`vG`·`Vgg`·`VG` 가 선택 대신 블록을 옮긴다(파괴적). 문서 끝까지 선택하는 다른 표준 키는 없다
- 이 충돌은 남아 있다 — Notion 은 auto 거부 목록이라 기본이 keyboard 경로이고, 번들 `notion.id.yaml` 은 `document_start`/`document_end` 를 재정의하지도 끄지도 않는다
- 사용자는 프로파일 `motions:` 에서 `document_start`·`document_end` 를 `disabled` 로 막을 수 있다. 그러면 `gg`/`G` 이동도 함께 꺼진다

## 명령 매퍼 — `CommandKeyMapper`

| 명령 | keyboard 시퀀스 | 비고 |
|---|---|---|
| `o` / `O` | `Cmd-→, Return` / `Cmd-←, Return, ↑` | `Return` 이 전송인 앱은 프로파일 `open_line` 재정의 몫 |
| charwise `p` / `P` | `→` + `Cmd-V`×n / `Cmd-V`×n | `p` 의 `→` 는 줄 끝이 증명되면 생략 |
| linewise `p` / `P` | `Cmd-→, →, Cmd-←` + `Cmd-V`×n / `Cmd-←` + `Cmd-V`×n | `p` 의 꼬리 `Cmd-←` 는 멱등 보정자 |
| `u` / `Ctrl-r` | `Cmd-Z` / `Shift-Cmd-Z` | 합성 편집의 undo 단위: [20260726_undo-unit-cmdz-policy.md](../../decisions/references/20260726_undo-unit-cmdz-policy.md) |
| 스크롤 | `↓`/`↑` × 줄 수 | 아래 사다리 |

- 앱이 아는 명령 키 하나에 위임하고, 우리가 조립하는 것은 위치 접두뿐이다. 접두는 전부 `MotionKeyMapper` 재사용이다
- keyboard 진입점은 AX 하이브리드 위임분 진입점(`openLineDelegatedStrokes`·`pasteDelegatedGroups` — 접두를 뺀 `Return`(+`O` 의 `↑`)·`Cmd-V`×count) 위에 접두를 얹는다. `appendsLine` 은 하이브리드의 `[Return, Cmd-V]` 합성이 켜지는 자리다
- 개행 헬퍼(`newLine`)는 옵셔널 반환이다. `nil` 이 "재정의 없음"과 "disable"을 뭉치므로 기본 `Return` 으로 fail-open 하지 않고, 판정은 `ResolvedProfile.newLineDisabled` 가 답한다

> **why:** "하이브리드가 갈아끼우는 것은 접두뿐"이라는 계약을 두 경로가 같은 함수를 지나는 것으로 강제한다. 갈라지면 `.textField` 게이트·`open_line`/`paste` 재정의가 한쪽에만 걸린다.

### 스크롤

- 위임할 네이티브 명령이 없어 이 매퍼에서 유일하게 명령 키를 쓰지 않는다 ([20260730_scroll-arrow-repetition.md](../../decisions/references/20260730_scroll-arrow-repetition.md))
- 반복 줄 수는 extent 별 사다리다: 프로파일 명시값 > AX 뷰포트 정확값 > 코드 상수 15/30
- 뷰포트는 별개 프리미티브 `ViewportReader` 가 읽는다. `AXVisibleCharacterRange` 양 끝의 `AXLineForIndex` 표시 줄 번호 차 + 1 이라 화살표가 걷는 시각 줄과 단위가 같고, 문서 전체 가시는 오보로 기각한다(`provenViewport`: `visible.length >= characterCount` → `nil`)
- 산식은 Vim 그대로다: half = 뷰포트/2, full = 뷰포트 − 2. AX 유래 값은 `min(max(1, n), 200)` 으로 클램프하고, 그룹은 무페이싱이다(드롭의 실패 방향이 "덜 스크롤"이라 무해)
- 명시값이 있으면 뷰포트를 묻지 않는다(`scrollConsultsViewport(extent:profile:)`). 번들 Notion 프로파일의 12/24 가 오보 앱의 이중 방어선이다
- `ViewportSnapshot` 은 lazy 이고 실패도 memo 하며 수명이 execute 당 1회다 — 뷰포트 높이는 버스트 불변이라 `FocusedTextSnapshot` 의 액션별 계약에서 의도적으로 이탈했다
- 읽기 실패·미노출(Slack·VS Code)·pid 없음은 현행 사다리(프로파일 → 상수)와 바이트 동일하게 폴백한다. 정확화가 `nil` 을 새로 만들지 않아 프로브는 둘 그대로다

> **why:** Slack 컴포저에서 `↑` 반복이 첫 줄에서 포화한 뒤 메시지 선택으로 넘어가는 것은 Slack 네이티브 동작이다(손으로 `↑` 를 눌러도 같다). 번들 Slack 프로파일에 `scroll: disabled` 를 넣으면 채널 본문 스크롤까지 잃어 넣지 않았고, 아프면 사용자 프로파일이 조절 경로다.

### 붙여넣기

- charwise `p` 의 `→` 생략은 읽기가 캐럿의 줄 끝을 증명할 때다(줄 끝 커서 모델 — `→` 가 다음 줄로 포화해 `xp` 가 글자를 넘긴다). 술어는 `pasteConsultsFocusedText`(charwise `p` 만 참)이고 증명 실패는 현행 접두다
- `.paste` 그룹은 페이싱 대상이다. 접두 다타 그룹이 버스트에서 드롭됐다
- 접두 조립 전체는 keyboard 경로 전담이다. AX 하이브리드에서는 AX 캐럿 접두가 그 자리를 대신하고, 줄 끝 접두 생략·꼬리 멱등 보정자는 keyboard 전담으로 남는다
- 붙여넣기 단위(wise)는 `PasteWiseResolver` 가 정한다 — 게시 직렬 큐가 단독 소유하는 상태 보유 협력자다
- 우선순위는 "우리가 아는 것 먼저"다. 클립보드를 쓰는 편집 전부가 게시 확정(`.groups`) 때 `NSPasteboard.changeCount` 와 함께 내용의 wise 를 기억하고(`recordEdit`), 붙여넣기 시점에 카운트가 정확히 1 늘었으면 그 기억을 쓴다
- 기록 표: `op ≠ change` 의 `.line`/`.linewiseMotion` = linewise, change 전 범위 = charwise, `.motion`/`.textObject` = charwise, 미지 범위 = 기록 안 함 ([20260806_paste-wise-resolution.md](../../decisions/references/20260806_paste-wise-resolution.md))
- `.selection`(Visual `d`/`y`/`c`)은 세션이 wise 를 정한다. 게시 확정된 `beginSelection(linewise:)`·`switchSelectionWise(linewise:)` 값을 `noteSelectionWise` 로 note 하고 `recordSelectionEdit()` 이 소비한다
- "begin = 리셋"은 `forgetSelectionWise` 가 게이트보다 앞에서, 게시 확정과 무관하게 복원한다. 걸러진 begin 은 note 를 못 남기므로 잊지 않으면 이전 세션 wise 로 오기록된다
- 그 밖은 순수 함수 `PasteWise(clipboardText:)` 의 끝 개행 휴리스틱 폴백이다(외부 복사 전담). 패스트보드 접근은 전부 `Clipboard`(주입 seam)가 맡고, 텍스트가 없으면 정직한 스킵이다

> **why:** 세션 wise 는 엔진 상태가 아니라 화면 진실을 추적한다. 스킵된 전환은 wise 도 안 바뀌어야 내용과 일치하고, AX 무관이라 폴백 경로에서도 동작한다.

수용 편차:

- charwise `p` 의 줄 끝 다음-줄-시작 붙여넣기는 읽기 실패 폴백에만 남는다
- 마지막 줄의 linewise `p` 는 `P` 로 퇴행한다(한 줄 위, 구조는 온전 — `→` 가 문서 끝에서 포화하고 꼬리 보정자가 훼손 대신 위치 오차를 고른 결과, `ddp` 에서 재현). keyboard 경로 전체(읽기가 되는 keyboard 전략 앱 포함)와 `.textField` 에 남고, AX 하이브리드만 `[Return, Cmd-V]` 합성으로 해소한다
- charwise `P` 는 살아 있는 선택을 덮어쓴다. `3p` 는 undo 3단위다. 소프트 랩 문단에서 `O` 는 빈 줄을 만들지 못한다

## 불변식·제약

- 읽기는 분기의 근거이지 스트로크 수의 근거가 아니다 — keyboard 경로 전용. 절대 오프셋 비례 스트로크 금지, 예외는 엣지 1 하나
- 매퍼는 순수하고 설정 어휘(`VimActionConfig`)를 모른다. ANSI 상수는 논리 키코드다
- "지원 ⟹ 빈 시퀀스 아님" — 네 매퍼 어디도 빈 배열을 반환하지 않는다. 게시할 것이 없으면 `nil`(정직한 스킵)이다
- 게이트는 부수효과보다 앞이고, 상태 기억(`recordEdit`·`noteSelectionWise`·Visual 앵커 갱신)은 게시 확정된 액션만 남긴다
- `force-text` 치환은 keyboard 실행 쪽에만 닿는다 — AX 경로의 계열 판정은 항상 원본 family 다
