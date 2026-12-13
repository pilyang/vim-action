---
name: decisions
description: >
  VimAction(macOS 전역 Vim 키바인딩 앱)의 무게 있는 기술 결정 — 근거와 기각한 대안 — 을 기록·조회하는 skill.
  Use whenever: (1) 이미 정해진 것을 바꾸거나 되돌리려 할 때 — 구조, 실행 전략, 엔진 출력 계약, 안전장치, 설정 스키마,
  빌드·배포 방식을 건드리기 BEFORE, 사용자가 "decision" 이라고 말하지 않아도 먼저 아래 표를 확인한다;
  (2) 왜 그렇게 정했는지 물을 때 — "왜 X 로 결정했었지?", "예전에 어떻게 하기로 했더라?", "이거 언제 바뀐 거야?";
  (3) 대안을 비교해 하나를 기각했거나, "~하기로 했어", "X 대신 Y 로 바꾸자", "이 결정 기록해줘" 라고 할 때.
  기록은 사용자 승인 후에만 한다. 현재 구조 자체는 architecture skill, 진행 중인 작업은 plans skill 이 담당한다.
---

# Decisions — 되돌리면 안 되는 선택의 근거

목적: 코드·테스트·구조 문서를 다 읽어도 알 수 없는 "왜"를 보존한다.
문서가 늘수록 필요한 결정을 찾기 어려워지고 매번 읽는 양이 늘어난다. 그래서 적게 기록한다. 기록하지 않는 것이 기본값이다.

역할 분담:
- 이 skill: "왜 그렇게 정했는가"
- architecture skill: "지금 구조가 어떤가"
- plans skill: "지금 무엇을 하는 중인가"

## 기록 기준

판정 질문: "이 기록이 없으면, 코드·테스트·architecture·CLAUDE.md 를 다 읽은 작업자가 이것을 실수로 보고 되돌릴까?"

아래 세 조건을 **전부** 만족할 때만 기록한다.

1. 이유가 저장소 어디에서도 읽히지 않는다. 코드, 테스트, architecture, CLAUDE.md 에 근거가 이미 있으면 기록하지 않는다
2. 되돌릴 유인이 실제로 있다. 더 흔하거나 더 그럴듯해 보이는 대안이 존재한다. 대안이 없는 선택은 결정이 아니다
3. 더 가벼운 자리에 담을 수 없다. 아래 표를 위에서부터 시도하고, 끝까지 내려온 것만 여기에 쓴다

| 내용 | 담을 자리 |
|---|---|
| 동작이 이렇다는 사실 | 테스트 (엔진은 `VimEngineTests` 픽스처) |
| 코드 한 지점의 이유 | 코드 주석 |
| 구조 옆에 붙는 이유 1~3줄 | architecture 의 why 노트 |
| 항상 지켜야 하는 규칙 | CLAUDE.md |
| 위 어디에도 안 들어가는 것 | decisions |

마지막 줄에 해당하는 경우: 기각한 대안을 근거와 함께 설명해야 해서 3줄을 넘는다, 여러 구조 문서에 걸친다, 붙일 구조가 없는 방향성 결정이다.

기록하는 것:
- 그럴듯한 대안을 근거를 갖고 기각한 구조·방향 선택
- 실측이 근거인 선택. 측정 조건과 수치를 남긴다
- 코드에 보이지 않는 외부 제약(macOS·TCC 동작, 앱별 AX 구현의 거짓말, 서명·배포 요건 등)이 근거인 선택
- Vim 의 동작과 일부러 다르게 가기로 한 선택. 이유가 남아야 나중에 버그로 고쳐지지 않는다

기록하지 않는 것:
- Vim 동작을 그대로 따르는 것, 기능의 동작 정의 → 테스트나 architecture
- 조절값(타임아웃, 반경, 횟수) → 코드 상수와 그 자리의 주석. 실측으로 대안을 기각한 경우만 위 "실측이 근거인 선택"으로 기록한다
- 도그푸딩에서 본 현상 자체 → 재현 테스트나 architecture 의 불변식·제약
- 진행 순서, PR 분해, 일정 → plans
- 컨벤션 → CLAUDE.md
- 문서·skill 유지보수 규칙 → 해당 SKILL.md 에 직접 반영

