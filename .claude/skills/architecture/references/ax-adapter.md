---
last-verified: 2026-12-13
paths:
  - VimAction/AXWriter.swift
  - VimAction/AXWriteEffects.swift
  - VimAction/AXWriteOutcome.swift
  - VimAction/FocusedTextOffsets.swift
  - VimAction/AXElementSnapshot.swift
---

# Accessibility 어댑터

## 흐름

```mermaid
flowchart TD
    A["VimAction"] --> U{"usesAXWrite<br/>(위임 표의 단일 판정)"}
    U -->|아니오| K["keyboard 매핑 (.groups)"]
    U -->|예| R["요소·창 읽기<br/>AXElementSnapshot → AXWindowSnapshot(4096)"]
    R -->|요소·읽기 실패| X[".axUnavailable<br/>스킵 + execute 잔여 접기"]
    R --> O{"FocusedTextOffsets"}
    O -->|.invalid| S["정직한 스킵"]
    O -->|.unproven| K
    O -->|범위| P{"위임분이 있는가"}
    P -->|없음| AX[".ax — AXWriter 쓰기"]
    P -->|있음| H[".hybrid — 접두 쓰기 → 되읽어 검증 → 위임 그룹 게시"]
```

AX 경로는 별도 어댑터 타입이 아니라 `KeyboardAdapter` 의 단일 실행 드라이버 안의 형제 케이스다. 디스패치에서의 위치와 auto 판정은 [strategy-dispatch.md](strategy-dispatch.md)·[auto-strategy-probe.md](auto-strategy-probe.md), 창 읽기 프리미티브는 [focus-and-dispatch-reads.md](focus-and-dispatch-reads.md), `.unproven` 위임 뒤의 keyboard 정확화는 [keyboard-adapter.md](keyboard-adapter.md) 에 있다.

## 쓰기 통로 — `AXWriter`

- 실행 수단은 `AXSelectedTextRange` 범위·캐럿 쓰기 하나다. 텍스트 쓰기(`AXSelectedText`)는 쓰지 않는다
- `AXUIElementSetAttributeValue` 호출자는 `AXWriter` 하나다. seam 은 `@Sendable (AXUIElement, String, CFTypeRef) -> AXError` 이고 `AXError` 를 raw 로 돌려준다
- 요소는 pid 가 아니라 `AXUIElement` 로 받고, 반드시 `AXRead.focusedElement` 에서 온다 — 50ms 메시징 타임아웃이 쓰기에도 상속된다
- 요소는 액션당 1회 lazy·memo(`AXElementSnapshot`)이고, 창 읽기(`AXWindowSnapshot`)도 pid 가 아니라 그 요소를 받는다
- 읽기·계산·쓰기가 같은 요소 핸들·같은 게시 큐에서 동기라 keyboard 의 "낡은 읽기" 문제가 없다

> **why:** 클립보드를 채우는 주체가 앱(`Cmd-X`/`Cmd-C`)이어야 리치 클립보드와 앱 undo 등록이 보존된다 ([20260809_ax-writes-position-delegates-commands.md](../../decisions/references/20260809_ax-writes-position-delegates-commands.md)). 감사 가능성은 "프리미티브당 소유자 1개"에서 나온다. `ActionExecutor` 의 존재 이유는 마커인데 AX 쓰기는 탭으로 돌아오지 않아 마커 개념이 없으므로 거기 넣지 않는다 ([reentrancy-and-safety.md](reentrancy-and-safety.md) 불변식 1). 같은 요소 핸들을 써야 읽기와 쓰기 사이에 포커스가 옮겨가도 엉뚱한 요소에 쓰지 않는다.

## 위임 표

골격 규칙: 명령 매퍼 계열은 위임, 모션·편집·Visual 매퍼 계열은 AX 쓰기다.

