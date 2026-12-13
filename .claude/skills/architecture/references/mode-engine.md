---
last-verified: 2026-12-13
paths:
  - Packages/VimActionCore/Sources/VimEngine
---

# 모드 엔진

## 흐름

```mermaid
flowchart LR
    Key["Key (정규화 입력)"] --> N{"Ctrl-[ → Esc 정규화"}
    N --> M{"mode"}
    M -->|insert| I["Esc 만 삼키고 Normal 로<br/>나머지는 passthrough"]
    M -->|normal| C1{"취소 판정"}
    M -->|visualChar / visualLine| C2{"취소 판정"}
    C1 -->|아님| S1["step: pending 을 한 키 진행"]
    C2 -->|아님| S2["visualStep"]
    S1 --> O["EngineOutput<br/>decision + actions"]
    S2 --> O
```

엔진은 `Packages/VimActionCore` 의 `VimEngine` 타깃이고 앱 타깃은 그 소비자다. 순수 Swift 모듈은 패키지를 늘리지 않고 이 패키지의 새 타깃으로 넣는다.

> **why:** import 격리는 패키지가 아니라 타깃 의존 선언이 정한다. 그래서 모듈별 패키지로 쪼개도 격리 이득은 없고 매니페스트·Xcode 연결만 반복된다.

## 타입

| 타입 | 책임 |
|---|---|
| `VimEngine` | `handle(_:) -> EngineOutput`. 상태는 `mode` 와 `pending: PendingCommand?` 둘뿐이다. 시작 모드는 `.insert` |
| `Key` | `base` + `modifiers`. 문자는 `Base.char(Character)`, 특수키만 케이스 |
| `VimAction` | 추상 동작. `move` / `edit(Operator, TextRange)` / selection 계열 / `openLine` / `paste` / `undo` / `redo` / `scroll` |
| `EngineOutput` | 이벤트 결정(`swallow` / `passthrough` / `replace`)과 액션 배열 |
| `PendingCommand` | 멀티키 커맨드의 부분 파스 상태. 슬롯 `count` / `op` / `opCount` / `prefix` 를 키가 채운다 |
| `Configuration` | 주입 설정. Normal 탈출 modifier 셋 |

- 어떤 키가 어떤 액션을 내는지의 전수는 `VimEngineTests` 의 픽스처와 `docs/KEYBINDINGS.md` 가 SSOT 다

> **why:** pending 을 커맨드별 케이스가 아니라 문법 슬롯으로 두어야 오퍼레이터·카운트·오브젝트가 조합 폭발 없이 늘어난다. 관련 결정: [20260714_multikey-command-grammar-builder.md](../../decisions/references/20260714_multikey-command-grammar-builder.md)

## Normal 처리 순서

1. **정규화** — `Ctrl-[` 정확 매치를 `.escape` 로 바꾼다. 모드 분기 앞이라 세 모드 공통이다 ([20260724_ctrl-bracket-escape-normalization.md](../../decisions/references/20260724_ctrl-bracket-escape-normalization.md))
2. **취소 판정** — `step` 보다 먼저 본다 ([20260717_cancellation-first-ordering-premise.md](../../decisions/references/20260717_cancellation-first-ordering-premise.md))
3. **`step`** — pending 을 이번 키로 한 스텝 진행한다. 결과는 extend(슬롯을 채우고 유지) / complete(액션 출력) / invalid(pending 과 키를 함께 버리는 no-op) 셋이다 ([20260712_pending-invalid-sequence-noop.md](../../decisions/references/20260712_pending-invalid-sequence-noop.md))

취소 판정:

| 입력 | pending 있음 | pending 없음 |
|---|---|---|
| Esc 정확 매치 | 폐기 + swallow | passthrough ([20260801_normal-esc-passthrough-when-empty.md](../../decisions/references/20260801_normal-esc-passthrough-when-empty.md)) |
| 탈출 modifier 콤보 | 폐기 + passthrough + Insert 전이 | passthrough + Insert 전이 |
| 매핑된 Ctrl 콤보 (`mappedComboKeys`) | 탈출이 아니다. `step` 으로 간다 | 같음 |

