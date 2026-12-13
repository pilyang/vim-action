---
last-verified: 2026-12-13
paths:
  - VimAction/ActionExecutor.swift
  - VimAction/KillSwitchTap.swift
  - VimAction/ExecutionAbortLatch.swift
  - VimAction/TapPortBox.swift
  - VimAction/MenuBarIndicator.swift
---

# 재진입과 안전장치

시스템 내 위치는 [system-overview.md](system-overview.md), 합성 시퀀스 생성은 [keyboard-adapter.md](keyboard-adapter.md), AX 실패 분류·효과는 [ax-adapter.md](ax-adapter.md) 에 있다.

## 흐름

```mermaid
sequenceDiagram
    participant KBD as Keyboard 어댑터
    participant EX as ActionExecutor
    participant TAP as CGEventTap

    KBD->>EX: CGEvent 시퀀스
    EX->>EX: userData 마커 찍기
    EX->>TAP: CGEvent.post(.cgSessionEventTap)
    TAP->>TAP: 마커 확인 → 재해석 없이 통과
    Note over TAP: 마커 없으면 무한 루프!
```

## 출력 통로

| 프리미티브 | 단일 통로 | 마커 |
|---|---|---|
| 합성 `CGEvent` 게시 | `ActionExecutor` | 게시 전에 `setIntegerValueField(.eventSourceUserData, …)` 로 찍는다. 마커는 이 통로만의 책임이다 |
| AX 속성 쓰기 | `AXWriter` (요소는 `AXRead.focusedElement` — 50ms 상수가 쓰기에도 상속) | 없다 — AX 쓰기는 탭으로 되돌아오지 않는다 |
| `NSPasteboard` | `PasteWiseResolver` / `Clipboard` seam | 없다 |

- 우회 경로가 생기면 감사할 수 없다는 규칙은 통로마다 같다. 실패 보고의 수렴 지점은 통로가 아니라 어댑터다

## 완화책

아래 여덟 개는 의존 순서이고 전부 유지한다. 권한은 매 실행 `AXIsProcessTrustedWithOptions` 로 확인하고, 없으면 이벤트 탭 설치를 거부한다.

