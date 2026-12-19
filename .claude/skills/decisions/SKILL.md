---
name: decisions
description: >
  The weighty technical decisions of VimAction (a macOS app for system-wide Vim key bindings) — the reasons
  and the rejected alternatives — recorded and looked up.
  Use whenever: (1) something already decided is about to be changed or reverted — BEFORE touching
  the structure, the execution strategy, the engine output contract, the safety mechanisms, the config schema,
  build and distribution, check the table below first, even when the user never says "decision";
  (2) someone asks why it was decided that way — "why did we go with X?", "왜 X 로 결정했었지?",
  "예전에 어떻게 하기로 했더라?", "이거 언제 바뀐 거야?";
  (3) alternatives were compared and one was rejected, or the user says "let's switch from X to Y",
  "record this decision", "X 대신 Y 로 바꾸자", "이 결정 기록해줘".
  Recording happens only after the user approves. The current structure itself belongs to the architecture skill, work in progress to the plans skill.
metadata:
  context-kit-baseline: "2"
  context-kit-language: "en"
---

# Decisions — the reasons behind choices that must not be reverted

Purpose: keep the "why" that cannot be learned even after reading the code, the tests and the structure documents.
The more documents there are, the harder the needed decision is to find and the more there is to read each time. So record little. Not recording is the default.

Division of roles:
- This skill: "why it was decided that way"
- architecture skill: "what is the structure now"
- plans skill: "what is being worked on now"

## Recording criteria

The question: "Without this record, would someone who has read the code, the tests, architecture and CLAUDE.md take this for a mistake and revert it?"

Record only when **all three** conditions hold.

1. The reason cannot be read anywhere in the repository. If the code, the tests, architecture or CLAUDE.md already carry it, do not record
2. There is a real pull to revert it. A more common or more plausible-looking alternative exists. A choice with no alternative is not a decision
3. It does not fit in a lighter place. Try the table below from the top; only what reaches the bottom is written here

| Content | Where it goes |
|---|---|
| The fact that the behaviour is this | A test (for the engine, the `VimEngineTests` fixtures) |
| The reason for one spot in the code | A code comment |
| One to three lines of reason beside a structure | A why note in architecture |
| A rule that always holds | CLAUDE.md |
| What fits in none of the above | decisions |

What reaches the last row: explaining the rejected alternatives with their reasons takes more than three lines, it spans several structure documents, or it is a decision about direction with no structure to attach to.