| 액션 | 실행 |
|---|---|
| `.move` (`j`/`k` 제외, append 2종 포함) | AX 캐럿 쓰기 |
| `.move(.lineUp/.lineDown)` | 위임 — 오프셋 대입은 희망 열을 잃는다 |
| `.edit` 전 범위 | 하이브리드 — AX 범위 선택(되읽어 검증 후) + `Cmd-X`/`Cmd-C` 1타 위임. yank collapse 는 같은 게시 스트림의 `←` |
| Visual 4종 | AX 범위 쓰기 |
| `.clearSelection` | 게시 `←` — AX 캐럿 쓰기는 앞선 `Cmd-C` 게시를 상시 앞질러 빈 복사가 된다(실측). 정확히 선택된 범위 위의 `←` 는 범위 시작에 착지한다 |
| `.openLine` | 하이브리드 — AX 위치 접두(논리 줄 끝/시작) + `Return` 위임(`O` 는 `Return, ↑`). `.textField` 게이트는 위임분 안에 있다 |
| `.paste` | 하이브리드 — AX 위치 접두 + `Cmd-V`×count 위임. 마지막 줄 linewise after 는 문서 끝 캐럿 + `[Return, Cmd-V]` 원자 그룹(끝 개행 1개 편차 수용) |
| `.undo`/`.redo` · `.scroll` | 위임 — AX 에 해당 프리미티브가 없다 |
| quote/pair 오브젝트 | 양쪽 미지원 (패리티) |
| 계열 `.nonText`/`.unresolved` | 전 액션 keyboard 강등 — AX 대입은 텍스트 요소 전제 |

- 마지막 줄 `p` 의 `Return` 합성은 `o`/`O` 와 같은 두 게이트(계열 `.textField`, 프로파일 `open_line: disabled`)를 지난다. 걸리면 위임으로 강등되고 결과는 현행 `P` 퇴행이다. 방어선은 `CommandKeyMapper.pasteDelegatedGroups` 에 있다
- 프로파일 `motions:` 에 그 액션이 이름한 모션이 있으면 keyboard 경로다 (판정 4항은 [strategy-dispatch.md](strategy-dispatch.md))

## 하이브리드 규칙

- 하이브리드·위임은 액션 단위 all-or-nothing 이다. 순서는 항상 "동기 AX 쓰기 → 게시"이고 역방향은 금지다
- 접두 쓰기(및 되읽어 검증)와 첫 게시 그룹 사이에는 중단 질의가 없다 — 원자 그룹 ④ ([reentrancy-and-safety.md](reentrancy-and-safety.md))
- `.unproven` 편집 위임은 이미 읽은 4096 창의 `FocusedText` 를 keyboard 정확화에 그대로 넘긴다 — 한 액션은 창을 한 번만 읽는다
- AX 접두는 합성 이벤트가 아니라 페이싱 대상이 아니다. 비-QWERTY 게이트·치환은 위임 행에만 걸린다

접두 실패는 세 축으로 갈린다:

| 축 | 시점 | 처리 |
|---|---|---|
| 오프셋 증명 실패(`.unproven`) | 쓰기 전 | 액션 통째 keyboard 위임 — 맨 `Cmd-V`/`Return` 만 내보내지 않는다 |
| 요소·읽기 실패 | 쓰기 전 | `.axUnavailable` 스킵 + execute 잔여 접기 |
| 쓰기 후 비-`.success`·검증 실패 | 쓰기 후 | 폴백 없음 — 무동작 + execute 잔여 접기 |

> **why:** 위임 낙하에 256 창을 다시 읽으면 왕복이 두 배(Notion 약 7ms)이고, 4096 창은 256 의 초집합이라 술어의 답이 같다.

## 되읽어 검증

- 위임 그룹을 게시하기 전에 접두 착지를 확인한다. 모든 하이브리드(삽입 포함)에 건다
- 재읽기는 `AXSelectedTextRange` 만 새로 읽는 경량 읽기다. `AXWindowSnapshot` memo(쓰기 전 값)는 재사용하지 않는다
- 쓴 범위와 일치할 때까지 폴링한다: 간격 `readbackPollInterval` 2ms, 상한 `readbackVerifyTimeout` 40ms (도그푸딩 조절값)
- 상한 도달 = 검증 실패 = 무동작 스킵 + execute 잔여 중단. 보고가 아니고, 전용 버킷 상시 `.notice`(번들 ID 포함)로 남는다
- 검증하지 않는 것은 뒤에 게시가 없는 `.ax` 캐럿 모션뿐이다
- 서로게이트 쌍 한가운데 쓰기는 쓴 값 == 읽은 값이라 잡지 못한다. 그 축의 방어선은 grapheme 경계 불변식뿐이다