## 기록 절차

1. 스스로 기록하지 않는다. 작업 끝에 후보를 "결정 한 줄 + 세 조건을 왜 만족하는지" 로 제안하고, 사용자가 승인한 것만 쓴다. 사용자가 "기록해줘" 라고 해도 기준에 못 미치면 더 가벼운 자리를 먼저 제안한다
2. 후보는 PR 하나에 보통 0개다. 2개 이상이면 기능의 동작 정의가 섞였는지 먼저 의심한다
3. `references/_template.md` 를 복사해 `references/yyyymmdd_<kebab-case-slug>.md` 로 만든다. 날짜는 결정일이고 `date +%Y%m%d` 로 확인한다
4. 문서 하나 = 결정 하나, 40줄 이내. 결정·근거·기각한 대안만 담는다. 검토 과정의 서사, 코드 경로 나열, PR 번호는 넣지 않는다
5. 아래 표의 맞는 영역 섹션에 행을 추가한다. 섹션 안에서는 파일명 순서(= 결정일 순)로 끼워 넣는다
6. 구조에 영향이 있으면 같은 턴에 architecture 의 reference 를 갱신하고 why 노트에서 이 문서를 링크한다

## 결정이 바뀔 때

결정을 바꾸는 것도 기록과 같다. 사용자 승인 후에만 한다. 제안할 때 아래 판정 결과와 처리 방식을 함께 보여주고, 사용자가 다른 쪽을 고르면 그대로 따른다.

판정 — 옛 결정 문서가 릴리스에 나간 적이 있는가:

```bash
git tag --contains $(git log --diff-filter=A --format=%h -1 -- <옛 결정 문서 경로>)
```

출력이 없으면 미릴리스, 태그가 나오면 릴리스됨이다. 아직 커밋되지 않은 문서도 미릴리스다.

| 상황 | 처리 |
|---|---|
| 미릴리스 결정이 바뀜 | 같은 파일을 새 결정으로 다시 쓴다. 주제나 결정일이 달라졌으면 `git mv` 로 이름을 바꾼다 |
| 미릴리스 결정이 사라짐 | 파일과 표의 행을 삭제한다 |
| 릴리스된 결정이 뒤집힘 (일부만 뒤집혀도 같다) | 새 문서를 쓰고, 옛 문서에 마킹 1줄을 넣고, 표에서 옛 행을 지운다. 옛 파일은 남긴다 |

미릴리스 결정을 다시 쓸 때:
- 시행된 적이 없으므로 `이전 결정` 섹션은 쓰지 않는다
- 버린 안이 그럴듯한 대안이면 `기각한 대안` 표에 한 줄로 남긴다

릴리스된 결정을 뒤집을 때:
- 새 문서가 그 주제의 현재 결정 **전체**를 담는다. 옛 문서에서 여전히 유효한 부분과, 여전히 기각 상태인 대안을 새 문서로 옮긴다. 부분 supersede 는 만들지 않는다
- 새 문서의 `이전 결정` 섹션에 옛 문서를 링크하고 무엇이었고 왜 바꿨는지 2~3줄로 적는다
- 옛 문서 맨 위에 `> Superseded by [yyyymmdd_new.md](yyyymmdd_new.md)` 1줄을 넣는다. 본문은 그대로 둔다
- 표의 행에 "(…는 부분 supersede)" 같은 꼬리표를 붙이지 않는다
- 예외 — 옛 문서가 독립된 결정 여럿을 한 파일에 담고 있어 통째로 대체할 수 없으면, 옛 문서를 표에 남기고 그 행을 남은 유효 내용으로 다시 쓴다. 옛 문서 맨 위에는 `> Superseded (부분) by [...](...) — <뒤집힌 부분>` 을 넣는다

어느 경우든 파일 이름을 바꾸거나 삭제하거나 표에서 지우기 전에, 그 파일을 가리키는 링크를 찾아 함께 고친다:

