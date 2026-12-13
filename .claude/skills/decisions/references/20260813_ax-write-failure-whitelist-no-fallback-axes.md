# AX 쓰기 실패는 화이트리스트로 분류하고 폴백 없이 execute 를 접는다

- **결정일**: 2026-08-13

## 결정

| `AXError` | 처리 |
|---|---|
| `.failure` | 실패 보고 — AX 경로의 유일한 보고 케이스 |
| `.illegalArgument` | 관측 전용 — 번들 ID 를 실은 상시 요약 로그 |
| `.attributeUnsupported` `.notImplemented` `.parameterizedAttributeUnsupported` `.noValue` | 미지원 스킵 |
| `.invalidUIElement` `.cannotComplete` | 경합 스킵 |
| `.apiDisabled` | 보고 아님 — 권한 모니터 전담, error 로그 |
| 그 밖의 코드 | 보고하지 않는 스킵 + error 로그 |

- 실패 축은 셋이다: 오프셋 증명 실패(`.unproven`, 쓰기 전)는 액션을 통째로 keyboard 에 위임하고(맨 `Cmd-V`/`Return` 만 내보내지 않는다), 요소·읽기 실패(쓰기 전)는 `Mapping.axUnavailable` 로 건너뛰고, 쓰기 후 실패는 폴백 없이 무동작이다
- `.success` 가 아닌 모든 결과와 `.axUnavailable` 은 execute 의 나머지를 접는다
- 사전 경계 검증(`provenWriteRange`) 탈락은 보고가 아니라 즉시 error 로그 + 건너뛰기다. 실패 시각은 게시 큐에서 캡처해 넘긴다

## 근거

- 순수 AX 경로에서 보고와 스킵은 사용자에게 같은 무동작이다. 기준은 "우리 실행 코드의 고장을 가리키는가" 하나다
- `.cannotComplete` 는 헤더가 "not necessarily failed" 라고 적는다. 자동저장으로 잠깐 바쁜 앱에서 `j` 오토리핏이면 1초 5건이 쌓여 가로채기 전체가 꺼지고, 자동 트립은 UserDefaults 에 영속돼 재시작 뒤에도 꺼져 있다
- 폴백 금지 ⓐ `.cannotComplete` 가 "이미 수행 + 응답 유실"이면 keyboard 재실행은 이중 삭제다 ⓑ keyboard 시퀀스는 캐럿 상대인데 AX 실패가 그 기준을 알 수 없게 만든다. 조용한 폴백은 `strategy` 설정이 실제로 먹는지도 확인할 수 없게 만든다
- `.unproven` 은 창이 있는데 답을 못 한 것이라 keyboard 가 대신할 수 있다. 읽기 실패는 물어볼 창이 없는 것이라 위임하면 AX 전략이 조용히 무효가 된다
- 읽기 실패는 한 키 입력 안에서 일시적이지 않다. 요소를 안 여는 앱에서 `100j` 가 100 × 50ms = 5초 동안 게시 큐를 잡는다. 중단 래치는 새 키가 올 때만 끊는다
- 메인 홉 착지 시각으로 세면 메인 스톨 뒤 몰려 착지한 보고가 1초 창에 겹쳐 거짓 트립한다
- 재심사 실측(2026-08-11~13): 유일한 비-0 표본(TextEdit `[18,21)` 범위 쓰기 3/3 거부)의 조건을 겨냥해 TextEdit 범위 쓰기 약 460회 + 캐럿 90회, Notion 121회를 돌려 `.illegalArgument` 0건. 약 580회 쓰기에서 `.cannotComplete` 0건. 프로덕션 도그푸딩도 0건이다

## 기각한 대안

| 대안 | 기각 이유 |
|---|---|
| 넓은 분류(`.success` 외 전부 보고) | AX 를 반쯤 지원하는 앱 + 오토리핏이 가로채기 전체 off 오탐을 낸다 |
| `.illegalArgument` 보고 승격 / `.cannotComplete` 재분류 | 재현 불가·표본 0 이라 소음과 킬스위치 오발동 축만 생긴다. 재개 조건: 관측 로그에 비-0 표본이 다시 나오면 |
| `.move` 에 한정한 폴백 | 규칙이 액션별로 갈리고 가장 깨끗한 관측 표본(모션)이 사라진다 |
| 읽기 실패 시 그 액션만 스킵 | 5초 큐 점유가 남는다 |
| 읽기 실패를 `.unproven` 으로 접어 위임 | AX 전략이 조용히 무효가 되고 거짓말 감지가 볼 표본이 사라진다 |
| 쓰기 후 실패에도 "접두 실패 = keyboard 낙하" | 접두가 이미 캐럿을 옮겼을 수 있어 상대 시퀀스가 엉뚱한 자리에서 파괴한다 |
