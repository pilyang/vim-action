---
last-verified: 2026-12-14
paths:
  - VimAction/AXTrustProber.swift
  - VimAction/AXTrustVerdict.swift
  - VimAction/FailureBurstCounter.swift
  - VimAction/BundledConfig
---

# auto 전략 프로브

## 흐름

```mermaid
flowchart TD
    R["그 앱의 .replace 디스패치<br/>(콜백: noteReplaceDispatch — 부기 + enqueue 만)"] --> D{"probeDecision"}
    D -->|"명시 accessibility + 계층 1"| O["override .notice 1회 (pid 당)"]
    D -->|"auto + 계층 1"| L1["즉시 untrusted<br/>.denyList / .browser (종단)"]
    D -->|"auto + pending 또는 재장전된 untrusted"| Q["프로브 전용 직렬 큐"]
    Q --> E{"요소 실증"}
    E -->|통과| G{"기하 실증"}
    G -->|통과| W{"읽기·settable 실증"}
    E -.->|"콜드 형태 실패"| WK["AXManualAccessibility 기상 (pid 당 1회)<br/>+ 백오프 재시도"]
    W -.->|"읽기 실패"| WK
    WK -.-> E
    W -->|통과| T["trusted"]
    E & G & W -->|탈락| U["untrusted"]
    T & U --> C["@MainActor 판정 캐시 (키 = pid)"]
    C --> F["콜백: effectiveStrategy(profile.strategy, verdict[pid])<br/>→ DispatchContext"]
    A[".axUnavailable (auto 라우팅 실행)<br/>게시 큐 시각 캡처 → main hop"] --> N["noteAutoAXUnavailable<br/>10초 창 안 3회 → .runtime 강등 (종단)"]
    N --> C
```

- 협력자는 `AXTrustProber` 하나다. 리졸버 밖 별도 타입이고 리졸버 큐와 다른 전용 직렬 큐를 쓴다. AX 읽기는 `AXRead` 50ms 를 상속한다
- 콜백은 캐시 조회(딕셔너리 1회)만 하고 실효 전략으로 접어 `DispatchContext` 에 싣는다. `usesAXWrite` 는 접힌 전략만 본다 — 실행 계층에 `.auto` 는 도달하지 않는다
- 판정 조회 pid 는 리졸버 `observedProcessID` 다. 같은 출처로 조회해야 게이트(번들 ID)와 리졸버(pid)가 별개 옵저버라 생기는 짝 어긋남 창이 닫힌다
- 마스터 토글 off·`config.yaml` off 앱은 `.replace` 가 없어 프로브도 없다. 설정 리로드는 `clearVerdicts` 로 캐시를 비우고, 세대 토큰이 그 전에 큐에 실린 결과를 버린다

> **why:** 판정 구조(별도 협력자·pid 수명·첫 디스패치 트리거·단조성·런타임 강등)의 근거와 기각한 대안: [20260813_auto-verdict-pid-lifetime-and-runtime-demotion.md](../../decisions/references/20260813_auto-verdict-pid-lifetime-and-runtime-demotion.md)

## 판정 계층

default-deny 다. 전부 통과해야 trusted 이고, 탈락 계층(`AXTrustProbeLayer`)은 관측 로그에 실린다.

| 계층 | 케이스 | 검사 | 재시도·기상 |
|---|---|---|---|
| 1 ⓐ 거부 목록 | `.denyList` | 코드 상수 `axTrustDenyList` = `{notion.id}`. AX 무접촉 | 없음, 종단 |
| 1 ⓑ 브라우저 클래스 | `.browser` | https URL 핸들러로 등록된 앱(`NSWorkspace.urlsForApplications(toOpen:)`). AX 무접촉 | 없음, 종단 |
| 2 요소 | `.element` | 포커스 요소 존재 + 속성 이름 목록에 `AXSelectedTextRange` | 콜드 형태 → 기상 + 재시도 |
| 3 기하 | `.geometry` | `AXSize` 1회, 짧은 변 4pt 미만 또는 미노출이면 탈락 | 없음 (확정 답변) |
| 4 읽기·쓰기 | `.readWrite` | `FocusedTextReader.read`(반경 4096 — 실행 경로와 같은 읽기 3종) + `AXUIElementIsAttributeSettable(AXSelectedTextRange)` | 읽기 실패만 콜드 형태. settable=false 단독은 확정 답변 |