```bash
grep -rn "<옛 파일명>" .claude/skills CLAUDE.md
```

architecture 의 why 노트가 옛 문서를 가리키면 새 문서로 바꾼다.

## 조회

- 아래 표에서 관련 문서만 골라 읽는다. 전부 읽지 않는다
- 표에 있는 문서가 현재 유효한 결정이다. 표에 없으면 기록된 결정이 없는 것이다. 코드를 보고 이유를 추측해서 답하지 않는다. 없다고 말한다
- 표에 없는 `references/` 의 파일은 뒤집힌 결정이다. "그때 왜 그랬다가 바뀌었는지" 를 조사할 때만 직접 찾아 읽는다. 삭제된 문서는 git 에서 본다: `git log --diff-filter=D --name-only -- .claude/skills/decisions/references`

## 작성 규칙

- 기본 언어는 한국어. 기술 용어, 타입·함수 이름, 코드 구문은 English 를 유지한다
- 표의 행은 60자 안팎의 결정 한 줄이다. 근거, 대안, 변경 이력은 문서에만 둔다
- bullet 한 항목 = 한 줄. 대안 비교는 표

## 2026-12-13 이전 문서

이 규칙 이전에 쓴 문서와 표의 행은 옛 형식이다: 본문이 길 수 있고, `Superseded (부분)` 마킹이 있고, 표가 4열(`Date / Title / 요약 / Reference`)이며 행에 부분 supersede 꼬리표가 붙어 있다. 정리가 끝날 때까지:

- 옛 문서와 옛 행은 그 결정이 바뀔 때만 건드린다. 형식만 맞추려고 고치지 않는다
- 기존 섹션에 새 행을 넣을 때는 그 표의 4열에 맞춘다. `Date` 는 `MM-DD`, `요약` 은 60자 안팎 한 줄이다. 새 섹션은 2열(`결정 / 문서`)로 만든다
- 옛 문서를 뒤집을 때도 위 "결정이 바뀔 때" 규칙을 그대로 쓴다

## Decision 표

영역별 섹션, 섹션 안은 파일명 순. 맞는 섹션이 없으면 새로 만든다.

### 빌드·설정·배포

| 결정 | 문서 |
|---|---|
| 설정은 ~/.config 의 사용자 소유 YAML — 시딩, 병합 없음, 수동 리로드 | [20260802_config-files-user-owned-yaml.md](references/20260802_config-files-user-owned-yaml.md) |
| App Icon 은 Icon Composer `.icon` 단독 — legacy 는 회색 플레이트 강제 | [20260802_app-icon-icon-composer-only.md](references/20260802_app-icon-icon-composer-only.md) |
| 프로파일 재정의는 모션 단위 + 액션 자기 키, disable 은 매핑 값 | [20260802_profile-override-model-v1.md](references/20260802_profile-override-model-v1.md) |
| 설정 저장소 경계 — 파일=YAML, 앱 상태=UserDefaults, UI 쓰기는 라인 편집뿐 | [20260809_settings-storage-boundary-and-ui-writes.md](references/20260809_settings-storage-boundary-and-ui-writes.md) |
| 배포 타깃은 macOS 14.0 — 코드 무변경 하한, CI 하한 게이트, cask arm64 가드 | [20260812_deployment-target-macos-14.md](references/20260812_deployment-target-macos-14.md) |

### 앱 셸 — 온스크린 모드 인디케이터

| 결정 | 문서 |
|---|---|
| 인디케이터 앵커는 캐럿→요소→창 사다리, 갱신은 이벤트로만 | [20260906_mode-indicator-anchor-ladder.md](references/20260906_mode-indicator-anchor-ladder.md) |
| 인디케이터는 전환 flash + 비-Insert 상시 표시, 순간 표시만은 opt-out | [20260914_mode-indicator-display-policy.md](references/20260914_mode-indicator-display-policy.md) |

### 이벤트 탭 — 진입·번역·수명

