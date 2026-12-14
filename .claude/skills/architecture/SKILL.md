---
name: architecture
description: >
  VimAction(macOS 전역 Vim 키바인딩 앱)의 현재 구조 — 컴포넌트 경계, 키 입력에서 실행까지의 흐름, 불변식 — 를
  기록하고 최신으로 유지하는 skill. references/ 에 구조 문서를 나누어 두고 필요한 문서만 읽는다.
  Use whenever: (1) 구조·흐름 파악이 필요할 때 — "구조가 어떻게 되지?", "이 컴포넌트 책임이 뭐지?", "이건 어디서 처리해?",
  "how does X work" — 코드를 뒤지기 전에 references 를 먼저 본다;
  (2) 구조에 영향을 주는 코드 작업을 시작하거나 마쳤을 때 — 이벤트 탭, 모드 엔진, 전략 디스패처, AX/Keyboard 어댑터,
  ActionExecutor, 설정·프로파일, 앱 셸, 오버레이의 타입·타깃 추가·이동·삭제, 컴포넌트 사이 계약 변경, 의존성 추가 —
  시작 전에 관련 문서를 읽고, 작업을 마친 같은 턴에 문서를 갱신한다. 사용자가 "architecture" 라고 말하지 않아도 해당한다;
  (3) "/architecture", "구조 문서 확인", "구조 문서 갱신" 명시 요청.
  결정의 근거는 decisions skill, 진행 중인 작업은 plans skill 이 담당한다.
metadata:
  context-kit-baseline: "1"
  context-kit-language: "ko"
---

# Architecture — 현재 구조의 단일 소스

목적: 구조 문서가 항상 코드의 현재 상태를 반영한다.
낡은 문서는 잘못된 전제로 작업하게 만든다. 그래서 적게 기록하고 확실히 최신으로 유지한다.

역할 분담:
- 이 skill: "지금 구조가 어떤가" — 현재 상태만
- decisions skill: "왜 그렇게 정했는가" — 무게 있는 결정은 그쪽에 있고 여기서는 링크한다
- plans skill: "지금 무엇을 하는 중인가"
- CLAUDE.md: 명령, 컨벤션, 항상 지켜야 하는 규칙. 여기에 옮겨 적지 않는다

## 기록 기준

판정: "코드 1~2개 파일을 5분 읽어서 알 수 있는가?" 알 수 있으면 코드가 곧 문서다.

기록한다:
- 여러 파일·타깃에 걸친 흐름 — `CGEventTap` → `KeyTranslator` → `VimEngine` → 디스패처 → 어댑터 → `ActionExecutor`
- 컴포넌트 경계와 외부 접점 — 엔진과 앱 사이의 계약, Accessibility API, 합성 이벤트, YAML 설정, `UserDefaults`
- 어기면 조용히 깨지는 불변식 — 예: 모든 합성 이벤트는 단일 `ActionExecutor` 를 거쳐 재진입 마커를 단다
- why 노트 — 되돌릴 위험이 있거나 코드에 안 보이는 제약이 근거일 때, 해당 구조 옆에 1~3줄

코드에 맡긴다: 함수 시그니처, 단일 파일 내부 로직, 디렉터리 트리, 키 → 액션 매핑 전수(엔진 픽스처 테스트가 SSOT), 설정 스키마의 필드 목록(`CONFIGURATION.md` 와 파서가 SSOT), 조절값 목록(코드 상수가 SSOT).

`references/system-overview.md` 는 진입점이다. 전체를 컴포넌트 수준에서 보여주고 상세는 개별 reference 로 나눈다.

## 작성 규칙

