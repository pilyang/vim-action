# 붙여넣기 wise — 우리 편집 기억(델타-1) 우선, 끝 개행은 외부 복사 폴백

- **결정일**: 2026-08-06

## 결정

- 클립보드를 쓰는 편집 전부(delete·change = `Cmd-X`, yank = `Cmd-C`)는 게시 확정(`.groups`) 시 `PasteWiseResolver` 에 그 시점의 `NSPasteboard.changeCount` 와 내용 wise 를 기록한다
- 붙여넣기 때 `changeCount` 가 기록 대비 정확히 +1 이면 기억한 wise 를 쓰고, 아니면 끝 개행 휴리스틱(`isNewline` — `\r`·`\u{2028}` 포함)으로 정한다
- 클립보드에 텍스트가 없으면(빈 문자열·이미지·파일 URL) 기억이 있어도 정직한 스킵이다

| 편집 | 기록 wise |
|---|---|
| `op ≠ change`, `.line`/`.linewiseMotion` (`dd`·`yy`·`dj`·`dG`) | linewise |
| `.change`, `.line`/`.linewiseMotion` (`cc`·`cgg`) | charwise — 줄 유지 반올림이라 개행이 없다 |
| `.motion`/`.textObject`, 전 op (`x`·`dw`·`diw`·`y$`) | charwise |
| `.selection` (Visual `d`/`y`/`c`) | 세션 wise — 게시 확정된 `beginSelection`·`switchSelectionWise` 의 값 |
| 미지의 `TextRange` | 기록 안 함 → 휴리스틱 |

- 세션 wise 는 엔진 상태가 아니라 게시 확정 스트림(화면 진실)을 따른다. `forgetSelectionWise` 는 `beginSelection` 마다 게이트·게시 확정과 무관하게 부른다

## 근거

- 시스템 클립보드가 무명 레지스터인데 패스트보드에는 wise 메타데이터가 없다. 우리가 낸 편집은 추론할 필요가 없고, 휴리스틱이 필요한 것은 외부 복사뿐이다
- 실측(같은 한 줄의 `yy`): TextEdit 44바이트·개행 1개(linewise ✓), Notion 12바이트·개행 0개 = 블록 하나(charwise ✗). 천천히 눌러도 재현돼 타이밍이 아니라 앱의 결정적 동작이다
- 반대 방향 오판도 있다: 줄 끝 `x`·개행을 문 charwise 선택은 내용이 개행으로 끝나 linewise 로 오판된다
- 델타-1: 0 이면 대상 앱이 아직 안 썼거나(비동기 처리) 잘라낼 것이 없어 클립보드는 이전 내용이고, 2 이상이면 다른 쓰기가 끼어들었다. 둘 다 폴백이 정답이라 stale 경합과 게시 드롭(`Cmd-X` 미게시 → 카운트 미증가)도 흡수한다
- 스킵된 `V`→`v` 전환에서는 화면 선택이 줄 단위 그대로인데 엔진 wise 는 charwise 다. 게시 확정된 전환만 따라야 `d` 가 자른 내용과 일치한다
- 걸러진 begin(`.nonText`·`.unresolved`)은 note 를 못 남긴다. 옛 세션 wise 를 잊지 않으면 다음 `.selection` 편집이 낡은 wise 로 기록된다. 망각은 기록이 아니라 오염 방향이 없다

## 기각한 대안

| 대안 | 기각 이유 |
|---|---|
| 끝 개행 휴리스틱 단독 (처음 택했던 안) | Notion `ddp` 가 줄을 중간에서 쪼갠다 |
| 붙여넣기 전 정착 지연·`changeCount` 폴링 | 원인이 타이밍이 아니라 앱의 결정적 동작이라 고치지 못한다 |
| HTML 등 다른 패스트보드 타입 검사 | 블록/인라인 마크업이 앱마다 달라 휴리스틱이 하나 더 늘 뿐이다 |
| Notion 은 앱 프로파일로 해결 | 앱 축의 예외가 아니라 추론 자체가 불필요한 경우다 |
| linewise 편집만 기억, 나머지는 휴리스틱 | 줄 끝 `x`·개행 포함 선택에서 결정적으로 틀리고, Notion `Vd` 뒤 `p` 가 깨진 채 남는다 |
| 엔진 `.selection` 에 linewise 동봉 | 엔진 API 변경이고, 스킵된 `V`→`v` 에서 엔진 wise ≠ 화면 wise 라 오히려 틀린다 |
| `VisualAnchorTracker` 에 병합 | 앵커 폐기는 세션이 살아 있어도 일어나 폐기 규칙이 다르고, 읽기 실패 폴백 경로(Slack·VS Code)에는 앵커 상태가 없다 |