- 수식자가 붙은 Esc(`Cmd-Esc`)는 Esc 가 아니라 콤보 판정을 탄다
- 탈출 대상 modifier 는 `Configuration.normalModeEscapeModifiers` 로 주입한다. 기본은 `Cmd`·`Opt` 이고 `Ctrl` 은 없다 ([20260714_normal-mode-escape-modifiers.md](../../decisions/references/20260714_normal-mode-escape-modifiers.md))
- `mappedComboKeys` 는 `normalCtrlCombos` 의 키에서 파생한다. 새 modifier 매핑은 그 테이블에 넣으면 예외도 함께 맞춰진다 ([20260724_ctrl-combo-mapped-exception-cancellation.md](../../decisions/references/20260724_ctrl-combo-mapped-exception-cancellation.md))

`step` 안의 우선순위:

1. prefix 완결 (`g` 뒤의 `g`, `di`/`da` 뒤의 오브젝트 키)
2. `g` extend — `op` 유무와 무관하게 같은 경로다. `op` 가 없으면 모션 `gg`, 있으면 linewise `dgg`
3. 오퍼레이터 대기 — 스코프 `i`/`a` → `opCount` digit → 자기 키 반복(`dd`) → `opMotions` 테이블
4. 최상위 — 오퍼레이터 키 → 줄 끝 축약(`lineEndShorthands`) → 모드 전환 → 단일 편집·열기·붙여넣기·undo → `normalCtrlCombos` → count digit → 단일 모션 → 미매핑

- 미매핑 키는 swallow, 미매핑 modifier 콤보는 passthrough 다 ([20260712_unmapped-modifier-passthrough.md](../../decisions/references/20260712_unmapped-modifier-passthrough.md))
- 오퍼레이터 대기 중에는 `opMotions` 밖의 키가 전부 invalid 다. `do`·`dp`·`du`·`ds`·`dD`·`d Ctrl-d`·`dv` 가 특례 없이 여기서 걸린다

> **why:** `dv` 는 Vim 에서 charwise 강제라는 뜻이 있지만 v1 어휘 밖이다. Visual 진입으로 해석하지 않고 no-op 으로 둔다 — 나중에 진짜 의미를 넣을 때 기존 동작을 깨지 않는 순수 확장이 된다.

## 오퍼레이터 뒤 모션

단일 키 모션은 kind 가 딸린 테이블 `opMotions` 하나에 있다. 멀티키 `gg` 만 prefix 메커니즘이 따로 완결한다.

| kind | 키 | 출력 범위 | 카운트 |
|---|---|---|---|
| charwise | `w b e h l 0 ^ $` | `.motion` | 두 카운트의 곱 |
| linewiseRelative | `j k` | `.linewiseMotion` | 두 카운트의 곱 |
| linewiseAbsolute | `G` (`gg` 는 prefix) | `.linewiseMotion`, 항상 count 1 | 하나라도 있으면 invalid |

- `dgg` 의 카운트 invalid 는 둘째 `g` 에서 판정한다. 첫 `g` 에서 거르면 그 `g` 가 새 pending 을 연다

> **why:** `.linewiseMotion` 은 `.motion` 과 별도 케이스다. `dj` 는 두 줄을 통째로 지우는 linewise 범위인데 `.motion` 에는 그 구분이 없어 어댑터가 의미를 복원할 수 없다.

## 카운트

- 처리 규칙(count 값 / 반복 출력 / 무시 / invalid)은 Vim 의미를 출력으로 표현할 수 있는가로 갈린다. 표와 근거: [20260902_count-policy-expressibility.md](../../decisions/references/20260902_count-policy-expressibility.md)
- `0` 은 해당 카운트 슬롯이 비어 있으면 모션(`lineStart`), 누적 중이면 자리값이다
- 누적 상한은 `maxCount`(1,000), 스크롤 반복만 `maxScrollCount`(33)다. 초과 자리 digit 은 무시한다. 값의 근거는 상수 옆 주석에 있다

## 편집과 Insert 전이

- `x`·`s`·`S`·`D`·`C`·`Y` 는 전용 케이스 없이 기존 `.edit` 출력을 재사용한다. 어댑터는 축약을 모른다
- `.change` 가 완결되면 엔진이 그 자리에서 Insert 로 전이한다 (`complete` 헬퍼). `a`·`A`·`o`·`O` 도 전이와 출력을 함께 낸다
- 어댑터는 change 의 삭제 실행을 마친 뒤에 후속 이벤트를 처리해야 한다. 전이 직후의 키는 이미 passthrough 라, 삭제보다 먼저 꽂히면 텍스트가 어긋난다
- `a` → `charRightForAppend`, `A` → `lineEndForAppend`. `I` 는 `^` 와 목표가 같아 `lineFirstNonBlank` 를 재사용한다
- `paste` 의 charwise/linewise 판정과 `scroll` 의 실행 수단·커서 동반은 어댑터 몫이다