- 기본 언어는 한국어. 기술 용어, 타입·함수 이름, 코드 구문은 English 를 유지한다
- 흐름·관계가 노드 3개 이상이면 mermaid, 같은 속성 축의 나열은 표, 산문은 why 와 불변식 설명에만
- 다이어그램·표에 담은 내용은 산문으로 반복하지 않는다
- bullet 한 항목 = 한 줄
- 문서당 200줄 이내. 넘으면 먼저 "코드에 맡긴다" 항목이 섞였는지 확인하고, 덜어내거나 주제를 나눈다
- reference 하나는 작업 하나가 통째로 읽는 단위다. 따로 읽히는 주제 여럿이 한 파일에 모이면 나눈다
- 현재 상태만 쓴다. 이전 값, 변경 이력, 마일스톤 경위는 git 이 보존한다
- 아직 구현되지 않은 설계는 `(예정)` 으로 표시한다
- 구조가 사라지면 붙어 있던 why 노트도 함께 지운다
- 결정 문서가 있는 근거는 why 노트 1~3줄 + 링크까지만 쓴다. 결정 문서의 본문을 반복하지 않는다

## 읽기 — 구조 파악이 필요할 때

1. 아래 Reference 표에서 관련 문서만 골라 읽는다. 전부 읽지 않는다
2. 문서가 마지막으로 바뀐 커밋 이후 `paths` 에 커밋이 있는지로 최신성을 판정한다. 기준 커밋은 문서에 적지 않고 git 에서 얻는다:
   ```bash
   git log --oneline $(git log -1 --format=%h -- <문서 경로>)..HEAD -- <paths...>
   ```
   - 출력 없음: 최신이다. 그대로 쓴다
   - 출력 있음: 그 커밋이 문서와 어긋나면 먼저 갱신한 뒤 쓴다. 어긋남이 없으면 frontmatter 의 `last-verified` 만 오늘로 올린다 (문서가 바뀌어야 기준 커밋이 앞으로 간다)
   - 문서가 아직 커밋되지 않음: 판정할 수 없다. 이 명령은 어느 쪽이든 아무것도 출력하지 않는다. 검증되지 않은 문서로 보고 코드와 대조한다
3. 문서에 없는 질문이면 코드를 읽어 답하고, 기록 기준에 맞으면 새 reference 로 남긴다
4. 읽은 불변식·계약을 따른다. 따를 수 없으면 그것은 구조를 바꾸는 일이다. 사용자에게 알리고, decisions skill 의 표에 걸리는 결정이 있는지 먼저 본다

## 갱신 — 구조가 바뀌었을 때

구조에 영향을 주는 작업을 마친 같은 턴에:

1. 영향받는 reference 를 갱신한다. 새 영역이면 `references/_template.md` 를 복사해 `references/<kebab-case-slug>.md` 로 만들고 아래 표에 행을 추가한다
2. `last-verified` 를 오늘 날짜로 올린다 (`date +%Y-%m-%d`)
3. 컴포넌트 수준에 영향이 있으면 `system-overview.md` 도 갱신한다
4. 무게 있는 결정이 포함되면 decisions skill 의 절차(제안 → 승인)를 따르고 why 노트에서 링크한다. 결정 기록이 없어도 구조 문서는 갱신한다

문서 갱신은 코드 변경과 같은 PR 에 넣는다. PR 없이 직접 커밋하는 작업이면 같은 커밋에 넣는다. 구현을 별도 branch 나 worktree 의 워커에 맡긴 경우에도 머지 전에 그 branch 에 커밋한다. 워커가 쓰든 조율 세션이 쓰든 상관없다. 그러면 문서의 커밋이 기준 커밋이 되거나 코드 커밋 뒤에 와서 최신성 판정에 걸리지 않는다. 오타 수정처럼 문서만 고치는 커밋도 기준 커밋을 옮기므로, 그때 `paths` 의 코드와 어긋남이 없는지 함께 확인한다.

## 명시 호출 — `/architecture`

- 인자 없음: 모든 reference 에 위 `git log` 판정을 돌려 상태를 표로 보고한다. 갱신은 사용자 확인 후 한다
- `update` 또는 영역 지정: 해당 문서를 검증하고 바로 갱신한다