- 계층 1 은 auto 에만 적용된다. 명시 `strategy: accessibility` 가 이기고 override 는 pid 당 `.notice` 1회다
- 브라우저 집합은 앱 시작 시 1회 계산해 생성자로 주입한다. 생성자 기본값은 빈 집합이고 라이브 조회는 `forCurrentEnvironment()` 의 프로덕션 분기뿐이다 — 테스트가 개발 머신의 브라우저 목록을 물려받지 않는다
- 요소 실증은 리졸버 family 값을 재사용하지 않고 같은 검사를 다시 한다. 리졸버는 수정하지 않는다
- 값을 바꾸는 쓰기 왕복과 visible 정합 검사는 없다. 신호(`AXTrustProbeSignals`)는 Bool 만 싣는다 — 창 본문이 로그로 새는 경로가 타입 수준에서 막힌다
- 콜드 형태(`isColdFormFailure`) = 요소 없음·미노출·읽기 실패. 기상을 쓴 실행은 재시도 4회(`postWakeRetryCount`), 대기는 `coldRetryDelay << n`(200·400·800·1600ms), 이미 깨운 앱은 2회(`coldRetryCount`). 판정은 마지막 수집의 신호로 낸다
- Slack·Heynote 는 기상 뒤에도 계층 4 에서 탈락한다 — 문서 끝을 포함하는 `AXStringForRange` 창을 `noValue` 로 거부한다. 같은 Chromium 인 Google Docs 는 거부하지 않아 Chromium 공통 성질이 아니라 그 요소들의 사정이다(실측)
- 요소가 https `AXWebArea` 하위인지 보는 per-element 판정 (예정 — `per_element` 스키마와 함께)

> **why:** 신호 구성(기하 축, settable, 왕복·visible 제외)의 근거: [20260818_auto-probe-default-deny-signals.md](../../decisions/references/20260818_auto-probe-default-deny-signals.md). 계층 1 두 축: [20260818_auto-probe-layer1-deny-list-and-browser-class.md](../../decisions/references/20260818_auto-probe-layer1-deny-list-and-browser-class.md). 기상 트리거와 백오프: [20260814_probe-electron-tree-wake.md](../../decisions/references/20260814_probe-electron-tree-wake.md)

## 판정 수명과 강등

| 판정 | 라우팅 | 바뀌는 길 |
|---|---|---|
| pending (캐시 부재) | keyboard | 프로브 완료 |
| untrusted (계층 2~4) | keyboard | 앱 활성화가 재프로브 자격을 재장전(즉시 프로브 아님), 다음 `.replace` 가 재프로브. pid 당 `reProbeAttemptCap`(3)회 |
| untrusted (`.denyList`·`.browser`·`.runtime`) | keyboard | 없음 — `Entry.isTerminal`. 앱 재실행만 백지로 되돌린다 |
| trusted | accessibility 와 동일 | 런타임 강등만 |

- 캐시 키·수명은 pid 다. `didTerminateApplication` 이 엔트리를 회수한다 — 회수가 없으면 pid 재사용이 낡은 판정을 무관한 앱에 승계시킨다
- `update`(프로브 완료 전용)에는 단조성 가드가 있다: trusted 를 내리지 않고, 종단 판정을 덮지 않는다
- 강등 진입점 `noteAutoAXUnavailable` 은 `update` 와 나란한 별도 간선이고, trusted 를 내리는 유일한 경로다. 창은 `FailureBurstCounter`(`demotionWindow` 10초, `demotionThreshold` 3)를 그대로 재사용한다
- 신호는 어댑터 `.axUnavailable` 분기가 auto 라우팅일 때만 낸다. 시각은 게시 큐에서 캡처한다(`reportFailure` 와 같은 배선 — [reentrancy-and-safety.md](reentrancy-and-safety.md))
- 실패한 그 액션은 접히고 다음 키의 콜백 접기가 untrusted 를 읽는다. 되읽어 검증 불일치는 강등 신호가 아니다(관측 버킷만)
- keyboard 로 진입한 Visual 세션 중 판정 착지는 세션 경로 pin 이 막는다. AX 로 pin 된 세션 × 강등은 미결 질문이다([strategy-dispatch.md](strategy-dispatch.md)) — 그 세션의 파괴 축 `.edit(op, .selection)` 은 위임 직전 재검증 가드가 강등 뒤에도 잡는다(기준이 `sessionPath` — [ax-adapter.md](ax-adapter.md))
- 선택 보고의 진실성은 프로브가 볼 수 없다(프로브 시점에 살아 있는 선택이 없다). 검출자는 런타임 Visual 자가 검증과 위임 직전 재검증이다

