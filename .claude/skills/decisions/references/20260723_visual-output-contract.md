# Visual 은 selection 계열 액션으로 출력하고 진입·전환·이탈을 명시 신호로 낸다

- **결정일**: 2026-07-23

## 결정

- Visual 의 모션은 `extendSelection(Motion)` 이다. 카운트는 `.move` 처럼 반복 출력한다
- 진입은 `beginSelection(linewise:)` — 항상 새 세션이고 앵커를 현재 캐럿으로 리셋한다. `V` 는 현재 줄을 즉시 선택한다
- `v`↔`V` 전환은 `switchSelectionWise(linewise:)` — 앵커를 유지하고 wise 만 바꾼다. 활성 세션이 없으면 begin 으로 처리한다
- 이탈은 `clearSelection`, 선택 동작은 `.edit(op, .selection)` 이다
- charwise/linewise 는 세션 속성이다. 진입·전환 신호만 나르고 개별 확장 액션에는 없다. 앵커와 실제 범위는 어댑터 상태다
- `y` 만 `[.edit(.yank, .selection), .clearSelection]` 으로 낸다. `d`/`x`/`c` 는 동반하지 않는다. collapse 목적지는 어댑터가 정한다
- 탈출 modifier 콤보는 passthrough 이고 `clearSelection` 을 동반하지 않는다. 남는 화면 선택과 어댑터 세션은 수용한다. 탈출 콤보 규칙 자체는 [20260813_normal-cancel-escape-modifier-policy.md](20260813_normal-cancel-escape-modifier-policy.md)

## 근거

- Normal `w` 와 Visual `w` 는 실행이 다르다. 출력이 달라야 액션 하나만으로 의미가 완결되고, Visual 해석 전체를 macOS 없는 픽스처로 검증할 수 있다
- Visual-line 에서 `w` 는 커서를 단어 단위로 움직이지만 선택은 줄 단위로 남는다. wise 는 모션의 속성이 아니다
- `V` 의 즉시 줄 선택과 `Esc` 의 선택 해제는 화면이 바뀌는 동작이라 출력 없이는 표현할 수 없다. 어댑터가 둘이라 타입에 없는 규약은 서로 어긋난다
- 탈출 콤보 뒤에는 어댑터에 낡은 세션이 남는다. 진입과 전환이 같은 신호면 낡은 charwise 세션 위의 `V` 진입이 정상 `v`→`V` 전환과 구분되지 않아, 먼 앵커에서 확장한 범위를 `d` 가 지운다
- `y` 는 텍스트가 남아 선택이 화면에 남는다. 그대로 두면 다음 타이핑이 방금 복사한 영역을 대체한다. 삭제 계열은 선택이 저절로 사라지고, 세션 장부는 begin 의 리셋이 정리한다

## 기각한 대안

| 대안 | 기각 이유 |
|---|---|
| `.move` 를 재사용하고 `EngineOutput` 에 모드를 함께 실음 | 모든 소비자에 `(action, mode)` 쌍이 퍼진다. Visual `c` 처럼 해석 시점과 전이 후 모드가 다른 경우 어느 쪽인지 정할 수 없다 |
| 어댑터가 엔진의 `mode` 를 읽어 분기 | `handle` 이 출력과 동시에 전이하므로 실행 시점에 읽는 모드는 이미 다음 상태다 |
| `extendSelection(Motion, count:)` | 모션 카운트 규칙이 Normal 과 Visual 로 갈리고 반복 루프가 어댑터마다 생긴다 |
| 확장 액션마다 wise 를 실음 | 세션 상수를 매번 중복하고, charwise 세션 중 linewise 액션 같은 무효 조합이 표현된다 |
| 진입·이탈을 암묵 규약으로 (첫 확장 때 앵커 설정 등) | 선택 해제와 `V` 즉시 줄 선택을 표현하지 못한다 |
| 세션 중 `beginSelection` 재수신을 전환으로 해석 (처음 택했던 안) | 낡은 세션 위의 진입과 구분되지 않는다 |
| `beginSelection(linewise:, preservingAnchor:)` | 세션이 없는데 preserve 인 무효 조합이 표현된다 |
| 탈출 콤보에 `clearSelection` 동반 | 콤보 전에 지우면 `Cmd-C` 가 선택에 작용하지 못하고, 후에 지우면 이벤트 전달과 실행 사이에 레이스가 생긴다 |
| `d`/`x`/`c` 에도 `clearSelection` 동반 | 지울 선택이 없는 신호만 늘어난다 |