> **why:** Notion 은 쓰기 `.success` 뒤 약 10ms 지나야 적용된다(실측). "쓰기 → 게시"가 안전한 근거는 구조 보장이 아니라 지연 여유(약 10ms < 게시 소비 약 25ms)와 이 검증이다. 관련 결정: [20260809_ax-writes-position-delegates-commands.md](../../decisions/references/20260809_ax-writes-position-delegates-commands.md)

## 오프셋 산출 — `FocusedTextOffsets`

- 순수 함수 계층이고 `FocusedTextAnalysis` 의 extension 이 아니다. `RunClass` 가 갈린다 — Analysis 는 비ASCII 를 `other`(포기 방향), Offsets 는 `keyword`(CJK `w`/`diw` 성립)
- UTF-16 배관은 `offsetInWindow` 를 공유하지만 스캔 단위는 `Character`(grapheme cluster)다. 산출은 항상 클러스터 경계 위이고 `\r\n` 이 한 `Character` 라 떠돌이 `\r` 가 생기지 않는다. 캐럿이 경계 위가 아니거나 살아 있는 선택 위면 증명하지 않는다(Visual 확장만 그 선택을 입력으로 쓴다)
- 입력 창 반경은 AX 전용 `FocusedTextReader.axWindowRadius` 4096 UTF-16 이다. keyboard 경로는 256 그대로다
- 반환은 3상태다: `.invalid`(Vim 무효 → 스킵) / 범위(→ AX 쓰기) / `.unproven`(→ keyboard 위임)

| 함수 | 담당 | 반환 |
|---|---|---|
| `caretTarget(for:in:)` | `.move` 모션 목표 | `Target` |
| `editSpan(for:range:in:)` | `.edit` 전 범위 — `.motion`·`.line`·`.linewiseMotion`·`iw`, `cw` 리타깃 포함 | `Span` |
| `openLineInsertion(above:in:)` | `o`(줄 끝) / `O`(줄 시작) | `Insertion` |
| `pasteInsertion(before:wise:in:)` | `p`/`P` 삽입점 + 마지막 줄 분기 | `Insertion` |
| `visualEntrySelection(linewise:in:)` | `v`(캐럿 글자 1개) / `V`(논리 줄 + 종결자) | `Selection` |
| `visualExtendSelection(for:anchor:in:)` | `extendSelection` — 앵커 + 포커스 끝 | `Selection` |
| `visualSwitchSelection(toLinewise:anchor:in:)` | `v`↔`V` 전환 — 양방향 | `Selection` |

- `Target`·`Span` 은 동형 3상태이고 "목표 == 현재"를 `.invalid` 로 접는다. `Insertion` 에는 `.invalid` 가 없다 — 줄 끝의 `o` 는 목표 == 캐럿이면서 유효하다
- `Insertion.appendingLine` 은 마지막 줄 linewise `p` 의 `Return` 합성 지시다. 조건은 뒤 개행이 없는 마지막 줄이고, 캐럿이 끝 개행 뒤(빈 마지막 줄)면 `.at` 이다
- `editSpan` 이 `(op, range)` 단일 진입점인 것은 `cw` 리타깃이 `EditKeyMapper.retargeted` 와 같은 자리에서 한 번만 일어나야 하기 때문이다
- Visual 3종은 `VisualAnchorState` 를 통째로 받고 `Selection`(범위 + 새 논리 앵커 + 새 희망 열)을 낸다. `side`·`pinnedEnd` 는 `VisualAnchorState.moved(to:anchor:column:)` 한 곳에서 도출된다
- `.selection`·`aw`·quote/pair 는 `.unproven` 이고, 살아 있는 선택 위의 편집·삽입도 `.unproven` 이다

> **why:** `Insertion` 을 `Span` 과 같은 타입으로 두면 "목표 == 현재"를 접는 헬퍼를 재사용하는 순간 `o` 가 조용히 죽는다. Visual 이 범위만 내면 전환(`v`→`V` 후진형의 새 앵커는 범위 한가운데)에서 다음 상태를 세울 수 없다.

## 산출 값의 시맨틱

목표는 keyboard 가 겨냥하는 캐럿 자리 그대로이고, 정확화 표가 침묵하는 자리는 Vim 정확값이다. Vim 과 다른 자리와 근거는 [20260810_ax-offset-semantics-caret-model-vim-exact.md](../../decisions/references/20260810_ax-offset-semantics-caret-model-vim-exact.md).