## Reference 문서 형식

`references/_template.md` 를 복사해 시작한다. `paths` 는 문서가 실제로 설명하는 코드 경로만 넣는다. 넓게 잡으면 무관한 커밋마다 검증이 걸려 판정이 무의미해진다. `system-overview.md` 는 예외다. `paths` 는 문서가 이름을 든 컴포넌트의 최상위 소스 디렉터리이고, 여기서의 검증은 컴포넌트나 전체 흐름이 바뀌었는지만 본다.

## 프로젝트 조정

이 파일의 규칙을 바꾸면 무엇을 왜 바꿨는지 여기에 적는다. 여기에 적은 내용이 위 규칙보다 우선한다.

- 용어: why 노트, reference, 불변식, `(예정)`
- skill 이름은 `architecture`(단수)로 유지한다. 지시 파일·다른 skill·소스 주석이 이 경로를 인용하고, 이름을 바꿔 얻는 것이 없다 (pre-10)
- 진입 문서는 `references/system-overview.md` 로 유지한다. 이유는 위와 같다 (pre-10)
- `system-overview.md` 의 `paths` 는 아직 위 예외 규칙 이전 형태(탭·번역기 파일 세 개)다. 그 문서의 내용을 고칠 때 예외 규칙에 맞춘다. 형식만 맞추려고 따로 고치지 않는다

## Reference 표

행은 문서가 추가·삭제·이름 변경될 때만 바꾼다. 내용은 문서가 다루는 주제 한 줄이다. 구현 상태와 코드 경로는 넣지 않는다 (경로는 각 문서 frontmatter 의 `paths`).

| 문서 | 다루는 주제 |
|---|---|
| [system-overview.md](references/system-overview.md) | 키 입력에서 실행까지의 전체 파이프라인과 컴포넌트별 책임, 탭 배선·키 번역 |
| [mode-engine.md](references/mode-engine.md) | 순수 Swift 모드 엔진의 `Key` → `VimAction` 계약과 불변식 |
| [strategy-dispatch.md](references/strategy-dispatch.md) | 앱 수준 게이트와 AX / Keyboard 전략 선택 플로우 |
| [auto-strategy-probe.md](references/auto-strategy-probe.md) | auto 전략의 판정 계층·캐시 수명·런타임 강등·관측 |
| [ax-adapter.md](references/ax-adapter.md) | Accessibility 어댑터의 쓰기 통로·위임 표·되읽어 검증·Visual 세션 경로 |
| [keyboard-adapter.md](references/keyboard-adapter.md) | Keyboard 어댑터의 요소 계열 걸러내기·force-text·게이트·편집/명령/모션 매퍼·정확화 표 |
| [keyboard-adapter-visual.md](references/keyboard-adapter-visual.md) | Keyboard Visual 세션의 앵커 상태·자가 검증·재앵커 정확화·무상태 폴백 |
| [focus-and-dispatch-reads.md](references/focus-and-dispatch-reads.md) | 포커스 리졸버의 계열 캐시와 디스패치 경로의 AX 읽기·파생 질의 |
| [reentrancy-and-safety.md](references/reentrancy-and-safety.md) | 합성 이벤트 마커 불변식, 단일 `ActionExecutor`, 킬스위치·중단 래치·원자 그룹 |
| [profiles-and-config.md](references/profiles-and-config.md) | YAML 설정의 시딩·스키마·앱별 프로파일·리로드와 `UserDefaults` 경계 |
| [app-shell.md](references/app-shell.md) | 메뉴바·설정 창·Dock 아이콘 수명·로그인 자동 시작·업데이트·온보딩 |
| [mode-indicator-overlay.md](references/mode-indicator-overlay.md) | 온스크린 모드 인디케이터의 두 겹 오버레이·앵커 사다리·표시 판정·색 |
