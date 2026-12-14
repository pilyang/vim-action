---
last-verified: 2026-12-14
paths:
  - VimAction/FocusedElementResolver.swift
  - VimAction/FocusedTextReader.swift
  - VimAction/FocusedTextAnalysis.swift
  - VimAction/AXRead.swift
  - VimAction/ViewportReader.swift
---

# 포커스 리졸버와 디스패치 경로 AX 읽기

AX 읽기는 두 갈래다. 요소 계열은 알림 기반 캐시로, 캐럿 주변 오프셋은 게시 큐 위 lazy 창 읽기로 얻는다 — 콜백은 가볍게, 오프셋은 실행 직전 값으로.

## 흐름

```mermaid
flowchart LR
    N1["NSWorkspace 앱 활성화"] --> RQ
    N2["AXObserver<br/>포커스 요소 변경"] --> RQ
    RQ["리졸버 전용 직렬 큐<br/>AX 읽기 (pid 만 받음)"] --> C["@MainActor 계열 캐시<br/>family · observedProcessID"]
    C --> CB["탭 콜백: 캐시만 읽음"]
    CB --> DC["DispatchContext<br/>family · processID (키 입력 시점)"]
    DC --> PQ["게시 직렬 큐<br/>KeyboardAdapter.execute"]
    PQ --> S["FocusedTextSnapshot (액션마다)<br/>ViewportSnapshot (execute 마다)"]
    S -->|"처음 물을 때"| R["AXRead → 창 읽기"]
```

> **why:** 콜백·메인은 AX 를 호출하지 않는다 — 앱 최초 접촉은 ~20ms, Notion 웜 `selectedRange` 는 최대 16ms 라 콜백에 두면 키 배달이 밀린다. 계열은 키 입력 시점 값만 일관되고, 선택 범위는 버스트의 앞 액션이 캐럿을 옮겨 실행 직전 값만 정확하다. 관련 결정: [20260802_ax-reads-off-main-50ms-timeout.md](../../decisions/references/20260802_ax-reads-off-main-50ms-timeout.md)

## 포커스 리졸버 — `FocusedElementResolver`

- `@MainActor` 캐시. 키 입력마다 AX 를 재탐지하지 않는다. 계열은 `.replace` 시점에 콜백이 읽어 디스패치 페이로드로 싣는다
- 갱신 트리거 둘: `NSWorkspace` 앱 활성화(옵저버를 새 앱으로 갈아탄다), `AXObserver` 의 `kAXFocusedUIElementChangedNotification`(런루프 소스는 메인). 후자가 앱 내부 포커스 이동까지 잡는다. 이 알림 갱신 캐시만으로 충분하다는 판단은 `per_element`(요소별 전략) 스키마가 생길 때 다시 본다
- AX 호출은 전용 직렬 큐에서만 한다. 큐로 넘기는 값은 `pid_t` 하나다 — 비-`Sendable` `AXUIElement` 가 격리를 건너지 않는다
- 앱 전환 순간 캐시를 즉시 `.unresolved` 로 리셋한다. 늦게 착지한 읽기는 토큰 비교로 버린다. pid 가 `nil` 이면 `.textArea` 가 최종이다
- `selectedRange` 는 캐싱하지 않는다 — 키마다 변한다. 디스패치 경로 읽기가 맡는다

계열 판정 (순수 함수 `family(role:subrole:exposesSelectedTextRange:)`):

| 보고 | 계열 |
|---|---|
| 포커스 요소 없음 / 속성 이름 목록 조회 실패 | `.textArea` (폴백) |
| 이름 목록에 `AXSelectedTextRange` 없음 | `.nonText` |
| 있음 + role `AXTextField` 또는 subrole `AXSearchField`·`AXSecureTextField` | `.textField` |
| 있음 + 그 외(role 없음·모르는 role 포함) | `.textArea` |

- 판별자는 `AXUIElementCopyAttributeNames` 의 목록 포함 여부다. 값 조회는 비텍스트 요소도 `.success` 를 돌려줘 판별자가 못 된다
- 이전 앱 계열을 들고 있으면 Finder(`.nonText`)에서 편집기로 넘어온 직후 편집이 통째로 죽는다. 그래서 리셋은 즉시다

> **why:** role 은 Finder 리스트와 Electron 편집 영역이 같은 `AXGroup` 이라 판별자가 못 된다. 모를 때 `.textArea` 인 것은 AX 부실 앱의 Vim 레이어를 죽이지 않기 위해서고, 전환 직후만 `.unresolved` 인 것은 15–20ms 창에서 `Cmd-Z` 가 Finder 에 닿은 실측 때문이다. 관련 결정: [20260801_element-family-resolution.md](../../decisions/references/20260801_element-family-resolution.md)

### 인디케이터용 창 알림