| 자리 | 값 |
|---|---|
| `e` / `$`·`A` / `gg` / `G` | 단어 마지막 글자 뒤 / 줄 끝 캐럿 / 0 / `characterCount` |
| 단어 경계·`^` | `RunClass` 기반 Vim 시맨틱, 첫 비공백 직접 계산 |
| `.invalid` | Vim 자체가 no-op 인 자리만 — 줄 시작 `h`, 줄 끝 `l`, 문서 시작 `b`, 문서 끝 `w`/`e`, 목표 == 현재 캐럿 |
| 줄 마지막 단어의 `dw` | 개행을 넘지 않는다. 뒤 공백은 줄 끝까지, 카운트 클램프는 마지막 스텝에만 |
| linewise 카운트 | 클램프. 모션 성분이 0줄일 때만 무효(마지막 줄 `dj`·`2dd`, 첫 줄 `dk`) — count 2 이상에서 keyboard 정확화 표와 갈리는 것은 의도다 |
| `iw` | 2자 이상의 공백·구두점 런 전체 |
| 마지막 줄 linewise delete/yank | `[줄 시작, 문서 끝)` — 앞 개행을 흡수하지 않아 빈 줄 1개가 남는다(keyboard 와 같은 답) |
| linewise 단위 | 논리 줄 — 소프트 랩 문단의 `dd` 가 논리 줄 전체를 지운다(`dj` ≠ `d`+`j`) |
| Visual 진입 | 무효가 없다 — 잡을 글자가 없으면 `.unproven` 강등 |
| charwise 확장 | 포커스 글자(전진형은 선택 끝 −1) 위에서 모션 적용 후 `[min, max+1)`. inclusive 를 더하지 않는 것은 `e` 하나 — `$`·`l`·`j` 가 종결자 위에 서면 개행까지 문다 |
| Visual `j`/`k` | 위임이 아니다. `V` 세션은 열이 없고, charwise 는 `VisualAnchorState.desiredColumn` 을 추적한다 — 포커스 = 줄 시작 + `min(희망 열, 줄 길이)` |
| 희망 열 갱신 | 수평 모션마다 갱신, `j`/`k` 는 물려받음, `$` 뒤는 `lineEndColumn` sentinel, 열 미상(`gg`/`G` 경유)은 정직한 스킵 |
| `v`↔`V` 전환 | 양방향 정확 — `V` 진입이 원래 캐럿을 정확값으로 읽어 두므로 열이 뺄셈이다. keyboard 의 상한 32·페이싱 불필요 |

- 줄 종결자는 `\r\n`·`\n`·`\r`·U+2028/2029 다. 경계 불변식(`location ≥ 0`, `upperBound ≤ characterCount`)은 순수 함수 테스트로 고정한다
- `dgg`/`dG` 는 끝점 두 개만 필요해 문서 규모와 무관하다. 파라미터화 속성(`AXLineForIndex`/`AXRangeForLine`)은 표시 줄 시맨틱이라 쓰지 않는다

## 실패 처리

분류(`AXWriteOutcome.classify` — `AXError` 16코드 → 7클래스 순수 함수)와 효과 실행(`AXWriteEffects` — 보고·요약 로그·버킷, execute 1회 수명)이 갈려 있다.

| 클래스 | `AXError` | 효과 |
|---|---|---|
| `.failure` | `.failure` | 실패 보고 (`reportExecutionFailure`) |
| `.illegalArgument` | `.illegalArgument` | 관측 전용 — 상시 요약 로그, 번들 ID 포함 |
| `.unsupportedSkip` | `.attributeUnsupported` `.notImplemented` `.parameterizedAttributeUnsupported` `.noValue` | 미지원 스킵 |
| `.contentionSkip` | `.invalidUIElement` `.cannotComplete` | 경합 스킵 |
| `.apiDisabled` | `.apiDisabled` | 보고 아님 — 권한 모니터 전담, error 로그 |
| `.unexpected` | 도달 불가 6종·`@unknown default` | 보고하지 않는 스킵 + error 로그 |

