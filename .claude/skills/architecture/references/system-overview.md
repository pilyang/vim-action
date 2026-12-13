---
last-verified: 2026-12-13
paths:
  - VimAction/EventTapController.swift
  - VimAction/KeyTranslator.swift
  - VimAction/TapPortBox.swift
---

# 시스템 개요

## 흐름

```mermaid
graph LR
    KB[Keyboard] --> Tap[CGEventTap<br/>kCGSessionEventTap]
    Tap --> Engine["모드 엔진<br/>(Insert/Normal/Visual)"]
    Engine -->|VimAction| Dispatcher[전략 디스패처]
    Dispatcher --> AX["Accessibility 어댑터<br/>(AXUIElement)"]
    Dispatcher --> KBD["Keyboard 어댑터<br/>(CGEvent 합성)"]
    AX --> Exec[ActionExecutor]
    KBD --> Exec
    Exec -->|"합성 이벤트 (마커 포함)"| Tap

    Resolver["포커스/컨텍스트 리졸버<br/>NSWorkspace + AXObserver"] -.-> Dispatcher
    Profile["프로파일 로더<br/>~/.config/vim-action/*.yaml"] -.-> Dispatcher
    Failsafe["안전장치 킬스위치<br/>별도 CGEventTap (HID)<br/>전용 스레드 런루프"] -.->|모든 것을 우회| Tap
```

키 입력은 단일 `CGEventTap`(kCGSessionEventTap)으로만 진입한다. 순수 Swift 모드 엔진이 이를 추상 `VimAction`으로 해석하고, 전략 디스패처가 앱/요소별로 Accessibility 실행과 Keyboard(합성 이벤트) 실행 중 하나를 고른다.

> **why:** 진입점을 하나로 고정하면 그 아래 전체가 순수 Swift 로 남아 단위 테스트가 된다. 해석과 실행을 나누면 `VimAction` 생산자는 엔진 하나, 소비자는 교체 가능한 어댑터 둘이 되어 두 전략을 다루기 쉽다.

## 컴포넌트

| 컴포넌트 | 책임 | 상세 reference |
|---|---|---|
| 이벤트 탭 | 유일한 키 입력 진입점. 마커 확인, 엔진 결정(삼키기/통과/대체) 적용 | [reentrancy-and-safety.md](reentrancy-and-safety.md) |
| 킬스위치 탭 | 안전장치 콤보 전용 별도 탭. HID 최고 우선순위 + 전용 스레드 런루프라 메인이 스톨해도 발동한다 | [reentrancy-and-safety.md](reentrancy-and-safety.md) |
| 모드 엔진 | `Key` → `VimAction` 해석. 실행 방법은 전혀 모름 | [mode-engine.md](mode-engine.md) |
| 포커스/컨텍스트 리졸버 | 포커스 요소 계열 캐싱 + 디스패치 경로 창 읽기 | [focus-and-dispatch-reads.md](focus-and-dispatch-reads.md) |
| 전략 디스패처 | `VimAction`마다 AX vs Keyboard 선택 (auto는 프로브 판정) | [strategy-dispatch.md](strategy-dispatch.md), [auto-strategy-probe.md](auto-strategy-probe.md) |
| 어댑터 2종 | 선택된 전략의 실행 | [ax-adapter.md](ax-adapter.md), [keyboard-adapter.md](keyboard-adapter.md) |
| ActionExecutor | 모든 이벤트 게시의 단일 통로. 재진입 마커 강제 | [reentrancy-and-safety.md](reentrancy-and-safety.md) |
| 프로파일 로더 | YAML 설정 로드/수동 리로드 | [profiles-and-config.md](profiles-and-config.md) |
| 앱 셸 | 메뉴바·설정 창·Dock 아이콘·자동 시작·Sparkle·온보딩 | [app-shell.md](app-shell.md) |
| 온스크린 인디케이터 | 모드 라벨 오버레이 | [mode-indicator-overlay.md](mode-indicator-overlay.md) |

## 탭 배선

