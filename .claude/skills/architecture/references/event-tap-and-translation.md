---
last-verified: 2026-12-14
paths:
  - VimAction/EventTapController.swift
  - VimAction/KeyTranslator.swift
  - VimAction/TapPortBox.swift
---

# 이벤트 탭 배선과 키 번역

메인 `CGEventTap` 이 키 입력을 받아 엔진에 넘기기까지의 배선과, `CGEvent` 를 엔진의 `Key` 로 정규화하는 `KeyTranslator` 를 다룬다. 전체 파이프라인에서의 위치는 [system-overview.md](system-overview.md) 에 있다.

## 탭 배선

- 메인 탭은 처음부터 active tap(`.defaultTap`)이고, 마스크는 keyDown + flagsChanged 다. flagsChanged 는 무수정 통과한다 — modifier 는 keyDown 의 flags 로 이미 엔진에 간다
- run-loop 소스는 메인 런루프에 붙는다. 콜백은 그래서 `MainActor.assumeIsolated` 로 메인 격리를 가정한다
- `EventTapController.handleKeyDown` 의 판정 순서: 마커 통과 → 실행 중단 래치 무효화 → 마스터 토글 off 통과 → 앱 게이트 통과 → `KeyTranslator` (nil 이면 통과) → `VimEngine.handle` → 결정 적용
- 결정 적용: passthrough = 원본 통과, swallow = `nil`, replace = 원본을 삼키고 actions 를 주입된 **실행 sink** 로 넘긴다. sink 가 게시 직렬 큐 위에서 어댑터를 부른다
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

- 런루프를 바꾸면 콜백의 `assumeIsolated` 가정과 `KeyTranslator` 의 `@MainActor` 고정부터 깨진다 — 그것이 컴파일·런타임에 드러나도록 둔 것이다