| 결정 | 문서 |
|---|---|
| 탭은 메인 런루프에 두고 콜백 경량 불변식으로 생존을 지킨다 | [20260725_tap-main-runloop-and-callback-light.md](references/20260725_tap-main-runloop-and-callback-light.md) |
| Secure Input 은 배달만 막는다 — 되살리기를 먼저, SEI 는 표시 구분 | [20260726_secure-input-delivery-only-revive-first.md](references/20260726_secure-input-delivery-only-revive-first.md) |

### 엔진 — 모드·문법·취소

| 결정 | 문서 |
|---|---|
| Normal 취소·탈출은 매핑보다 먼저, 미매핑 modifier 콤보는 통과·탈출 2택 | [20260813_normal-cancel-escape-modifier-policy.md](references/20260813_normal-cancel-escape-modifier-policy.md) |

### 엔진 — 출력 계약 (VimAction 어휘)

| 결정 | 문서 |
|---|---|
| Visual 은 selection 계열 액션으로 출력하고 진입·전환·이탈을 명시 신호로 낸다 | [20260723_visual-output-contract.md](references/20260723_visual-output-contract.md) |
| 카운트는 Vim 의미를 출력으로 표현할 수 있는가로 처리를 정한다 | [20260902_count-policy-expressibility.md](references/20260902_count-policy-expressibility.md) |

### 킬스위치·폭주 방어

| 결정 | 문서 |
|---|---|
| 킬 탭은 전용 스레드의 HID 능동 탭, 워치독 대신 활성화 검증 | [20260726_kill-switch-tap-installation-lifecycle.md](references/20260726_kill-switch-tap-installation-lifecycle.md) |
| 킬스위치는 단방향 off, 메인과 무관하게 끊고 영속, 꾹 눌러도 발동 | [20260801_kill-switch-trigger-semantics.md](references/20260801_kill-switch-trigger-semantics.md) |

### 실행 계층 — 배선·매퍼·키 시퀀스