- 같은 `AXObserver` 가 `kAXWindowMovedNotification`·`kAXWindowResizedNotification` 을 **앱 요소에** 건다 — 그 앱의 모든 창에 배달돼 창마다 재등록이 필요 없다
- 등록은 포커스 요소 등록 **뒤**이고 실패해도 계속한다(`.notice`). 계열 등록은 키 디스패치가 의존하므로 장식용 오버레이 때문에 잃으면 안 된다
- C 콜백은 알림 이름으로 갈린다: 창 이동·리사이즈는 `onFocusGeometryChanged` 훅만 부르고 계열을 다시 읽지 않는다. 모르는 이름의 기본값은 "둘 다"다
- 훅은 앱 활성화 알림 클로저에서도 무조건 불린다. `attach(to:)` 는 pid 가 같으면 조기 반환하므로 같은 앱으로 돌아왔는데 창이 움직인 경우가 거기서만 덮인다
- 리졸버는 "기하가 변했다"만 알린다. 무엇을 그릴지는 소비자 몫이다 ([mode-indicator-overlay.md](mode-indicator-overlay.md))

> **why:** 창 드래그마다 읽기 큐에 AX 왕복이 얹히면 그 큐가 먹이는 계열 캐시가 밀린다. 모르는 이름을 "둘 다"로 두면 나중에 알림을 추가한 사람이 계열 갱신을 조용히 잃지 않는다.

## 디스패치 경로 읽기 — `FocusedTextReader`

정확 오프셋이 필요한 시퀀스(단어 경계, 경계 포화, Visual 앵커)를 위해 **게시 직렬 큐 위에서** 동기 AX 읽기를 한다.

| 항목 | 계약 |
|---|---|
| 수명 | `KeyboardAdapter.execute` 가 **액션마다** `FocusedTextSnapshot` 을 새로 만든다. 처음 물을 때 읽고 그 액션 동안 기억한다. **실패도 기억한다** |
| 대상 | `DispatchContext.processID` — 출처는 리졸버 `observedProcessID`. 같은 곳에서 나온 `family` 와 짝이라 둘이 다른 앱을 가리킬 수 없다. `AXUIElement` 는 큐 위에서 만든다 |
| 프리미티브 | `AXSelectedTextRange` + `AXNumberOfCharacters` + `AXStringForRange`(캐럿 ±256, 문서 경계 clamp, 선택이 범위면 양 끝 바깥으로) |
| 반환 | `FocusedText` — `selection`·`characterCount`·`window`·`windowRange`. `windowRange` 가 없으면 절대↔상대 오프셋 변환이 안 된다 |
| 실패 | 단계·에러코드를 가리지 않는 단일 `nil`(pid 없음도 같다) → 현행 무상태 시퀀스로 폴백. 스킵도 실행 실패 보고도 아니다(폭주 자동 off 트립와이어에 걸리지 않는다) |

- 포커스 요소를 노출하지 않는 앱(Slack·VS Code)은 폴백이 상시 경로다
- 리더는 어댑터에 주입한다 — 골든 테스트가 실기기 AX 없이 읽기 결과를 넣는 seam 이다
- 타임아웃과 포커스 요소 조회는 `AXRead` 가 단독 소유한다. 리졸버·디스패치 읽기·AX 쓰기·프로브가 같은 50ms 상수를 쓰는 것이 코드로 강제된다
- 뷰포트 줄 수는 별개 프리미티브 `ViewportReader` 다(수명은 execute 당 1회 — [keyboard-adapter.md](keyboard-adapter.md))

> **why:** 실패를 기억하지 않으면 타임아웃 나는 앱에서 물음 수만큼 50ms 캡을 문다. 실패를 단일 `nil` 로 접는 것은 소비자의 폴백이 하나뿐이라 갈라 봐야 쓸 데가 없어서다.

## 파생 질의 — `FocusedTextAnalysis`

`FocusedText` 의 `nonisolated` extension 이고 읽기와 파일이 나뉜다.

| 묶음 | 질의 |
|---|---|
| 오프셋 | `offsetInWindow` · `caretOffsetInWindow` (절대 ↔ 창 내 상대) |
| 캐럿 경계 | `isAtDocumentStart/End` · `isAtLineStart/End` · `charactersToLineEnd/Start` · `linesAboveCaret` · `isOnLastLine` · `provesNoWordStartAhead` · `isAtLineFirstNonBlank` |
| 단어 런 | `caretRunIsSingleCharacter` · `caretIsAtRunEnd` · `runClassBeforeLineEnd` |
| 선택 (Visual 앵커 — 소비자 `VisualKeyMapper`) | `caretIsAtWordStart` · `provesCharacterAfterSelectionEnd` · `selectionEndIsAtLineStart` · `newlinesInsideSelection` · `newlineDistanceAfterSelectionStart/End` · `selectionEndCharactersToLineStart` · `selectionLastLineLength` |

