# Switch the agent documents and source text to English

## Goal

Everything an agent or contributor reads in this repository is in English: the three context skills (rules, templates, documents, evals), CLAUDE.md, the `.github` comments, and the Swift comments, test names and log messages. The context skills are marked `context-kit-language: "en"`.

## Done

- [x] Surveyed the Korean text and fixed the order of work
- [x] Fixed the glossary with the user (skill terms follow context-kit `baseline/en`; domain terms below)
- [x] context-kit upgrade ko → en and baseline 1 → 2: `SKILL.md` ×3, `_template.md` ×3, the CLAUDE.md workflow section
- [x] Translated the index tables, architecture references, decisions references, plans references and `evals.json` (prompts stay in Korean)
- [x] Translated the rest of CLAUDE.md
- [x] Translated the `.github` comments (workflows, dependabot, issue template)

## Remaining

- [ ] Translate the Swift text: comments, then `@Test` names and test literals, then log messages and labels
- [ ] (Optional) translate the auto-memory files outside the repository
- [ ] Open the pull request

## Context in progress

- Work branch: `docs/english-migration`, one commit per step, one pull request at the end. This work goes before other work
- `architecture/references/ax-adapter.md` quotes the Korean DEBUG log `소비 순서 미보장` (`KeyboardAdapter.swift`); change the quote when the Swift log messages are translated
- Spelling is British in the skills (`behaviour`), as in the context-kit baseline
- The worktree `feat-line-end-shorthand-y` will conflict with the Swift step; it rebases after this merges

## Domain glossary (for this migration only; deleted with the plan)

Code identifiers win. A term not listed is translated by context; once chosen, it stays the same everywhere.

| Korean | English |
|---|---|
| 게시 / 게시 확정 | post / posted |
| 합성 이벤트 / 재진입 마커 | synthetic event / reentrancy marker |
| 킬스위치 / 예외 폭주 | kill switch / failure burst |
| 실행 중단 래치 / 원자 그룹 | execution abort latch / atomic group |
| 가로채기 / 탭 워치독 | interception / tap watchdog |
| 판정 (auto) / 판정 계층 | verdict / verdict layer |
| 프로브 / 실증 | probe / proof (element proof, read/write proof) |
| 강등 / 거부 목록 / 기상 | demotion / deny list / wake |
| 요소 계열 / 리졸버 | element family / resolver |
| 정확화 / 정확화 표 | refinement / refinement table |
| 앵커 / 재앵커 / 앵커 사다리 | anchor / re-anchor / anchor ladder |
| 무상태 폴백 / 되읽어 검증 | stateless fallback / read-back verification |
| 위임 / 위임 표 | delegation / delegation table |
| 통과 / 탈출 / 취소 | pass-through / escape / cancel |
| 캐럿 / 시각 줄 / 논리 줄 / 소프트 랩 | caret / visual line / logical line / soft wrap |
| 줄 단위 / 문자 단위 / 줄 반올림 | linewise / charwise / line rounding |
| 스트로크 / 페이싱 / 착지 | stroke / pacing / landing |
| 정직한 스킵 / 수용 엣지 / 경합 | honest skip / accepted edge / contention |
| 시딩 / 재정의 / 번들 | seeding / override / bundled |
| 실측 / 도그푸딩 / 파생 질의 | measured / dogfooding / derived query |

## Related links

- architecture: [system-overview.md](../../architecture/references/system-overview.md)