> **why:** 버그 있는 전역 키 탭은 사용자를 키보드에서 완전히 차단할 수 있어 안전장치는 타협 불가다. 메인 탭 안에서 감지하면 킬스위치가 버그와 함께 죽으므로 별도 탭이다. 킬스위치가 새 키 가로채기만 막고 이미 게시된 출력을 못 멈추면 절반만 작동한다 — 버스트는 `Cmd-X` 로 끝나는 파괴적 폭주일 수 있어 중단 수단(#7)은 킬스위치와 같은 등급이다.

### 1. 킬스위치

```mermaid
flowchart LR
    K["Ctrl-Opt-Cmd-Esc keyDown"] --> CB["KillSwitchTap 콜백<br/>(전용 스레드)"]
    CB -->|shouldSwallow| T["triggerKillSwitch"]
    T --> A["executionAbort.invalidate()<br/>(dedupe 앞·무조건)"]
    A --> L["킬 요청 래치 test-and-set<br/>(이미 서 있으면 반환)"]
    L --> D["① 메인 탭 포트 tapEnable(false)"]
    D --> H["② main.async → isInterceptionEnabled = false"]
    H --> P["③ persistInterceptionEnabled(false)"]
```

- 설치는 `kCGHIDEventTap` 의 `.headInsertEventTap` 능동 탭이고, 생성이 실패하면 `.cgSessionEventTap` 에 1회 폴백한다. 소스는 전용 `Thread` 의 자체 `CFRunLoop` 에 붙어 메인 스톨 중에도 배달된다
- 세션 폴백에서는 나중에 삽입된 탭이 먼저 받는다 — `EventTapController.onTapInstalled` 훅이 메인 탭 (재)설치마다 킬 탭 설치를 그 뒤에 잇는다
- 발동은 단방향 off 이고 복귀는 메뉴바 토글뿐이다. ② 의 didSet 이 엔진 리셋·워치독 정지·글리프를 맡고 킬 전용 off 경로는 없다
- ③ 영속만은 킬 경로가 didSet 과 같은 함수로 직접 한다(메인 스톨 중엔 ② 가 착지하지 않는다). 함수 말미인 것이 계약이다 — `cfprefsd` XPC 라 유일하게 블록될 수 있다
- 킬 요청 래치는 ① 직전에 서고 토글 on 복귀에서만 내려간다. 콜백 재활성화·워치독 틱이 게이트 대상이다
- 콤보 판정은 keycode 53 + 의도 modifier 5종 정확 일치이고 상태 비트는 무시한다. 부분 콤보는 시스템으로 새어 나간다 (수용)
- 술어는 `shouldSwallow`(마커 아님 + 콤보) 하나다. 삼킨 콤보는 오토리핏까지 전부 발동 경로로 가고, 1회성은 래치 test-and-set 이 보장한다
- 킬 탭에는 전용 워치독이 없다. 활성화 검증 2지점(`tapIsEnabled`)이 실패하면 `fault` + `Installation.failed` 로 강등한다
- Settings 의 읽기 전용 "Kill Switch" 행이 설치 지점(HID / 세션 폴백 / 활성화 실패 / 미설치)을, 각주가 콤보를 안내한다. 단축키 커스터마이즈 UI 는 없다

> **why:** 안전장치가 조용히 부재하는 것이 이 기능의 가장 위험한 실패 모드라 설치 지점을 UI 에 노출한다. 발동 의미론: [20260801_kill-switch-trigger-semantics.md](../../decisions/references/20260801_kill-switch-trigger-semantics.md). 설치·스레드·검증: [20260726_kill-switch-tap-installation-lifecycle.md](../../decisions/references/20260726_kill-switch-tap-installation-lifecycle.md)

### 2. 예외 폭주 자동 off

- 실행 계층의 실패는 전부 `EventTapController.reportExecutionFailure` 로 모인다. 보고 지점은 어댑터뿐이고 엔진은 throw 하지 않는다
- 판정은 시간 주입 순수 타입 `FailureBurstCounter` 다. 슬라이딩 창(기본 1초)에서 5회 이상이면 트립하고 창을 비운다. 트립 효과는 `isInterceptionEnabled = false` 대입뿐이고 알림은 글리프 변화 + `fault` 1건이다
- 보고 단위는 원인 키 입력 1건당 최대 1회다. 보고 의미론은 "실행을 시도했는데 깨졌다" 로 한정한다. 미구현 액션은 실패가 아니라 스킵 + DEBUG 로그다

> **why:** 카운트는 액션 반복으로 전개되어 액션별로 보고하면 한 근본 원인이 사용자가 친 숫자만큼 세어진다. 미지원을 실패로 세면 정상 연타가 자동 off 를 트립한다. 미검증 두 가지(오토리핏 keyDown, 트립의 재시작 영속)는 `FailureBurstCounter` 상수 주석에 있다.

### 3. AX 배치·타임아웃

- AX 호출은 콜백·메인 스레드에 들어오지 않는다. 리졸버는 전용 큐, 디스패치 읽기는 게시 큐에서 한다. 타임아웃은 경로 불문 50ms 단일 상수다. 탭 생존은 캡 값이 아니라 배치가 지킨다 ([20260802_ax-reads-off-main-50ms-timeout.md](../../decisions/references/20260802_ax-reads-off-main-50ms-timeout.md), [focus-and-dispatch-reads.md](focus-and-dispatch-reads.md))

### 4. SIGTERM 정리

- 종료 전에 탭을 제거한다. 메인 탭과 킬 탭이 각자 `willTerminate` 옵저버로 자기 탭만 정리한다 (생명주기 비공유). 킬 탭은 런루프 소스를 따로 제거하지 않는다. 포트 invalidate 가 소스를 무효화해 전용 스레드의 `CFRunLoopRun` 이 스스로 반환한다

### 5. 보안 입력 인식

- Secure Event Input 은 이벤트 배달만 억제하고 탭 활성화에는 관여하지 않는다 (실측)
- 워치독은 SEI 여부와 무관하게 재활성화를 먼저 시도하고, `IsSecureEventInputEnabled()` 는 그것이 실패한 뒤에만 본다
- `Status.secureInput` 은 "재활성화 실패 + SEI 동시 관측" 이고 `.failed` 의 하위 표시 구분이다 (메뉴바 `lock.square`). 원인 판정이 아니라 덜 놀라운 표시다 ([20260726_secure-input-delivery-only-revive-first.md](../../decisions/references/20260726_secure-input-delivery-only-revive-first.md))

메뉴바 글리프 우선순위 (`AppState.menuBarGlyph`, 파생 값들도 같은 사다리):

| 순위 | 상태 | 글리프 |
|---|---|---|
| 1 | 탭 고장 | `square.dashed` |
| 2 | 마스터 토글 off | `square.slash` |
| 3 | 앱별 disabled | `minus.square` |
| 4 | Secure Input | `lock.square` |
| 5 | 그 외 | 모드 글리프 |

- 넓은 상태가 좁은 상태를 이기고, 사용자 의도(영구)가 OS 의 일시 억제를 이긴다
- 앱별 disabled 의 표시 판정은 `FrontmostAppGate.lastNonSelfBundleID`, 게이트 판정은 `frontmostBundleID` 다 — 축 분리 ([profiles-and-config.md](profiles-and-config.md))
- fill 은 "키 차단 여부" 축이라 통과 상태인 `minus.square` 는 미채움이다

> **why:** 앱별 off 에 `square.slash` 를 재사용하지 않는다. 전역 off(메뉴바 토글)와 이 앱 off(`config.yaml`·'Disable for This App')는 해제 행동이 다르다.

### 6. 탭 자동복구 워치독

- 콜백의 `tapDisabledBy*` 재활성화는 완전 정지·장기 스톨에서 무력하다. 백그라운드 타이머가 `CGEventTapIsEnabled()` 를 2초 폴링해 정지·스톨이 풀린 뒤 죽은 채 방치된 탭을 다시 켠다
- 스톨 "중" 에는 재활성화를 보류한다 (스톨 게이트 — 직전 status 홉 미소비를 신호로 틱 스킵). 스톨 중 되살린 탭은 키를 처리하지 못한 채 잡아두기만 한다
- status 홉은 FIFO(`main.async`)다. 토글 off 의 최종 disable 은 워치독 시리얼 큐 뒤에 게시해 in-flight 틱 경합을 봉인한다

### 7. 실행 중단 래치

```mermaid
flowchart LR
    U["새 사용자 입력<br/>handleKeyDown"] -->|invalidate| L["ExecutionAbortLatch<br/>(세대 카운터)"]
    O["마스터 토글 off<br/>didSet 맨 앞"] -->|invalidate| L
    K["킬스위치<br/>triggerKillSwitch 맨 앞"] -->|invalidate| L
    S["sink: dispatch 시점 beginRun()<br/>(탭 콜백 스레드)"] -->|세대 받기| L
    A["어댑터 청크 루프<br/>(게시 큐)"] -.->|"isCurrent(run)"| L
```

- 무효화는 세대만 올리고 해제 API 가 없다 — 새 실행이 이전 실행을 밀어내므로 해제 누락으로 영구 보류되는 고장이 구조적으로 없다. 소유자는 컨트롤러이고 게시 sink 팩토리에 주입된다
- `beginRun()` 은 게시 큐 밖(탭 콜백 스레드)에서 불려야 한다. 큐 안이면 이미 도는 버스트가 끝난 뒤에야 세대가 오른다
- 소비는 어댑터의 청크 게시다: 8 키스트로크(16 이벤트)씩 게시하고 `CGEvent` 생성도 청크 단위로 미룬다. 첫 청크는 지연 없이 나가고 두 번째 청크부터 2ms 간격이다. 두 값은 도그푸딩 조절값이다
- 중단 재확인은 각 청크의 페이싱 뒤·게시 직전이다. 앞이면 페이싱 수면 중 온 무효화를 놓쳐 1청크 폭의 순서 역전이 난다. 남는 것은 무효화 순간 이미 게시 중이던 in-flight 꼬리(≤1 스트로크)뿐이다 (수용)

> **why:** 지연이 중단을 가능하게 하는 장치다. `CGEvent.post` 는 배달만 걸고 즉시 돌아오므로 간격이 없으면 끊을 잔여가 남지 않는다. 세대 카운터를 택하고 Bool 래치·`DispatchWorkItem.cancel()` 을 기각한 이유는 `ExecutionAbortLatch` 주석에 있다.

### 8. 가로채기 마스터 토글

- 메뉴바의 `isInterceptionEnabled` 다. off 는 `tapEnable(false)` 로 스트림을 놓고(포트 유지) 엔진 Insert 리셋 + 워치독 정지 + 콜백 재활성화 게이트까지 한다
- on 복귀는 선제 `tapEnable(true)` 1회다. `Status.running` 은 "탭 설치·헬스 정상" 을 뜻하고 on/off 와 직교한다

> **why:** 통과만 시키면 앱이 오동작할 때도 모든 키가 콜백을 왕복한다. off 는 그 왕복을 실제로 끊는다.

## 실행 배선과 실패 보고

```mermaid
flowchart LR
    CB["탭 콜백<br/>.replace — 원본 삼킴"] --> SK["실행 sink<br/>(reportFailure:)"]
    SK --> KA["KeyboardAdapter<br/>(reportExecutionFailure:now:)<br/>게시 직렬 큐"]
    KA --> EX["ActionExecutor"]
    KA --> AW["AXWriter"]
    KA -->|AX 쓰기 결과| FX["axWriteEffects(bundleID:)<br/>execute 1회 수명"]
    FX -->|"report(at:)"| H["컨트롤러 클로저<br/>main.async 홉"]
    H --> R["reportExecutionFailure(at:)"]
```

- `CGEvent` 생성과 게시는 같은 컨텍스트(게시 직렬 큐)여야 한다. 컨트롤러는 sink 클로저 하나만 알고, 큐의 소유자·수명이 곧 그 클로저다
- 실행 중단 래치만은 컨트롤러가 소유해 sink 팩토리에 주입한다. sink 가 dispatch 마다 세대를 받아 어댑터에 중단 질의 클로저로 넘기므로 `dispatchActions` 시그니처는 그대로다
- 기본 sink 와 앱 게이트는 XCTest 하위에서 무해한 것으로 바꿔치기된다. 그냥 두면 테스트가 실제 키를 머신에 주입하거나, disable 앱(Ghostty) 터미널에서 게이트가 켜져 결정 테스트가 뒤집힌다 ([20260726_m2-execution-wiring-shape.md](../../decisions/references/20260726_m2-execution-wiring-shape.md))
- 실행 범위는 v1 어휘 전체다. 매퍼가 `nil` 을 내는 것(aw·따옴표·괄호쌍 오브젝트 — 양 경로 공통, 조건 미충족 시의 `V`→`v` 전환)만 미지원 스킵 + DEBUG 로그다. 게시 전 게이트는 요소 걸러내기와 비-QWERTY 레이아웃 가드 두 축이다 ([keyboard-adapter.md](keyboard-adapter.md))
- 스크롤 반복은 엔진이 33 으로 클램프한다. 액션당 수십 타로 증폭되는 유일한 어휘라 1,000 클램프를 우회하기 때문이다 (근거는 엔진의 `maxScrollCount` 주석)
- 첫 실호출 보고 경로는 `AXWriter` 쪽이다. Keyboard 게시 경로는 오류를 돌려주지 않아 보고가 없다. 분류는 default-deny 화이트리스트다. 실보고는 `.failure` 만이고 `.illegalArgument`·`.cannotComplete` 는 관측·경합 스킵으로 확정이다 ([ax-adapter.md](ax-adapter.md))
- 실패 시 keyboard 폴백이 없고, 첫 실패에서 execute 잔여를 통째로 스킵한다 (보고 1회의 구조 보장). `AXWriteEffects` 는 분류 결과를 보고·요약 로그·전용 버킷으로 바꾸는 유일한 자리다. 보고는 인스턴스당 1회로 접힌다
- 실패 시각은 게시 큐에서 캡처해 `at:` 으로 넘긴다. auto 강등 신호(`noteAutoAXUnavailable`)도 같은 배선이다

> **why:** 메인 스톨 뒤 홉이 뭉쳐 착지할 때 착지 시각으로 세면 거짓 트립이 난다. 관련 결정: [20260813_ax-write-failure-whitelist-no-fallback-axes.md](../../decisions/references/20260813_ax-write-failure-whitelist-no-fallback-axes.md)

**stale 선택 위험**: 엔진은 Visual 에서 탈출 콤보를 받으면 `clearSelection` 없이 passthrough + Insert 로 빠진다. 결정이 배타적이라 남는 화면 선택은 수용한다 ([20260723_visual-output-contract.md](../../decisions/references/20260723_visual-output-contract.md), [20260813_normal-cancel-escape-modifier-policy.md](../../decisions/references/20260813_normal-cancel-escape-modifier-policy.md)). 그래서 살아 있는 선택이 Normal 로 넘어올 수 있고, Normal `x`(`Shift-→, Cmd-X`)가 그 선택을 통째로 잘라낸다(마우스 선택도 같은 경로). 아래 원자 그룹 ② 가 여기서 나왔다.

## 관측 로그 레벨 정책

- 사후 판독 관측의 레벨은 전부 `.notice`(default — 디스크 영속)다. `.info` 는 macOS 가 메모리에만 두다 버려 `log show` 로 회수되지 않는다. 회수는 `log show --predicate 'subsystem == "dev.pilyang.VimAction"'`(기본 레벨로 충분), 실시간은 `log stream --level debug`
- AX 요약 로그는 클래스마다 레벨이 갈리고 클래스별 레벨이 곧 계약이다 (`AXWriteEffects` 의 요약 표 — `.failure` 류 = error, 관측 데이터 = 상시, 스킵류 = DEBUG)
- 상시 관측 버킷: `.illegalArgument` 요약, 되읽어 검증 불일치, AX pin Visual 세션의 위임 직전 가드 불일치 스킵(번들 ID 포함 — "가드 불일치가 잦으면 수렴 폴링 재검토" 의 판정 데이터. 가드의 읽기 실패 스킵은 DEBUG)
- auto 프로브의 릴리스 생존 관측 4종(판정 전이·auto발 `.axUnavailable` 요약·강등·프로브 완료)은 [auto-strategy-probe.md](auto-strategy-probe.md)

> **why:** 일반 사용자 머신에도 남겨 지원 흐름에서 `log show` 한 줄로 회수하려는 것이다. `log config` 영속 설정(도그푸딩 머신에만 남는다)과 `.error` 승격(오류 채널 오염)은 기각했다. 영속돼도 무해한 것은 프로브 신호가 Bool + 번들 ID 뿐인 타입 계약(`AXTrustProbeSignals`) 덕이다.

## 불변식·제약

- 탭 콜백의 동기 구간은 "번역 + 순수 엔진 step + 캐시된 컨텍스트 읽기" 까지만이다. OS 탭 타임아웃은 콜백 스레드와 무관해 탭 생존은 스레드 배치가 아니라 이 불변식이 지킨다 ([20260725_tap-main-runloop-and-callback-light.md](../../decisions/references/20260725_tap-main-runloop-and-callback-light.md))
- 이벤트 게시는 반드시 `ActionExecutor` 를 거친다 — "프리미티브당 통로 하나" 가 공통 규칙이고, 우회 경로가 생기면 마커 불변식을 감사할 수 없다
- `ActionExecutor` 와 `SyntheticEventMarker` 는 스레드 자유 타입이다(타입 단위 `nonisolated`, `ActionExecutor` 는 `Sendable` 명시). 게시는 콜백 밖 직렬 큐에서, 마커 판독은 메인 탭 콜백과 킬 탭 전용 스레드 양쪽에서 일어난다. 게시 클로저 계약은 `@Sendable (CGEvent) -> Void` 다
- 합성 `CGEvent` 는 `post` 를 호출하는 그 컨텍스트(직렬 큐)에서 만든다 — `CGEvent` 는 `Sendable` 이 아니다. 우회(`nonisolated(unsafe)`)가 필요해졌다면 이 계약을 재검토할 시점이다 ([20260726_action-executor-nonisolated-sendable.md](../../decisions/references/20260726_action-executor-nonisolated-sendable.md))
- 마커 없는 합성 이벤트는 존재하지 않는다. 마커를 빠뜨리면 탭이 자기 출력을 재해석해 무한 루프가 된다. 마커 확인은 `handleKeyDown` 의 최우선 판정이다 — 어떤 상태 가드보다 앞
- 안전장치 탭은 메인 탭과 생명주기를 공유하지 않는다. 메인 탭의 off/failed/재설치와 무관하게 살아 있고, 정리 시점은 앱 종료뿐이다
- 킬 탭 콜백은 메인 격리를 가정하지 않는다. 메인과 공유하는 상태(탭 포트, 킬 요청 래치)는 전부 잠금을 거친다 (`TapPortBox`, `OSAllocatedUnfairLock`)
- 킬 요청 래치가 서 있으면 아무도 탭을 되살리지 않는다 — 콜백 재활성화와 워치독 틱 둘 다 게이트 대상이다
- 실행 중단 래치의 무효화는 마커 가드 뒤다. 앞에 두면 우리가 게시한 합성 이벤트가 자기 버스트를 끊는다 (항상 첫 청크 만에 죽는 조용한 고장)
- 실행 중단은 결정 종류를 가리지 않는다. passthrough·swallow·replace 전부가 잔여를 폐기한다 — 버스트 중 passthrough 타이핑이 문서를 오염시키는 순서 역전이 실증 근거다

청크 경계는 원자 그룹 사이에만 온다:

| 그룹 | 묶는 범위 | 갈라지면 |
|---|---|---|
| ① | 액션 1개의 전체 시퀀스 | 선택만 만들고 `Cmd-X` 가 안 나가는 파괴적 실행 |
| ② | `.edit(_, .selection)` 과 뒤따르는 `clearSelection` (판정은 액션 진입 시점) | 살아 있는 선택이 Normal 로 넘어온다 |
| ③ | `.paste` 의 `접두 + 첫 Cmd-V` | 붙여넣기 없이 캐럿만 움직인다 |
| ④ | 하이브리드의 `AX 접두 쓰기(및 되읽어 검증) + 첫 게시 그룹` | AX 로 쓴 선택이 화면에 잔류한다 |

- ④ 의 래치 질의는 접두 쓰기 직전까지만이다. 접두가 캐럿 이동뿐인 `.openLine`·`.paste` 도 같다 — 액션별로 가르면 ④ 가 표가 되고 얻는 것은 1타 분 반응성뿐이다
- ④ 가 덮는 것은 첫 그룹까지다. 다중 그룹 하이브리드(`.paste`)의 둘째 그룹부터는 ③ 과 같은 모양이다
- `.paste` 만 액션 내부가 갈라진다. 카운트가 곱해지는 유일한 액션이라 매퍼(`pasteStrokeGroups`)가 직접 그룹을 낸다. 다른 액션은 평평한 `[KeyStroke]?` 를 어댑터가 단일 그룹으로 감싼다