Record:
- A choice of structure or direction where a plausible alternative was rejected for a reason
- A choice whose reason is a measurement. Keep the conditions and the numbers
- A choice whose reason is an outside constraint the code does not show (macOS and TCC behaviour, the lies of an app's AX implementation, signing and distribution requirements)
- A choice to deliberately differ from Vim's behaviour. The reason must remain, or it will later be fixed as a bug

Do not record:
- Following Vim's behaviour as it is, or the definition of how a feature behaves → a test or architecture
- Tuning values (timeouts, radii, counts) → the constant in the code and a comment beside it. Record only when a measurement rejected an alternative, under "a choice whose reason is a measurement"
- A phenomenon seen while dogfooding → a test that reproduces it, or the invariants and constraints in architecture
- Order of work, how it is split into pull requests, schedule → plans
- Conventions → CLAUDE.md
- Rules for maintaining documents and skills → written directly into that SKILL.md

## Recording procedure

1. Do not record on your own. At the end of the work, propose a candidate as "one line of decision, plus why it meets the three conditions", and write only what the user approves. Even when the user says "record this", if it falls short of the criteria, propose the lighter place first
2. One pull request usually has zero candidates. With two or more, first suspect that the definition of a feature's behaviour has mixed in
3. Copy `references/_template.md` to `references/yyyymmdd_<kebab-case-slug>.md`. The date is the day of the decision; confirm it with `date +%Y%m%d`
4. One document is one decision, up to 40 lines. It holds only the decision, the reasons and the rejected alternatives. No story of the review, no list of code paths, no pull request numbers. Past 40 lines, first check whether narrative or a second decision has mixed in
5. Add a row to the matching area section of the table below. Within a section, insert it in file-name order (which is decision-date order). Do not append at the end: branches that each append end up editing the same line and conflict
6. If the structure is affected, update the architecture reference in the same turn and link this document from its why note

## When a decision changes

Changing a decision is the same as recording one: only after the user approves. When proposing, show the result of the test below together with the handling it leads to. If the user picks the other handling, follow that.

The test — has the old decision document gone out in a release:

```bash
git tag --contains $(git log --diff-filter=A --format=%h -1 -- <old decision document path>)
```

No output means it is not yet in effect; a tag means it is in effect. A document that is not committed yet is also not yet in effect.

| Situation | Handling |
|---|---|
| A decision not yet in effect changes | Rewrite the same file as the new decision. If the topic or the decision date changed, rename it with `git mv` |
| A decision not yet in effect goes away | Delete the file and its row in the table |
| A decision in effect is overturned (the same when only part is overturned) | Write a new document, put a one-line marking on the old one, remove the old row from the table. The old file stays |

When rewriting a decision not yet in effect:
- It was never in force, so do not write a `Previous decision` section
- If the dropped option is a plausible alternative, keep it as one row in the `Rejected alternatives` table

When overturning a decision in effect:
- The new document holds the **whole** current decision on that topic. Move over what is still valid in the old document and the alternatives that are still rejected. Do not create partial supersedes
- In the new document's `Previous decision` section, link the old document and write in two or three lines what it was and why it changed
- Put one line at the very top of the old document: `> Superseded by [yyyymmdd_new.md](yyyymmdd_new.md)`. Leave its body as it is
- Do not hang tails such as "(… partly superseded)" on rows of the table
- Exception — when the old document holds several independent decisions in one file and cannot be replaced as a whole, keep it in the table and rewrite its row to what remains valid. At the very top of the old document put `> Superseded (partial) by [...](...) — <the part overturned>`

In every case, before renaming or deleting a file or removing its row, find the links that point at it and fix them together. Citations also live in source comments, so search the whole repository:

```bash
git grep -n "<old file name>"
```

If a why note in architecture points at the old document, point it at the new one.

## Looking up

- Pick only the related documents from the table below. Do not read them all
- The documents in the table are the decisions currently valid. If it is not in the table, no decision is recorded. Do not answer by guessing a reason from the code. Say there is none
- A file in `references/` that is not in the table is an overturned decision. Read it directly only when investigating "why was it that way then, and why did it change". Deleted documents are in git: `git log --diff-filter=D --name-only -- .claude/skills/decisions/references`

## Writing rules

- A row of the table is one line of about 60 characters stating the decision. Reasons, alternatives and change history stay in the document
- One bullet is one line. Comparing alternatives is a table
- When the table passes 40 rows, tell the user before writing a new one and ask them to confirm. It is not a limit; it is a sign that the recording criteria may be leaking

## Project adjustments

When a rule in this file is changed, write here what changed and why. What is written here overrides the rules above.

- The old documents were merged by topic and rewritten on 2026-12-13. A file added then can test as not yet in effect under the command above. If the document's `Decided` date is earlier than the date of the last release tag, judge it in effect. Delete this line when the next release tag is made
- The description carries its trigger phrases in both English and Korean. The documents are in English, but the user talks to the agent in Korean

## Decision table

One section per area: a `###` heading with the area's name, then its own table with the header below. Within a section, file-name order. When no section fits, make a new one.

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

| 결정 | 문서 |
|---|---|
| 스크롤은 ↓/↑ 반복 — 페이지 키는 다음 모션에 원위치(실측) | [20260730_scroll-arrow-repetition.md](references/20260730_scroll-arrow-repetition.md) |
| 비-QWERTY 는 논리 ANSI 키코드를 게시 직전 역조회 치환, 실패 시 보류 | [20260806_non-qwerty-command-key-handling.md](references/20260806_non-qwerty-command-key-handling.md) |
| 붙여넣기 wise 는 우리 편집 기억(델타-1) 우선, 끝 개행은 외부 복사 폴백 | [20260806_paste-wise-resolution.md](references/20260806_paste-wise-resolution.md) |
| 5ms 스트로크 페이싱은 착지 의존 그룹만 — 스크롤·카운트 버스트 제외 | [20260831_stroke-pacing-scope.md](references/20260831_stroke-pacing-scope.md) |

### 실행 계층 — Visual 시퀀스

| 결정 | 문서 |
|---|---|
| keyboard Visual 은 앵커 상태로 재앵커, 증명 못 하면 무상태 폴백 | [20260805_keyboard-visual-anchor-reanchor-stateless-fallback.md](references/20260805_keyboard-visual-anchor-reanchor-stateless-fallback.md) |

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

### 수용 엣지 — keyboard 경로

| 결정 | 문서 |
|---|---|
| undo 는 `Cmd-Z` 위임 — 합성 편집은 1 undo 단위(실측), change 만 2단위 수용 | [20260726_undo-unit-cmdz-policy.md](references/20260726_undo-unit-cmdz-policy.md) |
| keyboard linewise 는 시각 줄 — 소프트 랩 수용, 단락 바인딩 실측이 재개 조건 | [20260803_keyboard-linewise-visual-lines-soft-wrap-accepted.md](references/20260803_keyboard-linewise-visual-lines-soft-wrap-accepted.md) |

### 전략 디스패치·요소 리졸버

| 결정 | 문서 |
|---|---|
| 요소 계열은 속성 노출로 판별, 모르면 `.textArea`, 전환 직후만 `.unresolved` | [20260801_element-family-resolution.md](references/20260801_element-family-resolution.md) |
| AX 호출은 메인 밖 — 리졸버 전용 큐, 디스패치 읽기는 게시 큐 lazy, 타임아웃 50ms | [20260802_ax-reads-off-main-50ms-timeout.md](references/20260802_ax-reads-off-main-50ms-timeout.md) |
| keyboard 정확화에서 읽기는 분기의 근거, 스트로크 수의 근거가 아니다 | [20260803_keyboard-refinement-stale-read-direction.md](references/20260803_keyboard-refinement-stale-read-direction.md) |