| Date | Title | 요약 | Reference |
|---|---|---|---|
| 07-25 | Keyboard-first MVP 빌드 순서 | 실행은 Keyboard 어댑터 먼저, AX+auto는 이후 (디스패치 구조 불변) | [20260725_keyboard-first-mvp-build-order.md](references/20260725_keyboard-first-mvp-build-order.md) |
| 07-26 | ActionExecutor 격리·게시 계약 | nonisolated+Sendable, 이벤트는 post 호출자와 같은 직렬 큐에서 생성 | [20260726_action-executor-nonisolated-sendable.md](references/20260726_action-executor-nonisolated-sendable.md) |
| 07-26 | M2 앱 게이트는 엔진 전 통과 | disable 앱은 번역·엔진 전 원본 통과+모드 동결, bundleID는 알림 캐시 | [20260726_m2-app-gate-pre-engine-passthrough.md](references/20260726_m2-app-gate-pre-engine-passthrough.md) |
| 07-26 | M2 실행 배선 형태 | 컨트롤러는 주입된 sink 클로저만 안다, 테스트에선 무해 바꿔치기 | [20260726_m2-execution-wiring-shape.md](references/20260726_m2-execution-wiring-shape.md) |
| 07-26 | 모션 키스트로크 매핑 계약 | 순수 매퍼 Motion→[KeyStroke], 배열 반환이 계약 | [20260726_motion-keystroke-mapping-contract.md](references/20260726_motion-keystroke-mapping-contract.md) |
| 07-26 | w·^(I) 매핑 3타 조합 | 단어 끝 지나친 뒤 시작 복귀 — 수용 엣지 3종 기록 | [20260726_word-forward-first-nonblank-multi-stroke.md](references/20260726_word-forward-first-nonblank-multi-stroke.md) |
| 07-27 | 편집 키스트로크 매핑 계약 | EditKeyMapper (op,range,family)→[KeyStroke]? — Shift 선택 후 오퍼레이터 1타 | [20260727_edit-keystroke-mapping-contract.md](references/20260727_edit-keystroke-mapping-contract.md) |
| 07-27 | linewise 개행 반올림 | delete/yank는 개행 포함·change는 줄 유지, 문서 끝 빈 줄 수용 | [20260727_linewise-newline-rounding.md](references/20260727_linewise-newline-rounding.md) |
| 07-27 | yank collapse는 왼쪽 | Cmd-C 뒤 ← 1타로 범위 시작에 붙임 — 방향 분기 불필요 | [20260727_yank-collapse-to-range-start.md](references/20260727_yank-collapse-to-range-start.md) |
| 07-27 | 오퍼레이터 키 ANSI 고정 | Cmd-X/C는 ANSI 키코드 고정 = QWERTY 가정 (역조회 이연은 20260806 부분 supersede — ANSI는 논리 키코드로 유지) | [20260727_operator-key-ansi-layout-assumption.md](references/20260727_operator-key-ansi-layout-assumption.md) |
| 07-27 | iw 앵커는 단어 끝 경유 3타 | Opt-← 1타는 앞 단어 삭제 위험 — ^와 같은 복귀 패턴으로 교체 (수용 엣지는 20260803 부분 supersede, 3타는 읽기 실패 시 상시 경로) | [20260727_inner-word-anchor-via-word-end.md](references/20260727_inner-word-anchor-via-word-end.md) |
| 07-30 | 명령 매퍼 신설 | CommandKeyMapper(o/O·p/P·u/Ctrl-r·스크롤) — 네이티브 위임 계열, NSPasteboard는 주입 seam | [20260730_command-key-mapper-scope.md](references/20260730_command-key-mapper-scope.md) |
| 07-30 | o/O 시퀀스 | o=Cmd-→,Return / O=Cmd-←,Return,↑ — 수용 엣지 4종 | [20260730_openline-return-sequence.md](references/20260730_openline-return-sequence.md) |
| 07-30 | paste wise 끝 개행 휴리스틱 | 클립보드 끝 개행으로 charwise/linewise, linewise p는 꼬리 보정 | [20260730_paste-wise-trailing-newline-heuristic.md](references/20260730_paste-wise-trailing-newline-heuristic.md) |
| 07-30 | 스크롤은 화살표 반복 | 페이지 키는 죽은 기능(실측) — ↓/↑ 반복(half 15·full 30) | [20260730_scroll-arrow-repetition.md](references/20260730_scroll-arrow-repetition.md) |
| 07-30 | paste wise는 우리 편집을 기억 | 줄 단위 편집을 changeCount와 기억 — 휴리스틱은 외부 복사 전담으로 강등 (기억 대상 한정은 20260806 부분 supersede) | [20260730_paste-wise-from-our-own-edit.md](references/20260730_paste-wise-from-our-own-edit.md) |
| 08-01 | 비-QWERTY 레이아웃 가드 | 행동 검사(Z/X/C/V 번역 확인)로 판별 (통째 보류는 20260806 역조회로 부분 supersede — 가드는 최후 방어선) | [20260801_non-qwerty-command-key-layout-guard.md](references/20260801_non-qwerty-command-key-layout-guard.md) |
| 08-02 | 프로파일 재정의 전파는 조회 전면 | 단일 지점=MotionKeyMapper(옵셔널) — 명령 접두·yank collapse까지 전파, disabled는 복합 통째 스킵 + .disabledByProfile 분류 | [20260802_profile-override-propagation-full-lookup.md](references/20260802_profile-override-propagation-full-lookup.md) |
| 08-06 | paste wise 기억은 편집 전반 | 클립보드 쓰기 편집 전부 기록(change=charwise 포함) — 휴리스틱은 외부 복사 전담, 델타-1 불변 | [20260806_paste-wise-memory-covers-all-edits.md](references/20260806_paste-wise-memory-covers-all-edits.md) |
| 08-06 | `.selection` wise는 확정 스트림 추적 | 게시 확정된 begin/switch의 wise를 PasteWiseResolver가 note — 화면 진실 추적(엔진 확장·앵커 병합 기각) | [20260806_selection-wise-from-confirmed-stream.md](references/20260806_selection-wise-from-confirmed-stream.md) |
| 08-06 | 줄 끝 charwise `p`는 접두 생략 | 읽기가 줄 끝 증명 시 `→` 없이 `Cmd-V` — 줄 끝 커서 모델 네 번째 적용, paste가 읽기 셋째 소비자 | [20260806_charwise-paste-line-end-no-prefix.md](references/20260806_charwise-paste-line-end-no-prefix.md) |
| 08-06 | `.paste` 그룹도 페이싱 | Notion 0간격 버스트가 linewise 접두 화살표를 드롭(로그 판독) — 정확화 그룹과 같은 5ms 대응, 20260805 부분 supersede | [20260806_paste-groups-stroke-pacing.md](references/20260806_paste-groups-stroke-pacing.md) |
| 08-06 | 스크롤 줄 수 우선순위 사다리 | 프로파일 명시값 > AX 뷰포트 > 상수 15/30 (extent별 독립) — 명시 extent는 술어가 읽기 생략 | [20260806_scroll-line-count-priority-ladder.md](references/20260806_scroll-line-count-priority-ladder.md) |
| 08-06 | 뷰포트 줄 수 클램프만·무페이싱 | `min(max(1,n),200)`(파서 상한 정렬·음수 트랩 가드), half=n/2·full=n−2(Vim 겹침), 스크롤 페이싱 없음 유지 | [20260806_scroll-viewport-clamp-no-pacing.md](references/20260806_scroll-viewport-clamp-no-pacing.md) |
| 08-06 | 비-QWERTY 역조회 치환 | KeyTranslator가 z/x/c/v 키코드 역조회 캐시, 어댑터가 게시 직전 6/7/8/9 치환(QWERTY는 생략) — layoutBlocked는 역조회 실패 시 최후 방어선 | [20260806_non-qwerty-command-key-reverse-lookup.md](references/20260806_non-qwerty-command-key-reverse-lookup.md) |
| 08-31 | 편집 그룹도 페이싱 — 단일 청크 한정 | Notion 버스트에서 선택 착지 전 Cmd-C가 블록 전체 복사(`y$` 실측, D/C는 파괴적) — ≤8타 편집 그룹만 5ms 페이싱, 카운트 버스트·하이브리드 위임분은 현행, 20260805 부분 supersede | [20260831_edit-group-stroke-pacing.md](references/20260831_edit-group-stroke-pacing.md) |

