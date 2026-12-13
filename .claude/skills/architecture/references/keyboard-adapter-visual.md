---
last-verified: 2026-12-13
paths:
  - VimAction/VisualKeyMapper.swift
  - VimAction/VisualAnchor.swift
  - VimAction/KeyboardAdapter.swift
---

# Keyboard 어댑터 — Visual 세션

`VisualKeyMapper` 는 선택 세션(진입·확장·wise 전환·이탈)만 맡는다. 선택에 오퍼레이터를 적용하는 `.edit(op, .selection)` 은 `EditKeyMapper` 몫이다([keyboard-adapter.md](keyboard-adapter.md)). 엔진 쪽 출력 계약은 [mode-engine.md](mode-engine.md), 진입 때 AX 로 고정된 세션은 [ax-adapter.md](ax-adapter.md) 에 있다.

> **why:** 앵커 상태의 배치, 재앵커, 자가 검증, 무상태 폴백과 그 기각 대안: [20260805_keyboard-visual-anchor-reanchor-stateless-fallback.md](../../decisions/references/20260805_keyboard-visual-anchor-reanchor-stateless-fallback.md)

## 흐름

```mermaid
flowchart TD
    A["Visual 액션"] --> K{"종류"}
    K -->|beginSelection| E["게시 직전 캐럿 읽기<br/>.establishing (실패면 .none)"]
    K -->|clearSelection| N[".none — 읽지 않고 폐기"]
    K -->|"확장·wise 전환"| H{"상태 있음?"}
    H -->|없음| N2[".none — 읽지 않음"]
    H -->|있음| R{"읽기"}
    R -->|실패| N3["포커스 줄 거리만 미상<br/>.none"]
    R -->|성공| V{"자가 검증"}
    V -->|불일치| X["즉시 폐기 → .none"]
    V -->|통과| S[".session → refined"]
    S -->|.invalid| SK[".skipped"]
    S -->|.refined| P["정확화 시퀀스 · 페이싱"]
    S -->|.unproven| F["무상태 시퀀스"]
    E --> F
    N --> F
    N2 --> F
    N3 --> F
    X --> F
    P --> C["게시 확정 시 VisualAnchorUpdate 적용"]
    F --> C
```

## 앵커 상태 — `VisualAnchorTracker`

- `PasteWiseResolver` 와 같은 형태의 주입 협력자이고 게시 직렬 큐가 단독 소유한다. AX Visual 세션과 공유한다

| 필드 | 뜻 |
|---|---|
| `anchor` | 논리 앵커 A — UTF-16 절대 오프셋. `v` 는 진입 캐럿, `V` 는 앵커 줄 시작 |
| `wise` | charwise / linewise |
| `side` | 앱에 박힌 앵커가 A 의 왼쪽 끝(`.left`, 전진형 `[A, F+1)`)인가 오른쪽 끝(`.right`, 후진형 `[F, A+1)`)인가 |
| `pinnedEnd` | 앱 앵커의 절대 오프셋 — 자가 검증의 비교값. linewise 재앵커에서는 A 로 파생할 수 없어 수립·재앵커 때 기록한다 |
| `processID` | 수립 시점의 대상 앱 |
| `originalCaret` | `V` 진입 시퀀스가 파괴하기 직전의 캐럿 — `V`→`v` 복원의 유일한 원천이라 `V` 전용 |
| `focusLineDistance` | 앵커 줄에서 포커스 줄까지의 부호 있는 거리. 정확 모션(`j`/`k`)으로만 추적하고 `gg`/`G`·폴백 확장 뒤에는 미상(`nil`) |
| `desiredColumn` | AX 경로 전용 희망 열. keyboard 세션은 항상 `nil` |

- 수립은 `beginSelection` 게시 직전의 캐럿 읽기다. 캐럿(길이 0)·줄 시작(`V`)을 증명하지 못한 진입은 수립하지 않고 옛 상태만 폐기한다 — 새 진입은 옛 세션을 절대 남기지 않는다
- 자가 검증은 매 확장·전환의 읽기에서 pid 일치 + 앵커 쪽 끝(`pinnedEnd`) 일치 + 선택이 비어 있지 않음을 본다. 불일치면 즉시 폐기하고 그 액션부터 무상태 시퀀스다
- 읽기 실패는 폐기 트리거가 아니다. 그 액션만 폴백하고 상태는 남기되, linewise 포커스 줄 거리만은 미상으로 좁힌다(낡은 거리가 남으면 `V`→`v` 가 잘못 재선택한다)

