# 요소 계열은 속성 노출로 판별하고, 모르면 `.textArea`, 앱 전환 직후만 `.unresolved` 다

- **결정일**: 2026-08-01

## 결정

- 포커스 요소가 텍스트인지는 `AXUIElementCopyAttributeNames` 목록에 `AXSelectedTextRange` 가 있는지로 본다. 없으면 `.nonText`
- role 은 텍스트로 판정된 뒤 `.textArea`/`.textField` 를 가를 때만 쓴다(role `AXTextField`, subrole `AXSearchField`·`AXSecureTextField`)
- 어느 단계에서 실패하든(포커스 요소 없음, 속성 목록 조회 실패, 모르는 role) 결과는 `.textArea` 다. 걸러내기는 확실한 보고에만 발동한다
- 앱을 전환하면 캐시를 `.unresolved` 로 리셋하고 첫 읽기가 착지하면 실제 계열로 바꾼다. 걸러내기에서 `.unresolved` 는 `.nonText` 편이다(편집·Visual·명령 위임 보류, 모션·스크롤 통과)
- 읽을 앱이 없으면(pid `nil`) 착지할 읽기가 없으므로 `.textArea` 가 최종 판정이다

## 근거

- 비텍스트 UI 에서 명령 어휘는 앱 명령으로 발사된다. Finder 에서 `p`=`Cmd-V` 는 현재 폴더에 파일을 붙여넣고, `u`=`Cmd-Z` 는 직전 파일 조작(이동·휴지통)을 되돌린다. 계열 판정이 막는 위험이 이것이다
- 실측(2026-08-01, 읽기 전용 AX 서베이): Finder 리스트는 role `AXGroup` 이고 속성 13개에 `AXSelectedTextRange` 가 없다. TextEdit·Notion 블록·Slack 컴포저(`AXTextArea`)와 Chrome 주소창(`AXTextField`)은 있다
- `AXGroup` 은 Chromium·Electron 이 편집 가능한 영역에도 붙이는 role 이다. role 로는 Finder 를 거르거나 Electron 편집기를 살리거나 둘 중 하나만 된다. 속성 노출은 "텍스트 편집 인터페이스를 실제로 내놓는가"라 둘이 갈린다
- Finder 의 `AXGroup` 에 `AXSelectedTextRange` 값을 조회하면 `.success` 가 나온다. 이름 목록만 갈린다
- VS Code 는 포커스 요소 자체를 보고하지 않는다(`AXError -25212`). 폴백 덕에 Vim 레이어가 동작한다
- 폴백 방향이 비대칭이다. 리졸버가 침묵하는 앱이 곧 AX 가 부실한 앱이고 Keyboard 전략의 주 대상이다. `.nonText` 폴백은 그 앱의 편집 어휘를 조용히 통째로 죽인다("가끔 안 먹는 앱" — 진단이 가장 어렵다). `.textArea` 오판은 리졸버가 없을 때의 위험을 유지할 뿐이다
- 미확정 창 실측(TextEdit → Finder 전환 후 첫 키 시각 통제): 15–20ms 에 도착한 키는 3회 중 2회 게이트를 통과했고 `u` 의 `Cmd-Z` 가 Finder 에 닿았다. 35ms 이상이면 정상적으로 걸러졌다
- 이 창에는 폴백의 비대칭이 성립하지 않는다. 보수적으로 굴어 잃는 것은 전환 직후 첫 편집 1회뿐이고 다음 키부터 정상이다
- 읽기가 끝내 응답하지 않는 앱도 50ms 타임아웃 뒤 `.textArea` 로 착지해 `.unresolved` 를 벗어난다

## 기각한 대안

| 대안 | 기각 이유 |
|---|---|
| role 화이트리스트, 애매한 role 은 `.textArea` (처음 택했던 안) | Finder 가 `AXGroup` 이라 Finder 를 못 거른다 |
| `AXSelectedTextRange` 값 조회 | Finder 에서도 `.success` 다 |
| `AXValue` 가 문자열인지 | 읽기 전용 라벨도 문자열 값을 갖는다 |
| role 과 속성 노출을 둘 다 요구 | Chromium `AXGroup` 편집 영역까지 걸러진다 |
| 폴백 `.nonText` | AX 부실 텍스트 앱의 Vim 레이어가 통째로 죽는다 |
| 앱별 폴백·앱 축 임시 차단 목록 | 앱 축 지식은 프로파일 몫이고, 엔진 전 통과하는 앱 게이트와 이중 게이트가 된다 |
| 앱 전환 시 `.textArea` 로 리셋 (처음 택했던 안) | 15–20ms 창에서 `Cmd-Z` 가 Finder 에 닿았다 |
| 활성화 시점 선제 읽기 | 앱 활성화 전 훅이 없어 창을 줄인다는 보장이 없다 |
| 첫 키를 읽기 착지까지 지연 | 콜백이 최대 ~20ms 블로킹하고 키 순서가 역전될 수 있다 |
| `.unresolved` 에서 모션까지 전부 차단 | 앱을 바꿀 때마다 첫 `j` 가 사라진다 |