- 쓰기 시도 후 실패에 keyboard 폴백은 없고 중단 규칙은 `.success` 외 전부다. 쓰기 전 단계 실패(포커스 요소 미노출·창 읽기 실패)는 `Mapping.axUnavailable` 로 스킵하고 execute 잔여를 접는다 — `.unproven` 과 별개 축이다
- 사전 경계 검증(`AXWriteOutcome.provenWriteRange`) 탈락은 우리 계산이 어긋난 신호라 즉시 error 로그 + 스킵이다. 보고가 아니다
- 보고 seam 은 어댑터 주입(`KeyboardAdapter(reportExecutionFailure:now:)` → `axWriteEffects(bundleID:)`)이고 실패 시각은 게시 큐에서 캡처한다. 로그 레벨·배선은 [reentrancy-and-safety.md](reentrancy-and-safety.md)

> **why:** 분류가 로깅까지 하면 표를 테스트로 고정할 수 없다. `.cannotComplete` 는 "성공 + 응답 유실"과 구분되지 않아 재실행이 이중 삭제가 될 수 있고, 자동 트립은 영속된다. 관련 결정: [20260813_ax-write-failure-whitelist-no-fallback-axes.md](../../decisions/references/20260813_ax-write-failure-whitelist-no-fallback-axes.md)

## 드라이버 배선

- 단일 실행 드라이버가 execute 루프(중단 래치·스냅샷·요약 로그)·게이트 3종·부수효과를 keyboard 와 공유하고, `Mapping` 에 `.ax`(쓰기 계획)와 `.hybrid`(접두 범위 + 위임 그룹)가 형제 케이스로 붙는다
- `.hybrid` 의 연관값은 `(NSRange, [[KeyStroke]], paced: Bool)` 로 `.groups` 와 같은 모양이다. 원자인 것은 첫 그룹뿐이고 둘째부터는 `.groups` 와 같은 청크·페이싱 루프로 낙하한다
- 그룹이 여럿인 액션은 `.paste` 하나다(`1000p` = `Cmd-V` 1,000타). `paced` 는 `.paste` 만 `true` 이고 실효 지점은 `[Return, Cmd-V]` 그룹뿐이다
- `.ax` 에 `paced:` 가 없는 것도 계약이다 — AX 쓰기는 드롭 모드가 없다
- `recordEditWise` 는 하이브리드에서 매핑 시점이 아니라 실제 게시 뒤, 액션 무관 단일 지점에서 부른다. 함수 자체가 `.edit` 가드로 시작한다
- `.paste` 의 `pasteWise.resolve()` 는 매퍼보다 앞이다 — 순수 조회이고, wise 가 접두 삽입점과 위임 그룹 모양을 둘 다 정한다

- `.ax` 처리 순서: ① `sealOrder` → `flush()`(같은 execute 의 미게시 위임 이벤트를 먼저 비운다) → ② 중단 래치 질의 → ③ 요소·읽기·`provenWriteRange` → ④ 쓰기·`effects.apply` → ⑤ `.success` 가 아니면 반환
- `.hybrid` 는 둘이 더 낀다: ③과 ④ 사이에 위임 그룹 CGEvent 생성(만들 수 없으면 접두 쓰기를 하지 않는다), ④ 뒤에 되읽어 검증
- 첫 그룹 게시는 래치 질의 없이 `executor.post` 직행이다(2타 이상 페이싱 그룹은 `postSpaced`). `flush()` 는 `isCurrent()` 를 부르므로 이 경로에서 쓰면 안 된다
- ①과 ④는 두 케이스가 같은 함수를 공유한다 — 감사 경로가 한쪽에서만 바뀌면 안 된다
- 래치 질의 지점은 액션 사이 + 파괴적 게시 직전이다. `AXWriteEffects` 는 execute 진입 때 1개 만들고 `defer { logSummary() }` 로 중단 경로까지 덮는다
- 역방향("게시 → AX 쓰기") 소비 순서는 도달 불가여야 한다. 전제가 깨지면 DEBUG 감사 로그 "소비 순서 미보장"이 남는다

> **why:** 게시는 배달만 걸고 돌아오고 AX 쓰기는 동기라, 미게시 이벤트를 두고 쓰면 화면 순서가 액션 순서와 뒤집힌다. 하이브리드 전용 게시 루프를 두지 않는 것은 청크·페이싱 규칙을 한 곳에 두기 위해서다.

## Visual 세션 경로 고정