> **why:** 읽기 실패로 폐기하면 Notion 타임아웃 1회로 남은 세션 전체가 폴백으로 강등된다. 그 사이 폴백이 화면을 바꿔도 다음 성공 읽기의 자가 검증이 잡는다.

- 매퍼는 시퀀스와 상태 변화(`VisualAnchorUpdate`)를 함께 낸다. 어댑터는 게시 확정된(`.groups`) 액션의 것만 적용한다(`recordEdit` 과 같은 규칙, 검증 실패의 폐기만 예외)
- 적용은 매핑 확정 시점(게시 전)이라, 중단·CGEvent 생성 실패의 드롭 경로는 상태를 폐기한다 — 재앵커 `.set` 이 화면과 어긋난 채 남으면 자가 검증을 거짓 통과하는 유일한 자리다

## 정확화 — `VisualKeyMapper.refined`

- 반환은 3상태다: `.invalid`(증명된 무게시 → `.skipped`) / `.refined` / `.unproven`(무상태 위임)
- 정확화 다타 시퀀스는 스트로크 사이 5ms 페이싱으로 단독 게시한다(`VisualStrokes.paced`). 폴백 경로는 타이밍까지 현행 그대로다 ([20260831_stroke-pacing-scope.md](../../decisions/references/20260831_stroke-pacing-scope.md))

### ① 후진·방향 전환은 재앵커

- 선택을 앵커 반대쪽 끝으로 collapse 1타로 접고 위치 상대 스트로크로 재확장한다. 후진형에서는 진입 `Shift-→` 의 +1 원점 이동이 없어 연속 후진이 보정 없이 정확하다

| 케이스 | 시퀀스 | 증명 조건 |
|---|---|---|
| charwise `h` (진입형) | `→` + `Shift-←`×2 | 선택 길이 1, 앵커가 줄 시작이 아님 |
| charwise `l` (후진형이 앵커에 닿은 뒤 — `vhll` 의 둘째 `l`) | `←` + `Shift-→`×2 | 선택 길이 1, 앵커가 줄 끝이 아님 |
| charwise `b` (진입형) | `→` + `Shift-Opt-←`, 캐럿 문자가 단어 시작이면 ×2 | 선택 길이 1 |
| linewise `k` (전진형 d = 0) | `→` + `Shift-↑`×2 | 오른쪽 끝이 줄 시작. 첫 줄이면 증명된 무게시 |
| linewise `j` (후진형 d = 0 — `Vkjj` 의 둘째 `j`) | `←` + `Shift-↓`×2 | 왼쪽 끝이 줄 시작, 아래 줄 실재 |
| linewise `gg` (전진형) | `←, ↓` + `Shift-Cmd-↑` | 앵커 줄의 개행이 창 안에 있음. d 미상에도 성립 |
| 개행 없는 마지막 줄의 `k`·`gg` | `→, Shift-Cmd-←` + 확장 | `isAtDocumentEnd` — 이 변형이 없으면 폴백이 앵커를 넘는 크로싱이 된다 |

- 축소 방향은 폴백과 같은 1타를 내되 거리를 ±1 로 유지한다. 폴백은 거리를 미상으로 좁히므로 이 차이가 `V`→`v` 조건부 지원의 생명선이다
- 확장·재앵커의 거리 갱신은 창이 증명할 때만이다(선택 끝 다음 문자 실재, 선택 끝의 줄 시작 여부). 문서 경계 포화로 화면은 안 움직이는데 거리만 어긋나는 것을 막는다

> **why:** 앵커가 줄 시작이면 `h` 를, 줄 끝이면 `l` 을 재앵커하지 않는다. Vim 의 `h`·`l` 은 줄을 넘지 않는데 재앵커하면 개행을 선택해, 뒤따르는 `d` 가 줄을 병합하는 파괴적 회귀가 된다.

### ② `V` 세션의 charwise 모션은 무게시

- `h l w b e 0 ^ $` 는 `.skipped` 다. Vim 에서 범위 무변화가 정확 동작이고 desync 실패 모드는 무해한 no-op 다
- 열 이동이 없는 것은 수용 편차이고, 그 덕에 ④ 의 열 근사가 실제로 일치한다

### ③ `v`→`V` 는 앵커 쪽도 줄 반올림