> **why:** 전이를 어댑터의 실행 완료에 걸면 엔진이 실행을 알게 된다. 그래서 완결 시점에 전이하고 순서 보장을 실행 계층에 맡긴다. `cw` 가 `ce` 처럼 동작하는 Vim 특례도 엔진이 흉내내지 않는다 — 커서가 공백 위인지는 버퍼를 알아야 판단할 수 있다.

> **why:** append 전용 케이스를 둔 것은 `l`·`$` 가 마지막 문자 위에서 멈추고 `a`·`A` 는 그 뒤까지 가기 때문이다. 케이스를 공유하면 어댑터가 줄 끝에서 둘을 구분하지 못한다.

> **why:** 스크롤을 `Motion` 에 넣지 않은 것은 캐럿 이동이 아니기 때문이다. `Motion` 에 섞이면 `opMotions` 에 실수로 들어가 `d` + 스크롤이 생길 표면이 된다.

## Visual

- 출력 계약(selection 계열 액션, 진입·전환·이탈 신호, `y` 의 `clearSelection` 동반)과 근거: [20260723_visual-output-contract.md](../../decisions/references/20260723_visual-output-contract.md)
- pending 에는 카운트와 `g` 접두만 쌓인다. 오퍼레이터 대기가 없고 선택 동작은 즉시 완결한다
- 취소 판정은 Normal 과 같되 Esc 정확 매치는 pending 폐기 + `clearSelection` + Normal 복귀다
- Ctrl 콤보 매핑이 없다. 미매핑 콤보는 passthrough, 탈출 콤보는 Insert 로 나간다
- `S` 만 mode 를 본다. visualLine 은 `c` 와 같은 출력, visualChar 는 `[switchSelectionWise(linewise: true), edit(.change, .selection)]` 합성이다
- 어댑터가 이 계약을 어떻게 이행하는지(앵커 협력자, 재앵커, 읽기 실패 폴백)는 [keyboard-adapter.md](keyboard-adapter.md) 와 [ax-adapter.md](ax-adapter.md) 에 있다

> **why:** charwise `S` 의 합성은 재앵커 시퀀스 직후에 `Cmd-X` 가 나가는 형태다. 액션 사이 간격은 keyboard 어댑터의 청크 간격 2ms 뿐인데, Notion keyboard 경로 도그푸딩에서 파괴적 실패가 0건이어서 액션 간 페이싱 규칙을 넣지 않았다. 다른 앱에서 선택 착지 전 잘림이 재현되면 어댑터에 추가한다.

## 불변식·제약

- 엔진 타깃은 macOS 프레임워크를 import 하지 않는다 (Foundation 까지만). `EngineInvariantTests` 가 소스를 검사한다
- 엔진은 AX 호출, 키 이벤트 합성, 최전면 앱 인식을 하지 않는다. 그런 로직은 리졸버나 디스패처로 간다
- 소비자는 `VimAction` 에 exhaustive switch 를 걸지 않는다. 케이스 추가에 견디도록 `default:` 로 흡수한다
- Shift 는 `Key.modifiers` 에 없다. 문자에 이미 반영된 Shift(`$`, `G`, `^`)는 그 `Character` 로 들어오고, modifiers 는 Ctrl/Option/Command 만 나른다. 이것이 탭 계층과 엔진 사이의 계약이다 ([20260712_key-representation-and-fixture-format.md](../../decisions/references/20260712_key-representation-and-fixture-format.md))

> **why:** macOS 의존이 없어야 엔진이 결정론적이고 실제 앱 없이 전부 테스트된다. 엔진이 실행 방법을 모르기 때문에 두 어댑터가 교체 가능한 소비자가 된다. 관련 결정: [20260712_pure-swift-mode-engine.md](../../decisions/references/20260712_pure-swift-mode-engine.md)

> **why:** 엔진 테스트는 Swift Testing 이다. 픽스처 테이블을 `@Test(arguments:)` 에 물리면 픽스처마다 독립 케이스로 리포트되고, XCTest 는 수동 루프라 실패 단위가 뭉개진다. UI 테스트 타깃만 XCTest 로 둔다.
