# Normal 은 취소·탈출을 매핑보다 먼저 보고, 미매핑 modifier 콤보는 통과·탈출 2택이다

- **결정일**: 2026-08-13

## 결정

- 판정 순서는 `Ctrl-[` 정규화 → Esc 정확 매치 → 탈출 modifier 콤보 → `step` 이다. 수식자가 붙은 Esc(`Cmd-Esc`)는 콤보 판정을 탄다
- Esc 정확 매치는 pending 이 있으면 폐기 + swallow, 없으면 passthrough 다. 어느 쪽이든 Normal 을 유지한다
- 탈출 콤보는 pending 중이라도 pending 을 폐기하고 passthrough + Insert 전이다
- 미매핑 modifier 콤보는 통과시키고 modifier 없는 미매핑 키만 삼킨다. 탈출 옵션(기본 on)이 꺼지면 콤보는 통과 + Normal 유지다
- 탈출 modifier 셋은 `Configuration.normalModeEscapeModifiers` 로 주입한다. 앱은 on → `[.command, .option]`, off → `[]` 로 번역한다. Ctrl 은 기본 셋에 없다
- 매핑된 Ctrl 콤보(`mappedComboKeys`, `normalCtrlCombos` 에서 파생)는 탈출 판정에서 뺀다. Normal 전용이고 키 단위다 — `d` 후 Ctrl-d 는 탈출이 아니라 invalid 다
- 수용한 비대칭: Ctrl 탈출을 켠 사용자에게 Ctrl-d 는 Normal 에서 스크롤, Visual 에서 탈출이다
- 정책 축은 2택(토글)으로 둔다. 토글 off 의 오해는 Settings 도움말 한 줄("꺼도 단축키는 통과되고 Normal 만 유지된다")로 푼다
- Visual 의 탈출 콤보가 `clearSelection` 을 동반하지 않는 것은 [20260723_visual-output-contract.md](20260723_visual-output-contract.md) 에 있다

## 근거

- macOS 사용자는 Normal 중에도 Cmd-C·Cmd-S 가 동작하길 기대한다. Vim 에는 Cmd 가 없어 따를 원본 동작이 없다
- Spotlight·Raycast 단축키 직후 타이핑이 Normal 키로 해석되면 입력이 막힌다. `g` 직후 `Cmd-Space` 도 같아서 pending 보다 먼저 본다
- 빈 Normal 에서 Esc 를 통과시키는 것은 Vim 과 일부러 다르다. 삼키면 Normal 동안 앱이 Esc 를 영영 못 받아 모달·자동완성을 키보드로 닫을 수 없다. Esc 연타가 "Normal 진입 → 앱에 취소 전달" 이 된다
- pending 중 Esc 를 삼키는 것은 `d` 후 마음을 바꾼 Esc 가 열려 있던 앱 모달까지 닫는 부작용을 막기 위해서다
- 탈출 콤보를 매핑보다 먼저 보는 순서는 매핑된 modifier 콤보가 없을 때만 무해하다. 예외 셋이 그 전제를 매핑 테이블 하나로 지킨다
- 토글 off 가 이미 "통과 + Normal 유지" 를 준다. 3택이 더하는 새 동작은 swallow 하나뿐이고, 그것은 Cmd-Tab·Cmd-Space 까지 막아 고장으로 읽힌다

## 기각한 대안

| 대안 | 기각 이유 |
|---|---|
| 미매핑 키는 콤보까지 전부 swallow | Normal 중 Cmd-C·Cmd-S 가 죽는다 |
| Cmd 콤보만 통과 | 매핑 전인 Ctrl 콤보까지 죽인다. 매핑할 때 그 키만 가로채면 된다 |
| 탈출 셋을 엔진에 하드코딩 | 사용자가 끌 수 없고 엔진이 제품 정책을 알게 된다 |
| 통과 + Normal 유지를 기본값으로 | 단축키 직후 타이핑이 여전히 막힌다. 토글 off 선택지로만 남는다 |
| Esc 는 pending 과 무관하게 폐기 + swallow (처음 택했던 안) | Normal 동안 Esc 가 앱에 가지 않는 죽은 키가 된다 |
| 매핑 조회 우선, 미스일 때만 탈출 판정 | 취소·전이 로직이 `step` 폴스루로 흩어지고 pending 중 탈출 엣지를 전부 다시 검증해야 한다 |
| 탈출 셋에서 Ctrl 금지 | 설정 자유도를 영구히 제한한다 |
| Visual 에도 매핑 예외 적용 | Visual 에는 Ctrl 매핑이 없어 "매핑된 키만 예외" 원칙이 흐려진다 |
| swallow 를 더한 3택 정책 | 위 근거 — 유일한 새 동작이 고장으로 읽힌다 |
| 토글 레이블 재작성 | 두 사실을 한 줄에 담으면 토글 이름으로 읽히지 않는다. 옆 토글들도 도움말 한 줄을 짝으로 둔다 |