### 실행 계층 — Visual 시퀀스

| Date | Title | 요약 | Reference |
|---|---|---|---|
| 07-28 | charwise Visual 진입은 1문자 선택 | v는 Shift-→ 1타 즉시 선택 — inclusive 시맨틱 | [20260728_visual-charwise-entry-inclusive-selection.md](references/20260728_visual-charwise-entry-inclusive-selection.md) |
| 07-28 | Visual 확장은 무상태 | extendSelection은 모션+Shift가 전부 — linewise 반올림 미적용 (앵커 상태·linewise 스킵은 20260804 부분 supersede — 무상태는 읽기 실패 폴백 전담) | [20260728_visual-extend-stateless-no-linewise-rounding.md](references/20260728_visual-extend-stateless-no-linewise-rounding.md) |
| 07-28 | switchSelectionWise 반올림 | v→V는 포커스 끝만 반올림, V→v는 역연산 없어 nil 스킵 (20260804 부분 supersede — 앵커 반올림·조건부 V→v, 현행 시퀀스는 폴백) | [20260728_visual-switch-wise-focus-end-rounding.md](references/20260728_visual-switch-wise-focus-end-rounding.md) |
| 07-28 | Visual collapse는 ← 1타 단일화 | clearSelection이 collapse 전담, .selection yank는 Cmd-C만 | [20260728_visual-clear-selection-collapse-left.md](references/20260728_visual-clear-selection-collapse-left.md) |
| 08-04 | Visual 후진은 키보드 재앵커 | 접고 재확장(side 모델) — 후진형은 원점 이동 없음, 크로싱은 수용 엣지, AX 쓰기 기각 (접두는 08-05 단축으로 부분 supersede) | [20260804_visual-backward-keyboard-reanchor.md](references/20260804_visual-backward-keyboard-reanchor.md) |
| 08-04 | 앵커 상태는 게시 큐 협력자 | PasteWiseResolver 동형 주입 — 앵커·wise·side·pid·원캐럿, 수립은 진입 게시 직전 읽기 | [20260804_visual-anchor-state-collaborator.md](references/20260804_visual-anchor-state-collaborator.md) |
| 08-04 | 앵커 무효화는 읽기 자가 검증 | 앵커 쪽 끝+pid 비교, 전용 신호 없음 — 헛실패 방향이 현행 강등이라 안전 | [20260804_visual-anchor-read-self-validation.md](references/20260804_visual-anchor-read-self-validation.md) |
| 08-04 | V→v는 조건부 지원 | 원캐럿+줄 거리 다 알 때만 재선택(위치 상대), 모르면 현행 nil 유지 | [20260804_visual-switch-charwise-conditional.md](references/20260804_visual-switch-charwise-conditional.md) |
| 08-04 | V 세션 charwise 모션은 스킵 | wise 알면 h l w b e 0 ^ $ 무게시(.skipped) — Vim 범위 무변화가 정확, desync는 무해 no-op | [20260804_visual-linewise-motion-range-noop.md](references/20260804_visual-linewise-motion-range-noop.md) |
| 08-05 | 정확화 그룹 한정 스트로크 페이싱 | refined 다타 그룹만 스트로크 사이 5ms(Notion 버스트 드롭 실측) — 스크롤·카운트·폴백은 타이밍까지 현행 (범위는 20260806 paste 추가로 부분 supersede) | [20260805_visual-refined-group-stroke-pacing.md](references/20260805_visual-refined-group-stroke-pacing.md) |
| 08-05 | 재앵커 접두는 collapse 1타 | `←,→`·`←,↓` → `→`(선택 존재 시 동치, 코드 경로 보장) — 깨지는 앱 발견 시 2타 복귀 | [20260805_reanchor-prefix-collapse-shortcut.md](references/20260805_reanchor-prefix-collapse-shortcut.md) |

