# Secure Input 은 배달만 막는다 — 되살리기를 먼저, SEI 는 표시 구분

- **결정일**: 2026-07-26

## 결정

- 워치독과 `enableTapAndVerify` 는 Secure Event Input(SEI) 여부와 무관하게 먼저 재활성화를 시도한다. `IsSecureEventInputEnabled()` 는 재활성화가 실패한 뒤에만 본다
- `Status.secureInput` 은 "재활성화가 실패했고 그때 SEI 가 함께 관측됐다"는 뜻이다. `.failed` 의 하위 표시 구분이지 원인 판정이 아니다
- 표시는 메뉴바 `lock.square` 와 Settings "Secure Input" 이다. 글리프 우선순위에서 탭 고장·마스터 토글 off 보다 아래다
- SEI 가 풀린 뒤의 복귀는 워치독 다음 폴링(≤2초)이 맡는다

## 근거

- 실측 (macOS 26.5, SEI 를 자기 프로세스·별도 프로세스 양쪽에서 유지): `tapCreate`(HID·세션)·`tapEnable(true)`·`tapIsEnabled` 모두 정상, 켜진 탭은 꺼지지 않고 `tapDisabledBy*` 통지도 오지 않는다
- SEI 가 하는 일은 가로채기 프로세스에 이벤트를 배달하지 않는 것뿐이다 (Apple TN2150, Karabiner-Elements DEVELOPMENT.md "Events cannot be captured while Secure Event Input is enabled"). HID/세션 위치 차이도 없다
- 그래서 워치독이 꺼진 탭을 봤다면 원인은 SEI 가 아니라 타임아웃 같은 진짜 고장이다. SEI 를 이유로 되살리기를 건너뛰면 진짜 죽은 탭의 복구를 거부한다
- 관측 가능한 피해는 SEI 해제 후 최대 한 폴링 주기뿐이다. SEI 중에는 살아 있는 탭도 키를 못 받아 죽은 탭과 구별되지 않는다
- 그래도 고쳐 두는 이유: 틀린 모델은 전파된다. "SEI 가 `tapEnable` 을 거부한다"는 옛 주석이 킬 탭 결함 판단의 근거로 쓰인 적이 있다
- `.secureInput` 을 남기는 것은 표시상 배려다. 비밀번호를 칠 때마다 "고장" 을 보이는 것보다 덜 놀라운 표시가 정직하다
- 마스터 토글 off 가 SEI 보다 앞서는 이유: off 중에는 워치독이 돌지 않아 `.secureInput` 이 낡은 값으로 남을 수 있고, 사용자가 끈 상태가 OS 의 일시 억제보다 의도를 정확히 말한다

## 기각한 대안

| 대안 | 기각 이유 |
|---|---|
| SEI 면 재활성화를 보류하고 `.secureInput` 으로 전이 (처음 구현) | "SEI 가 탭 활성화를 막는다"는 전제가 실측으로 틀렸다. 진짜 고장의 복구를 거부한다 |
| `.secureInput` 을 없애고 `.failed` 로 흡수 | 비밀번호 입력 중 "고장" 표시라는 원래 문제가 돌아온다 |
| 상태 추가 없이 `.failed` 전이만 억제 | 지금 왜 Vim 키가 안 먹는지 알릴 수단이 없다 |
| SEI 를 감지하면 가로채기 자체를 끔 | 키가 이미 배달되지 않아 끌 것이 없다 |
| SEI 를 탭 건강과 독립된 별도 축으로 표시 | 보류 — 실제 동작과 가장 맞지만 `Status` 소비자(글리프·Settings·접근성 레이블)를 전부 다시 짜야 한다. SEI 중에도 탭 고장을 따로 알려야 할 필요가 생기면 재개한다 |