- 재앵커로 앵커를 줄 시작(전진형 `←, Cmd-←`) 또는 줄 끝 다음(후진형 `→, ↓, Cmd-←`)에 다시 세우고, 줄 거리(선택 내부의 개행 수 — 선택이 창 안에 들어올 때만 증명)만큼 재확장한 뒤 상태를 완전히 재수립한다
- `originalCaret` 은 보관하지 않는다. ④ 의 열 근사는 `V` 진입 세션에서만 성립한다
- 증명 실패의 폴백 `v`→`V` 는 자가 검증을 거짓 통과하므로 게시 시점에 상태를 폐기한다

### ④ `V`→`v` 는 원래 캐럿 P 와 줄 거리 d 를 다 알 때만

- 위치 상대 시퀀스(`collapse, →×열, Shift-↓×d, Shift-→` 꼴)로 재선택하고, 모르면 `nil`(정직한 스킵)이다
- 포커스 줄에 목표 열의 문자가 실재함을 창에서 증명해야 한다. 전진형은 `selectionLastLineLength`, 후진형은 줄 시작 증명 + 앵커 줄 이탈 가드다
- 열·줄 거리는 공통 상한 32 로 자른다(`reselectSpanClamp` — 페이싱 그룹은 원자라 내부 중단이 없어 폭주를 여기서 자른다)

> **why:** 줄이 열보다 짧으면 Vim 커서는 마지막 글자 위로, macOS 캐럿은 마지막 글자 뒤(개행 오프셋)로 클램프된다. 그대로 재선택하면 inclusive 1타가 개행을 집어 `d` 가 줄을 병합하는 초집합이 된다.

## 무상태 폴백

| 액션 | 시퀀스 |
|---|---|
| `v` 진입 | `Shift-→` (inclusive — 이유는 `VisualKeyMapper.enterCharwise` 주석) |
| `V` 진입 | `Cmd-←, Shift-↓` |
| `extendSelection` | `MotionKeyMapper.selectionStrokes(for:)` 그대로 |
| `v`→`V` | `Shift-↓, Shift-Cmd-←` (포커스 줄만) |
| `V`→`v` | `nil` |
| `clearSelection` | `←` |

- `.none` 컨텍스트의 시퀀스는 무상태 매핑과 바이트 동일하다. 정확화 분기는 무상태 함수보다 앞에만 선다
- `extendSelection` 은 모션 매핑의 순수 재사용이라 모션 매핑 개선이 편집·Visual 에 동시에 전파된다
- 진입·wise 전환·collapse 는 모션이 아니라 세션 메커니즘이라 프로파일 재정의를 받지 않는 리터럴이다. 재정의는 `extendSelection` 과 재앵커의 재확장에만 미친다
- `clearSelection` 의 `←` 가 collapse 를 전담한다. 그래서 `.selection` yank 는 `Cmd-C` 만 내고, `[yank, clearSelection]` 에서 `←` 가 한 번만 나가는 것을 `EditKeyMapperTests` 가 지킨다

> **why:** `clearSelection` 하나가 yank 뒤의 collapse(Vim: 범위 시작)와 Esc 복귀(Vim: active end)를 겸하고 엔진 출력이 둘을 구분하지 않아, 범위 시작(왼쪽 끝)으로 통일했다. yank 뒤 위치는 `p` 의 착지점이라 기능적 값이고 Normal yank collapse 와 같은 규칙이다. 전진 선택 뒤 Esc 의 캐럿 편차(비파괴)는 수용한다.

- 폴백 편차를 수용한다: `V` 세션의 앵커 줄 누락(`Vkk`·`Vgg`)과 다음 줄로 샘(`Vl`·`Vw`·`V^`·`V$`), `vb`·`vh` 빈 선택, `v`→`V` 가 포커스 줄만 반올림되고 반복 전환이 비멱등. 상태 부재·읽기 실패·검증 실패의 경로이고 Slack·VS Code 에서는 항상 이 경로다
- 앵커 크로싱(한 모션이 앵커를 한 번에 넘음)은 경로 불문 수용 엣지다. 착지를 앱만 알아 게시 전에 판정할 수 없고, 현행도 틀리는 케이스라 악화가 없다

## 불변식·제약

- 새 진입은 옛 세션을 남기지 않는다. 수립 실패도 폐기다
- 상태 변화는 게시 확정된 액션만 남기고, 드롭 경로는 폐기한다
- 재앵커 접두는 상수 1타이고 재확장은 카운트·줄 거리 비례다. 절대 오프셋 비례 스트로크는 없다(keyboard 공통 불변식)
- Visual 매퍼도 빈 배열을 반환하지 않는다. 게시할 것이 없으면 `nil` 이고, 정확화가 증명한 무게시면 `.skipped`, 아니면 미지원이다
