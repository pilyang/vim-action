# auto 계층 1 — 실측 거부 목록과 https 핸들러 브라우저는 AX 무접촉 untrusted

- **결정일**: 2026-08-18

## 결정

- 계층 1 은 두 축이다: 코드 상수 거부 목록 `axTrustDenyList`(`{notion.id}`)와, LaunchServices 에 https URL 핸들러로 등록된 앱 집합(앱 시작 시 1회 계산)
- 두 축 모두 AX 에 접촉하지 않고 즉시 untrusted 이며, 재시도가 없고 pid 수명 동안 종단이다. 탈락 계층은 `.denyList`·`.browser` 로 갈라 관측한다
- auto 판정에만 적용된다. 프로파일에 `strategy: accessibility` 를 명시하면 계층 1 을 이기고, override 는 pid 당 `.notice` 1회를 남긴다
- 거부 목록 등재 기준은 "프로브 신호가 못 잡는다는 것이 실측된 거짓말"이다. YAML 에는 노출하지 않는다

## 근거

- Notion 은 읽기·쓰기 프리미티브가 정상(왕복 15/15)인데, visible 오보와 블록을 넘는 선택 미보고(`[0,0)`)가 신호의 사각에 있다. 목록은 프로브와 중복이 아니라 빈틈을 메운다 ([20260810_ax-visual-session-path-pinned-no-stateless-fallback.md](20260810_ax-visual-session-path-pinned-no-stateless-fallback.md))
- `strategy` 가 앱 단위 단일 값이라 "편집·모션만 AX"를 표현할 수 없는 것이 Notion 등재의 직접 원인이다
- Slack·VS Code 는 등재하지 않는다. 트리 상태와 프리미티브에 따라 신호로 판정되는 앱이다
- 코드 상수인 이유: 등재 기준이 실측이라 사용자 편집 대상이 아니고, 사용자에게는 더 강한 수단(프로파일 명시 전략)이 있다
- 명시 전략이 이기는 이유: 명시 `accessibility` 는 원래 전권이었고 계층 1 은 auto 판정에만 개입하는 축이다. override 의 최악은 파괴가 아니라 UX 저하다(Visual 자가 검증·되읽어 검증·`.axUnavailable` 스킵이 경로 무관으로 걸린다)
- "계층 1 앱 + 명시 override" 조합의 도그푸딩 실사례는 아직 없다. override 로그가 첫 관측 데이터다
- pid 판정은 브라우저에서 범주 오류다. 4일 도그푸딩(2026-08-15~18)에서 Arc 는 pid 마다 판정이 갈렸고, 그 순간 포커스가 URL바(네이티브·정직)냐 웹 콘텐츠(사이트마다 다른 편집기)냐가 갈랐다
- 의도적 테스트(2026-08-18): Arc URL바에서 trusted 를 받은 뒤 같은 pid 로 Google Docs 를 편집하자 `w`/`b` 가 무동작이었고 로그는 0줄이었다. Comet 도 같은 구조로 trusted 였다
- 브라우저에는 앱 단위 정답이 없어(URL바는 AX 가능, Docs 는 불가) 사용자 config 로도 못 푼다. 잃는 것은 URL바 AX 뿐이다
- https 핸들러 등록은 브라우저의 정의 그 자체다. 이 머신 실측: Arc·Safari·Chrome·Zen·Comet 을 모두 잡았고, 오탐은 Hammerspoon·iTerm 인데 keyboard 로 돌 뿐이라 안전 방향이다
- 브라우저 밖의 숨은 입력 편집기는 이 축이 아니라 기하 신호가 덮는다 ([20260818_auto-probe-default-deny-signals.md](20260818_auto-probe-default-deny-signals.md))
- 같은 4일 동안 단일 컨텍스트 앱의 판정은 전부 맞았다: Slack·Heynote untrusted, Notion 거부 목록, TextEdit·Claude Desktop trusted 무사고, VS Code 는 AX 캐럿 쓰기가 화면에 반영됐다. auto 를 접지 않는 근거다

## 기각한 대안

| 대안 | 기각 이유 |
|---|---|
| YAML 노출 | 등재 기준이 실측이라 사용자 편집 축이 아니다. 스키마 확장 때 additive 로 다시 볼 수 있다 |
| Notion 목록 제외(프로브 통과 시 AX) | 블록을 벗어나지 못하는 AX Visual 로 돌아간다. per-카테고리 전략이 생기면 다시 본다 |
| 계층 1 을 정적 번들 ID 목록 하나로(브라우저도 등재) | 브라우저는 앱이 아니라 클래스라 신제품마다 등재해야 하는 무한 목록이 된다 |
| 요소가 https `AXWebArea` 하위인지 보는 per-element 판정 | 더 정밀하지만(`AXWebArea` 가 `AXURL` 을 노출함은 실측) pid 캐시로 표현할 수 없어 per-element 캐시가 필요하다. `per_element` 스키마와 함께 다시 본다 |
| 웹 콘텐츠 전반(Electron 포함) 불신 | 단일 사이트 앱은 번들 ID = 사이트라 거부 목록이 정확히 겨눈다. 멀티 컨텍스트는 브라우저뿐이다 |
| auto 폐기 / config-first | 단일 컨텍스트 앱에서 auto 판정이 전부 맞았다 |
