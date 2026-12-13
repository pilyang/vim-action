# auto 프로브는 요소·기하·읽기·settable 을 값 변경 없이 실증한다

- **결정일**: 2026-08-18

## 결정

- 판정은 default-deny 다. 계층 1([20260818_auto-probe-layer1-deny-list-and-browser-class.md](20260818_auto-probe-layer1-deny-list-and-browser-class.md)) 뒤에 요소 → 기하 → 읽기·settable 순으로 실증하고, 전부 통과해야 trusted 다
- 요소: 포커스 요소가 있고 속성 이름 목록에 `AXSelectedTextRange` 가 있다. 리졸버 family 값은 재사용하지 않고 같은 검사를 다시 한다
- 기하: 포커스 요소 `AXSize` 의 짧은 변이 4pt 미만이거나 크기를 못 읽으면 untrusted 다. 이 탈락은 확정 답변이라 재시도·트리 기상을 걸지 않는다
- 읽기·settable: 실행 경로가 쓰는 읽기 3종(`selectedRange`·`characterCount`·`StringForRange` 창)이 성공하고 `AXUIElementIsAttributeSettable(AXSelectedTextRange)` 가 참이다
- 값을 바꾸는 쓰기 왕복과 visible 정합 검사는 하지 않는다
- 선택을 사실대로 보고하는지는 프로브가 볼 수 없다(프로브 시점에 살아 있는 선택이 없다). 런타임 Visual 자가 검증과 위임 직전 재검증 가드가 맡는다

## 근거

- 왕복의 무결성 비용: 적용을 증명하려면 값을 바꿔야 하고(멱등 재쓰기는 무시돼도 되읽기가 통과한다), 그 순간 캐럿 이동·활성 선택 파괴·IME 조합 개입·타이핑 레이스가 프로브의 위험이 된다
- 캐럿 ±1 변형은 UTF-16 단위라 서로게이트 한가운데를 밟는데, Notion 은 mid-pair 쓰기를 보정 없이 받는다(실측)
- "왕복은 판별력이 없다"는 근거로 쓰지 않는다. 표본(TextEdit·Notion)에 "읽기는 되고 쓰기는 안 되는 앱"이 없어 그 가설을 검정할 수 없었다
- settable 은 읽기 전용이지만 선택은 되는 뷰(Mail 본문·PDF·콘솔류)를 값을 바꾸지 않고 가른다. 실패 방향이 keyboard(완전 기능)라 판별력이 입증되지 않아도 채택이 낫다
- settable=true 가 적용까지 보장하지 않는 잔여는 런타임(되읽어 검증·런타임 강등)이 맡는다
- visible 정합(`visible ≥ count`)은 문서 전체가 보이는 정상 상황에서 오탐이 실측됐다(Slack 65자 컴포저에서도 재현). 소비자인 스크롤은 `provenViewport` 가 하류에서 막는다
- 기하 실측(2026-08-18, Arc 의 Google Docs): 포커스 요소 `AXTextArea` 625×1pt, 값은 제로폭 공백 2개. 요소·읽기·settable 을 통과하고 AX 범위 쓰기도 수락·되읽기 일치인데 화면 캐럿은 안 움직인다. 프로브·런타임 강등·되읽어 검증이 모두 못 보는 조용한 거짓말이다
- 정상 텍스트 요소는 한 줄짜리도 16pt 이상이다(VS Code Monaco 800×23pt, AX 캐럿 쓰기가 화면에 반영됨). 4pt 는 1~2pt 미끼와 실제 입력 UI 사이 여백이 넓은 자리다
- 숨은 입력 편집기(캔버스 렌더 + 숨은 contenteditable)는 앱이 아니라 클래스라 브라우저 클래스 축이 못 잡는 브라우저 밖 앱에도 나올 수 있다. 기하는 앱 무관 1회 읽기(웜 <1ms)로 덮는다
- 잠든 트리·콜드 웜업은 요소 부재·미노출·읽기 실패로 나타나지 요소가 1pt 로 나타나지 않는다. 기하 탈락에 재시도·기상을 걸면 프로브가 최대 ~3s 를 헛되이 쓴다

## 기각한 대안

| 대안 | 기각 이유 |
|---|---|
| 값 변경 쓰기 왕복(캐럿 ±1 후 복원) | 무결성 비용과 서로게이트 충돌. Docs 숨은 입력은 되읽기도 통과해 어차피 못 잡는다 |
| 신호 3종(요소·읽기·settable)만 | Docs 숨은 입력이 세 신호와 런타임 안전망 두 겹을 전부 통과한다 |
| 리졸버 family 값 재사용 | family 의 실패 폴백은 `.textArea`(허용 방향)라 요소 미노출 앱이 통과한다 |
| visible 정합 검사 | 정상 전체 표시 문서에서 오탐, 하류 `provenViewport` 와 중복 |
| `AXValue` 내용 휴리스틱(제로폭 공백만·글자 수 극소) | Docs 한 사례의 우연한 특징이라 클래스를 못 덮는다 |
| `about:blank` iframe 등 트리 형태 휴리스틱 | 브라우저·Docs 종속 |
| VS Code·Cursor 정적 등재 | 실측상 정직하다(AX 캐럿 쓰기가 화면에 반영, 실제 오프셋 노출) |