### 실행 계층 — AX 어댑터

| 결정 | 문서 |
|---|---|
| AX 는 위치·범위만 쓰고 명령은 위임 — 쓰기 → 게시 순서와 되읽어 검증 | [20260809_ax-writes-position-delegates-commands.md](references/20260809_ax-writes-position-delegates-commands.md) |
| AX 오프셋은 캐럿 모델·논리 줄, 표가 침묵하면 Vim 정확값 | [20260810_ax-offset-semantics-caret-model-vim-exact.md](references/20260810_ax-offset-semantics-caret-model-vim-exact.md) |
| AX Visual 세션은 진입 시 경로 고정 — 세션 중 무상태 폴백 금지 | [20260810_ax-visual-session-path-pinned-no-stateless-fallback.md](references/20260810_ax-visual-session-path-pinned-no-stateless-fallback.md) |
| AX 쓰기 실패는 화이트리스트 분류·폴백 없음·`.success` 외 중단 | [20260813_ax-write-failure-whitelist-no-fallback-axes.md](references/20260813_ax-write-failure-whitelist-no-fallback-axes.md) |

### 실행 계층 — auto 전략·프로브

| 결정 | 문서 |
|---|---|
| auto 판정은 pid 수명 비동기 캐시, 반증은 `.axUnavailable` 런타임 강등뿐 | [20260813_auto-verdict-pid-lifetime-and-runtime-demotion.md](references/20260813_auto-verdict-pid-lifetime-and-runtime-demotion.md) |
| 프로브 콜드 실패 시 `AXManualAccessibility` 를 pid 당 1회 쓰고 백오프 재시도 | [20260814_probe-electron-tree-wake.md](references/20260814_probe-electron-tree-wake.md) |
| auto 프로브는 요소·기하·읽기·settable 을 값 변경 없이 실증 | [20260818_auto-probe-default-deny-signals.md](references/20260818_auto-probe-default-deny-signals.md) |
| auto 계층 1 — 실측 거부 목록과 https 핸들러 브라우저는 AX 무접촉 untrusted | [20260818_auto-probe-layer1-deny-list-and-browser-class.md](references/20260818_auto-probe-layer1-deny-list-and-browser-class.md) |

