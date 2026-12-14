# M5 — AX 어댑터 + auto 전략

## 목표

`per_element` 요소별 재정의로 앱 단위 `strategy` 의 한계(브라우저 안의 이질적 요소, 앱 안에서 일부 어휘만 AX 부적합)를 풀고, auto 이월 항목과 도그푸딩을 정리해 M5 를 마감한다. AX 읽기 혼용·AX 쓰기 어댑터·auto 프로브는 끝났다.

## 완료된 것

- [x] PR-A 읽기 기반 — `AXRead`(50ms 타임아웃·포커스 요소 단독 소유), `FocusedTextReader`·`FocusedTextSnapshot`(액션별 lazy memo), `DispatchContext.processID`
- [x] PR-B 편집·모션 정확화 — 읽기를 근거로 한 시퀀스 재조립(경계 포화 엣지 5종, `iw`·`cw`→`ce`)
- [x] PR-C1 keyboard Visual 앵커 상태 — `VisualAnchorTracker` 재앵커 정확화·자가 검증·무상태 폴백
- [x] PR-C2 — paste wise 편집 기억, 뷰포트 기반 스크롤 줄 수(`ViewportReader`), 비-QWERTY 명령 키 역조회 치환
- [x] PR-D1a AX 쓰기 기반 — `AXWriter` 단일 통로, 실패 분류·보고(`AXWriteOutcome`·`AXWriteEffects`), `FocusedTextOffsets` 캐럿 모션, `strategy` 파싱
- [x] PR-D1b — 편집·`o`/`O`·`p`/`P` 하이브리드(AX 위치 쓰기 + 명령 위임 + 되읽어 검증), AX Visual 세션 경로 고정
- [x] PR-D2 auto 전략 — `AXTrustProber`(거부 목록·브라우저 클래스·요소·기하·읽기/settable), 런타임 강등·관측·메뉴바, force-text 치환, Visual 위임 직전 가드, 기본 전략 auto

## 남은 것

- [ ] PR-E 설계 — `per_element` 스키마와 브라우저 요소별 판정을 정하고 decisions 로 기록한다
- [ ] PR-E 구현 — 스키마 additive 확장, 브라우저 per-element 판정(URL바 AX 복원), 리졸버 캐시 충분성 재심사
- [ ] value-슬라이스 폴백 (Slack·Heynote) — 별도 세션, 리뷰 포함
- [ ] 도그푸딩 마감 — 관측 포인트를 판독하고 미결 질문 2건을 판단한다

## 진행 중 컨텍스트

- 작업 branch·worktree 없음. `per_element` 는 아직 `AppProfileParser` 의 미지 키 warn+무시로만 접힌다(`AppProfileParserTests` 가 고정)
- 설계 입력 ① 앱 단위 `strategy` 의 첫 한계 사례는 Notion 이다 — 편집·모션 AX 정확화는 되는데 AX Visual 만 부적합해 지금은 앱 전체가 거부 목록(keyboard)이다
- 설계 입력 ② 브라우저는 한 pid 안의 요소가 이질적이다. Arc 는 포커스 요소(URL바·웹 contenteditable·웹 textarea)마다 프로브 신호가 갈렸고, 지금은 브라우저 클래스 전체가 untrusted 라 URL바 AX 도 잃는다
- 설계 입력 ③ `AXWebArea` 가 `AXURL` 을 노출한다(실측). 요소별 판정은 pid 캐시로 표현할 수 없어 per-element 캐시가 필요하다
- 캐시 충분성 재심사 예약은 [focus-and-dispatch-reads.md](../../architecture/references/focus-and-dispatch-reads.md) 리졸버 절에 있다
- value-슬라이스: Slack·Heynote 가 탈락하는 원인(문서 끝 포함 창 거부)은 [auto-strategy-probe.md](../../architecture/references/auto-strategy-probe.md) 판정 계층에 있다. Slack `AXValue` 전체 읽기는 0.3ms 로 성공했다(실측)
- 폴백은 "문서 크기 비례 읽기 금지" 불변식과의 경계를 먼저 decisions 절차로 정해야 한다
- 관측 포인트(`.notice`, `log show` 로 회수): `기하` 탈락하는 정상 앱(있으면 4pt 임계 재검토), 비브라우저 앱의 `브라우저 클래스` 탈락(https 핸들러 유틸리티 — 기록만), 가드·되읽어 검증 불일치 빈도, Claude Desktop trusted 유지
- force-text 는 실사용 프로파일이 아직 없다 — 표본 앱(role 오보고 앱)을 정해 `keyboard_family: force_text` 를 걸어 본다
- 미결 질문 2건(Slack 기상 상태의 keyboard 정확화 소생, AX pin Visual × 강등)은 [strategy-dispatch.md](../../architecture/references/strategy-dispatch.md) 미결 질문에 있다
- 킬스위치 재활성화 fault 는 이 플랜 밖이다 (issue #59)

## 관련 링크

- architecture: [strategy-dispatch.md](../../architecture/references/strategy-dispatch.md), [auto-strategy-probe.md](../../architecture/references/auto-strategy-probe.md), [ax-adapter.md](../../architecture/references/ax-adapter.md), [focus-and-dispatch-reads.md](../../architecture/references/focus-and-dispatch-reads.md), [profiles-and-config.md](../../architecture/references/profiles-and-config.md)
- decisions: [20260818_auto-probe-layer1-deny-list-and-browser-class.md](../../decisions/references/20260818_auto-probe-layer1-deny-list-and-browser-class.md), [20260814_probe-electron-tree-wake.md](../../decisions/references/20260814_probe-electron-tree-wake.md), [20260802_ax-reads-off-main-50ms-timeout.md](../../decisions/references/20260802_ax-reads-off-main-50ms-timeout.md), [20260810_ax-visual-session-path-pinned-no-stateless-fallback.md](../../decisions/references/20260810_ax-visual-session-path-pinned-no-stateless-fallback.md), [20260802_profile-override-model-v1.md](../../decisions/references/20260802_profile-override-model-v1.md)