- 증명하지 못하면 전부 `false`/`nil` = 정확화하지 않음 = 현행 시퀀스. 그래서 이름이 `hasWordStartAhead` 가 아니라 `provesNoWordStartAhead` 다
- 오프셋 단위는 UTF-16 — `Character` 인덱싱은 이모지가 있는 창에서 "잘못 정확화" 쪽으로 틀린다
- `isAtDocumentEnd` 는 `>=` 가 아니라 `==` 이고 창이 문서 끝에 닿았다는 방증까지 요구한다. `AXNumberOfCharacters` 오보 앱에서 `>=` 는 편집 키를 영구히 삼킨다
- 줄 거리·줄 수 질의도 같다 — 창 안에 개행이 없으면 문서 경계에 닿은 방향으로만 답하고, 닿지 않았으면 `nil`
- 단어 시작은 "공백류(space·tab·개행) 다음의 비공백"으로 macOS `Opt-→` 보다 좁게 잡는다 — 좁으면 "있다고 보고 정확화를 포기하는" 쪽으로 틀린다

단어 런 질의는 오프셋을 만들지 않는 캐럿 **±1자** 로컬 술어다:

| 런 클래스 | 범위 |
|---|---|
| `blank` | space·tab |
| `keyword` | ASCII 영숫자·`_` |
| `punctuation` | 그 외 ASCII |
| `other` | 비ASCII 전부 |

- 개행은 어느 런에도 속하지 않는 종결자다 — 런에 넣으면 줄 끝 `iw` 가 개행을 지워 줄이 병합된다
- 비ASCII 가 `other` 인 것은 이웃과 같은 클래스로 세어져 2자 이상 런이 되고, 그래서 정확화를 포기하는 쪽으로 떨어지기 때문이다

> **why:** 정확화 가지는 클래스와 무관한 `Shift-→`·`Shift-←` 1타이고 포기 가지는 macOS 시맨틱의 현행 시퀀스라, 런 정의를 macOS 와 맞출 필요가 없다. 로컬 술어라 창 가장자리에서 단어가 잘리는 문제도 없다.

## 소비 지점

| 분기 | 술어 | 묻는 것 |
|---|---|---|
| `.edit` | `EditKeyMapper.consultsFocusedText(_:)` — 범위 술어 | `.motion` 전체 · `.linewiseMotion(.lineUp)` · `.linewiseMotion(.documentStart)` · `iw` |
| Visual 세션 | 세션 술어 — 앵커 수립·검증 때문에 세션 액션마다 | 캐럿·선택 |
| `.paste` | `pasteConsultsFocusedText` | charwise `p` 만 |
| `.scroll` | `scrollConsultsViewport` | `ViewportReader` 의 뷰포트 줄 수 |

- 묻지 않는 어휘(모션·`P`·linewise paste·undo)는 AX 왕복이 0건이다. 범위 표가 어댑터로 복사되지 않고 매퍼에 남는다
- `.line`(`dd`)과 `.linewiseMotion(.lineDown)`(`dj`)은 일부러 묻지 않는다 — 소프트 랩이 이 읽기로 해소되지 않고([20260803_keyboard-linewise-visual-lines-soft-wrap-accepted.md](../../decisions/references/20260803_keyboard-linewise-visual-lines-soft-wrap-accepted.md)), 읽기 비용(Notion ~7ms)은 액션 수만큼 곱해진다
- 읽은 값은 `EditKeyMapper.keyStrokes(..., text:)` 로 들어가 시퀀스를 재조립한다([keyboard-adapter.md](keyboard-adapter.md) 정확화 표)
- `.skipped` 의 자체 로그는 `op`·`range`·액션을 다 아는 `.edit` 분기에 남는다 — 판정과 로그가 갈라질 자리가 없다
- `recordEdit` 은 `.groups` 일 때만 불린다. 무효로 스킵된 편집은 붙여넣기 단위 기억도 남기지 않는다

## 불변식·제약

- AX 호출은 콜백·메인 스레드에 들어오지 않는다 — 리졸버는 전용 큐, 디스패치 경로 읽기는 게시 큐. 메시징 타임아웃은 경로 불문 50ms 단일 상수이며 병적 정지를 자르는 차단기다
- `AXValue` 전체 읽기는 키당 경로에 넣지 않는다 — 비용이 문서 크기에 비례한다
- 파생 질의의 보수 방향은 균일하다 — 증명 실패는 항상 "정확화 안 함"이지 "잘못 정확화"가 아니다
- 소비자: [keyboard-adapter.md](keyboard-adapter.md)(정확화·걸러내기), [ax-adapter.md](ax-adapter.md)(확대 창 4096·`AXWindowSnapshot`). 탭 생존 불변식: [reentrancy-and-safety.md](reentrancy-and-safety.md)