### 수용 엣지 — 도그푸딩 실측 (대부분 M4 프로파일·M5 AX가 해소 예정)

| Date | Title | 요약 | Reference |
|---|---|---|---|
| 07-26 | Shift 새어 들어감 종결 | 이벤트 flags 명시 대입으로 충분 — 전역 채널 기각, 재발 시 재개 | [20260726_shift-leak-event-flags-sufficient.md](references/20260726_shift-leak-event-flags-sufficient.md) |
| 07-26 | 탭 들여쓰기 ^·I 엣지 | Chromium 계열 퇴행 수용 — 고정 시퀀스 부재, M5 AX 해소 | [20260726_tab-indent-first-nonblank-chromium-edge.md](references/20260726_tab-indent-first-nonblank-chromium-edge.md) |
| 07-26 | undo 단위 실측 — u=Cmd-Z 유지 | 합성 시퀀스는 1 undo 단위 실증, change만 분리 수용 | [20260726_undo-unit-cmdz-policy.md](references/20260726_undo-unit-cmdz-policy.md) |
| 07-27 | Notion Shift-Cmd-↑/↓ 충돌 수용 | 블록 이동 충돌로 6조합 파괴적 오동작 — M4 프로파일이 해소 | [20260727_notion-cmd-shift-vertical-conflict.md](references/20260727_notion-cmd-shift-vertical-conflict.md) |
| 07-28 | linewise 시각 줄 엣지 | 소프트 랩에서 dd/cc가 화면 행 단위 — keyboard 경로 한정으로 유효(AX 경로는 20260808 논리 줄로 부분 supersede) | [20260728_linewise-visual-line-wrap-accepted-edge.md](references/20260728_linewise-visual-line-wrap-accepted-edge.md) |
| 07-28 | charwise Visual 후진 원점 이동 | 진입 Shift-→가 원점을 P+1로 — vb·vh 빈 선택 (수용 결정은 20260804 재앵커로 부분 supersede — 읽기 실패 폴백만 잔존) | [20260728_visual-charwise-backward-origin-shift.md](references/20260728_visual-charwise-backward-origin-shift.md) |
| 08-06 | Slack 스크롤 화살표 컴포저 이탈 수용 | `↑` 포화 후 메시지 선택 이동은 Slack 네이티브 동작 — 코드 특례 없음, 아프면 사용자 프로파일 몫 | [20260806_slack-scroll-arrow-composer-escape-accepted.md](references/20260806_slack-scroll-arrow-composer-escape-accepted.md) |
| 08-08 | 마지막 줄 linewise `p`는 `P`로 퇴행 | `→` 문서 끝 포화 + 멱등 보정자의 교환(훼손 대신 위치 오차) — `ddp`에서 재현, keyboard 경로에선 미해소·D1b `.paste` 하이브리드가 포화 자체를 없앤다 | [20260808_last-line-linewise-paste-degrades-to-P.md](references/20260808_last-line-linewise-paste-degrades-to-P.md) |

### 전략 디스패치·요소 리졸버

| 결정 | 문서 |
|---|---|
| 요소 계열은 속성 노출로 판별, 모르면 `.textArea`, 전환 직후만 `.unresolved` | [20260801_element-family-resolution.md](references/20260801_element-family-resolution.md) |
| AX 호출은 메인 밖 — 리졸버 전용 큐, 디스패치 읽기는 게시 큐 lazy, 타임아웃 50ms | [20260802_ax-reads-off-main-50ms-timeout.md](references/20260802_ax-reads-off-main-50ms-timeout.md) |
| keyboard 정확화에서 읽기는 분기의 근거, 스트로크 수의 근거가 아니다 | [20260803_keyboard-refinement-stale-read-direction.md](references/20260803_keyboard-refinement-stale-read-direction.md) |
| 소프트 랩 linewise 는 창 읽기로 해소되지 않는다 — 수용 엣지 유지 | [20260803_soft-wrap-linewise-not-resolved-by-window-read.md](references/20260803_soft-wrap-linewise-not-resolved-by-window-read.md) |
