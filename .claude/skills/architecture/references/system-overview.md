---
last-verified: 2026-12-14
paths:
  - VimAction/
  - Packages/VimActionCore/Sources/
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
| 이벤트 탭 | 유일한 키 입력 진입점. 마커 확인, 엔진 결정(삼키기/통과/대체) 적용, `CGEvent` → `Key` 번역 | [event-tap-and-translation.md](event-tap-and-translation.md), [reentrancy-and-safety.md](reentrancy-and-safety.md) |
| 킬스위치 탭 | 안전장치 콤보 전용 별도 탭. HID 최고 우선순위 + 전용 스레드 런루프라 메인이 스톨해도 발동한다 | [reentrancy-and-safety.md](reentrancy-and-safety.md) |
| 모드 엔진 | `Key` → `VimAction` 해석. 실행 방법은 전혀 모름 | [mode-engine.md](mode-engine.md) |
| 포커스/컨텍스트 리졸버 | 포커스 요소 계열 캐싱 + 디스패치 경로 창 읽기 | [focus-and-dispatch-reads.md](focus-and-dispatch-reads.md) |
| 전략 디스패처 | `VimAction`마다 AX vs Keyboard 선택 (auto는 프로브 판정) | [strategy-dispatch.md](strategy-dispatch.md), [auto-strategy-probe.md](auto-strategy-probe.md) |
| 어댑터 2종 | 선택된 전략의 실행 | [ax-adapter.md](ax-adapter.md), [keyboard-adapter.md](keyboard-adapter.md) |
| ActionExecutor | 모든 이벤트 게시의 단일 통로. 재진입 마커 강제 | [reentrancy-and-safety.md](reentrancy-and-safety.md) |
| 프로파일 로더 | YAML 설정 로드/수동 리로드 | [profiles-and-config.md](profiles-and-config.md) |
| 앱 셸 | 메뉴바·설정 창·Dock 아이콘·자동 시작·Sparkle·온보딩 | [app-shell.md](app-shell.md) |
| 온스크린 인디케이터 | 모드 라벨 오버레이 | [mode-indicator-overlay.md](mode-indicator-overlay.md) |

## 불변식·제약

- 키 입력 진입점은 메인 `CGEventTap` 하나뿐이다 (안전장치 탭은 예외 — 가로채기가 아닌 킬 스위치 전용)
- 해석(엔진)과 실행(어댑터)은 분리되어 있으며, `VimAction` 생산자는 엔진 하나다
- 콜백의 동기 구간은 번역 + 순수 엔진 step + 캐시 읽기까지다. AX 호출·게시는 콜백 밖이다 ([reentrancy-and-safety.md](reentrancy-and-safety.md))