## 관측

사후 판독용이라 전부 `.notice`(디스크 영속, `log show` 로 회수)다. 레벨 정책은 [reentrancy-and-safety.md](reentrancy-and-safety.md).

| 로그 | 내용 |
|---|---|
| 판정 전이 | 번들 ID + 판정 + 탈락 계층. 실제 전이에만 |
| auto 발 `.axUnavailable` 요약 | 출처 라벨 포함. 명시 accessibility 의 같은 스킵은 DEBUG 라 섞이지 않는다 |
| 강등 | 1줄이 판정 전이와 강등 이벤트를 겸한다 |
| untrusted 프로브 완료 | 신호 Bool 5종(요소·노출·기하·읽기·settable) + 기상 여부 + 재프로브 횟수. untrusted → untrusted 재프로브는 전이 로그에 잡히지 않는다 |
| 계층 1 override | 명시 accessibility 가 계층 1 을 이겼다. pid 당 1회 |

메뉴바는 "Frontmost:" 줄 아래에 `Strategy: AX / Keyboard / probing…` 1줄을 그린다.

- 문구는 순수 함수 `strategyStatusText(declared:verdict:)` 다. 실효 전략 접기는 pending 과 untrusted 를 둘 다 keyboard 로 접어 쓸 수 없다
- 조회 pid 는 게이트의 비자신 짝 `lastNonSelfProcessID` 다(디스패치 경로는 계속 리졸버 pid). 메뉴를 열면 VimAction 이 최전면이 될 수 있어 리졸버 pid 로는 자기 pid 의 pending 이 표시된다
- `AXTrustProber` 는 `@Observable` 이고 발화는 실제 엔트리 변이에만 일어난다

## 번들 기본 전략

- `AppProfile.defaultStrategy` = `auto`, 단일 상수다. 파서 기본값(필드 없음)과 프로파일 부재 경로(`ResolvedProfile.noProfile`)가 함께 소비한다
- `ResolvedProfile.empty` 는 builtIn 재조회 센티널이라 keyboard 로 남는다. 매퍼는 전략을 보지 않아 동작 차이가 없다
- 전역 off 수단은 앱별 프로파일 명시와 마스터 토글뿐이다. `config.yaml` 전역 전략 키는 없다([profiles-and-config.md](profiles-and-config.md))

> **why:** auto 의 자리는 기본값이다. 앱 단위 opt-in auto 는 가치가 얇다 — AX 를 믿으면 `accessibility` 를 명시하면 되고, "모르니 알아서"가 필요한 자리가 곧 기본값이다. keyboard 기본은 검증 기간의 과도기였다.

## 불변식·제약

- 판정 캐시는 프로브로는 trusted 방향으로만 움직인다. 반증은 런타임 강등뿐이고 종단이라 판정이 왕복하는 경로가 없다
- 프로브의 AX 호출은 프로브 전용 큐 위에서만 한다 — 콜백·메인 스레드 AX 무접촉 불변식을 상속한다. 기상 쓰기도 `AXWriter` 단일 통로를 지난다
- 계층 1 은 auto 에만 적용된다. 명시 전략은 판정을 보지 않는다
- 판정 실패의 대가는 완전 기능인 keyboard 다. auto 는 점진 강화이지 "실패하면 무동작"이 아니다
- 단위 테스트(XCTest)에서 `forCurrentEnvironment()` 는 격리된 `NotificationCenter` 와 드롭 schedule 을 쓴다 — 라이브 AX 접촉과 기상 쓰기가 없다. 프로브 동작을 검증하는 테스트는 seam 을 명시 주입한다