- 메인 탭은 처음부터 active tap(`.defaultTap`)이고, 마스크는 keyDown + flagsChanged 다. flagsChanged 는 무수정 통과한다 — modifier 는 keyDown 의 flags 로 이미 엔진에 간다
- run-loop 소스는 메인 런루프에 붙는다. 콜백은 그래서 `MainActor.assumeIsolated` 로 메인 격리를 가정한다
- `EventTapController.handleKeyDown` 의 판정 순서: 마커 통과 → 실행 중단 래치 무효화 → 마스터 토글 off 통과 → 앱 게이트 통과 → `KeyTranslator` (nil 이면 통과) → `VimEngine.handle` → 결정 적용
- 결정 적용: passthrough = 원본 통과, swallow = `nil`, replace = 원본을 삼키고 actions 를 주입된 **실행 sink** 로 넘긴다. sink 가 게시 직렬 큐 위에서 어댑터를 부른다 ([20260726_m2-execution-wiring-shape.md](../../decisions/references/20260726_m2-execution-wiring-shape.md))
- 앱 수준 게이트(config.yaml off 목록)는 엔진 진입 전이다 ([strategy-dispatch.md](strategy-dispatch.md))
- 메뉴바 마스터 토글(`isInterceptionEnabled`)이 가로채기 on/off 를 지배하고, 백그라운드 워치독이 조용히 죽은 탭을 폴링·복구한다 ([reentrancy-and-safety.md](reentrancy-and-safety.md))
- 메인 탭 포트는 `TapPortBox`(잠금 상자)에 둔다 — 킬 탭 스레드가 발동 시 같은 포트를 읽어 즉시 비활성화한다

> **why:** 탭을 전용 스레드로 옮기지 않는다. OS 탭 타임아웃은 콜백 스레드와 무관하게 발동하므로 탭 생존은 콜백 경량 불변식이 지킨다. 재검토 조건: [20260725_tap-main-runloop-and-callback-light.md](../../decisions/references/20260725_tap-main-runloop-and-callback-light.md)

## CGEvent → `Key` 번역

`KeyTranslator`(앱 타깃, `@MainActor`)가 탭 계층의 정규화를 맡는다.

| 입력 | 처리 |
|---|---|
| keyDown 외 타입 | `nil` — 비키보드 이벤트의 keycode 필드는 0(= `a`)으로 읽혀 오번역된다 |
| 특수키 (Esc·Return·Tab·Space) | keycode 로 먼저 판별 |
| 문자키 | `UCKeyTranslate` + ASCII-capable 레이아웃. base 유도에는 shift 만 반영하고 ctrl·opt·cmd 는 `modifiers` 로 따로 싣는다 (capsLock·fn 무시) |
| 번역 불가 (빈 출력·데드키 진행·제어문자·PUA·다중문자·UInt16 밖 keycode) | `nil` |

- 계약: `nil` 이면 호출측은 이벤트를 무조건 통과시킨다. 임의의 `CGEvent` 에 답이 정의된 total function 이다
- 레이아웃 `Data` 는 캐시하고, 입력 소스 변경 분산 노티(선택 소스·enabled 목록 두 축)로 무효화한다. `UCKeyTranslate` 실패 시 캐시를 버린다
- 비-QWERTY 출력 쪽 판별(`hasQwertyCommandKeys`)과 역조회 표도 여기 있다. 레이아웃 캐시를 채울 때마다 함께 갱신되고 게시 큐의 어댑터가 읽는다 ([keyboard-adapter.md](keyboard-adapter.md))

> **why:** ASCII-capable 레이아웃이라야 한글 입력 소스에서도 Normal 키가 살아 있고 Dvorak 같은 대체 레이아웃도 존중된다. 이유와 기각한 대안은 `KeyTranslator` 타입 주석에 있다. 노티를 selector + `.deliverImmediately` 로 받는 이유(LSUIElement 앱은 사실상 항상 비활성)도 등록 지점 주석에 있다.

## 불변식·제약

- 키 입력 진입점은 메인 `CGEventTap` 하나뿐이다 (안전장치 탭은 예외 — 가로채기가 아닌 킬 스위치 전용)
- 해석(엔진)과 실행(어댑터)은 분리되어 있으며, `VimAction` 생산자는 엔진 하나다
- 콜백의 동기 구간은 번역 + 순수 엔진 step + 캐시 읽기까지다. AX 호출·게시는 콜백 밖이다 ([reentrancy-and-safety.md](reentrancy-and-safety.md))
- 런루프를 바꾸면 콜백의 `assumeIsolated` 가정과 `KeyTranslator` 의 `@MainActor` 고정부터 깨진다 — 그것이 컴파일·런타임에 드러나도록 둔 것이다