- 진입(`beginSelection`) 증명이 되면 세션 전체 AX, 아니면 세션 전체 keyboard(재앵커 기계)다
- 세션 중간 실패는 그 액션만 정직한 스킵이다. `.unproven` 도 위임이 아니라 스킵이고, 요소·읽기 실패만 `.axUnavailable`(잔여 접기)이다
- pin(`VisualAnchorTracker.sessionPath`)은 진입 확정 때만 쓰고 상태 폐기로 지워지지 않는다. 검증이 깨진 AX 세션은 재진입까지 확장·전환이 전부 스킵이다
- `clearSelection`(게시 `←`)은 그대로 동작하고, `.edit(_, .selection)`(위임)은 위임 직전 선택 재검증 1회를 거친다
- 프로파일 `motions:` 항목이 있는 모션의 `extendSelection` 은 AX 세션에서 정직한 스킵이다
- `VisualAnchorTracker` 는 두 경로가 공유한다. AX 는 `side`·`pinnedEnd` 까지 정확값으로 채우고, 포커스 줄 거리는 추적하지 않아 미상으로 둔다
- 자가 검증은 AX 에서도 단측(앵커 쪽 끝 + pid + 비어 있지 않음)이고, 포커스 끝 불일치는 DEBUG 로그만 남긴다
- 확정 부수효과(상태 적용·경로 고정·세션 wise note)는 `confirmVisual` 한 함수다. 위임은 매핑 확정 시, AX 는 쓰기 `.success` 확인 시이고, 실질 방어선은 다음 액션 읽기의 자가 검증이다

- 위임 직전 재검증 가드는 `mapping` 의 `.edit` 분기 최상단(`recordEditWise` 보다 앞)이다. 기준이 실효 전략이 아니라 `visualAnchor.sessionPath == .accessibility` 라 런타임 강등 뒤에도 발동한다
- 가드의 읽기는 그 액션의 확대 창 lazy 읽기(AX 경로에서는 memo 공유라 추가 왕복 0건), 술어는 `validated(against:processID:)` 재사용이다
- 읽기 실패 = 정직한 스킵(상태 유지, DEBUG 로그). 불일치 = 상태 폐기(pin 생존) + 정직한 스킵(상시 `.notice` + 번들 ID — [20260814_visual-guard-mismatch-log-info.md](../../decisions/references/20260814_visual-guard-mismatch-log-info.md))
- 상태가 폐기된 세션은 재검증이 설 수 없어 역시 스킵이다. keyboard 세션은 가드 밖이다 ([20260813_visual-selection-edit-pre-delegation-guard.md](../../decisions/references/20260813_visual-selection-edit-pre-delegation-guard.md))

> **why:** AX 가 범위를 쓴 뒤 앱은 범위 시작을 앵커로 보고, 앱이 범위를 클램프해도 Visual `.ax` 는 되읽어 검증이 없다. 그 위의 무상태 시퀀스는 파괴 방향이 정해지지 않는다. Notion 은 블록을 넘는 선택을 `[0,0)` 으로 보고해 AX Visual 이 블록을 못 벗어나므로 auto 거부 목록에 있다([auto-strategy-probe.md](auto-strategy-probe.md)). 관련 결정: [20260810_ax-visual-session-path-pinned-no-stateless-fallback.md](../../decisions/references/20260810_ax-visual-session-path-pinned-no-stateless-fallback.md)

## 불변식·제약

- AX 쓰기는 `AXWriter` 단독 통로이고 요소는 `AXRead.focusedElement` 경유다 — 50ms 단일 상수가 쓰기에도 상속된다
- "동기 AX 쓰기 → 게시" 순서 고정, 역방향 금지. 하이브리드 접두 + 첫 게시 그룹은 원자다
- 쓰기 시도 후 실패에 keyboard 폴백 없음. 중단 규칙은 `.success` 외 전부다
- Visual 세션은 진입 시점 경로 고정 — 세션 중간 무상태 폴백 금지, pin 은 상태 폐기보다 오래 산다
- "읽기는 분기의 근거"(keyboard 불변식)는 AX 경로에 적용되지 않는다 — 읽기·쓰기가 같은 큐에서 동기라 낡은 읽기 창이 없고 오프셋이 실행 수단 그 자체다
- 산출 오프셋은 항상 grapheme 경계 위다. 서로게이트 한가운데 쓰기를 막는 유일한 방어선이다
