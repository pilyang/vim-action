# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

# VimAction

macOS 메뉴바 백그라운드 앱 — 시스템 전역 Vim 키바인딩 (Swift/SwiftUI, Xcode).

<!-- context-kit:workflow:start -->
## Project skills (required workflow)

- To understand the structure or a flow, or before starting work that affects the structure, read the current structure with the **architecture skill** first. When that work finishes, update the structure documents in the same turn. Update them even when no decision is recorded.
- Before changing something already decided, or when the reason is in question, look at the table of the **decisions skill** first. Do not record decisions on your own: at the end of the work propose candidates, and record only what is approved. Not recording is the default.
- At the start of a session or when picking work up, check the active plans with the **plans skill** first. Recording a plan for multi-session work, updating its progress and cleaning it up when finished also go through the plans skill.
- Facts about Vim behaviour and the definition of how a feature behaves live in the tests, tuning values in the code constants and their comments, conventions and always-on rules in this file — none of them is recorded in decisions.
<!-- context-kit:workflow:end -->
- The rules of the three skills above (each `SKILL.md`, `references/_template.md`, this section) are maintained with [context-kit](https://github.com/pilyang/context-kit). To bring the rules up to the latest baseline, use context-kit's upgrade; what this repository deliberately does differently goes in each skill's "Project adjustments" section.

## 자주 쓰는 명령

```bash
# 엔진(순수 Swift) 테스트 — 가장 빠른 피드백 루프
swift test --package-path Packages/VimActionCore

# 엔진 테스트 하나만
swift test --package-path Packages/VimActionCore --filter <TestClassOrMethodName>

# 앱 유닛 테스트 (UI 테스트 제외)
xcodebuild test -project VimAction.xcodeproj -scheme VimAction \
  -destination 'platform=macOS' -only-testing:VimActionTests

# 앱 빌드만 (CI와 동일 — 서명 없이 컴파일 검증)
xcodebuild build -project VimAction.xcodeproj -scheme VimAction \
  -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO

# 도그푸딩 로그 관측 — `.debug`는 로그 저장소에 남지 않아 `log show`로는 판정 불가하고,
# zsh에서 `log`가 가려져 절대 경로가 필요합니다.
/usr/bin/log stream --level debug --predicate 'subsystem == "dev.pilyang.VimAction"'
```

CI(GitHub Actions)는 위의 엔진 테스트와 앱 빌드 두 잡을 PR·main push마다 실행합니다.
**빌드 경고 기준선은 0건입니다** — 새 경고가 생기면 그 자리에서 처리하세요.

## 커밋·릴리스 태그 컨벤션 (2026-08-11부터)

- **커밋 메시지는 영어**로 작성합니다 — `feat(scope): ...` 형식, 타입·본문 모두 소문자 영어 (feat, fix, docs, chore 등).
- **릴리스 태그도 영어**로 작성합니다 — 태그 이름은 `vX.Y.Z`, annotated tag 메시지와 릴리스 노트 전부 영어.
- **릴리스 노트의 원본은 annotated tag 본문입니다** — 반드시 `git tag -a vX.Y.Z`로 만들고, 제목 줄은 `VimAction X.Y.Z`, 빈 줄 뒤 본문에 변경사항을 씁니다. 이 본문이 **앱 업데이트 다이얼로그**(마크다운 렌더)와 **GitHub Release 본문 맨 위**에 그대로 실립니다. lightweight 태그나 빈 본문은 릴리스 워크플로가 빌드 전에 거부합니다. 제목 줄은 노트에 들어가지 않습니다(릴리스 제목이 따로 붙습니다).
- **릴리스 노트는 짧게** 씁니다 — 업데이트 다이얼로그에서 읽는 글이라 긴 산문은 읽히지 않습니다. **문단 1~2개**를 목표로, 사용자에게 보이는 변화만 사용자의 언어로 씁니다. 그 릴리스의 모든 변경을 담으려 하지 마세요 — 전수 목록은 GitHub Release에 "What's Changed"로 자동으로 이어 붙습니다. 커밋 타입 접두(`feat:`)·PR 번호·트레일러(`Co-authored-by:`)는 넣지 않습니다. 마크다운으로 렌더되므로 줄 첫머리의 `#`·`>`·`1.`은 의도치 않게 헤딩·인용·목록이 됩니다.
- **PR 제목·본문도 영어**로 작성합니다 (2026-08-15부터).
- git 히스토리의 기존 스타일(대문자 `FEAT(...)` + 한국어)은 이 규칙 이전 것입니다 — 히스토리 스타일을 따라 하지 말고 이 규칙을 따르세요.

## 아키텍처 큰 그림

키 입력은 단일 `CGEventTap` 하나로만 진입 → `KeyTranslator`가 CGEvent를 `Key`로 정규화 → 순수 Swift **모드 엔진**(`Packages/VimActionCore`의 `VimEngine`, macOS 의존성 없음)이 `Key`를 추상 `VimAction`으로 해석 → **전략 디스패처**가 앱/요소별로 Accessibility(AXUIElement) 실행 vs Keyboard(합성 이벤트) 실행을 선택 → 모든 출력은 단일 `ActionExecutor`를 거치며 합성 이벤트에 재진입 마커를 붙여 무한 루프를 방지합니다.

핵심 불변식: 해석(엔진)과 실행(어댑터)은 분리 — 엔진은 실행 방법을 전혀 모릅니다. 엔진 로직은 `swift test`로 macOS 없이 테스트합니다. 상세 구조·불변식은 architecture 스킬의 references가 SSOT입니다.

## 테스트를 쓸 때 알아둘 것

**주입 seam**: 합성 출력은 `ActionExecutor(postEvent:)`에 수집기를 주입해 키코드·플래그·마커를 검증합니다 (CGEvent 생성은 TCC가 불필요해 headless로 됩니다). 설정 계층은 `ConfigLoader.FileSystem`·`ConfigSeeder.FileSystem`에 인메모리 구현을 주입합니다 — **어떤 테스트도 실제 `~/.config`를 건드리면 안 됩니다.**

**XCTest 하위에서 기본값이 바뀝니다**: 실행 sink와 `FrontmostAppGate`는 XCTest에서 무해한 것으로 바꿔치기됩니다. 그냥 두면 테스트가 실제 화살표 키를 머신에 주입하거나, Ghostty에서 테스트를 돌릴 때(주력 터미널이라 정상 워크플로우입니다) 앱 게이트가 켜져 결정 테스트가 통째로 뒤집힙니다. 동작을 검증하는 테스트는 `init`으로 자기 것을 주입하세요.

**단언 함정 — `defaults.bool(forKey:)`는 미설정 키에도 `false`를 돌려줍니다.** 영속을 검증할 때 `object(forKey:) != nil`을 앞세우지 않으면 영속 코드를 통째로 지워도 테스트가 통과합니다 (M1에서 실제로 4곳이 이 상태였습니다). 같은 이유로, 파일을 "덮어쓰지 않는다"를 검증할 때는 내용 비교가 아니라 **쓰기 seam 호출 여부**를 단언하세요 — 같은 바이트로 덮어쓰는 회귀는 내용 비교로 잡히지 않습니다.

## Swift 6 언어 모드 — 남은 항목 3곳

프로브(2026-09-16)에서 앱 소스에 남은 Swift 6 엄격 동시성 위반은 다음 3곳입니다. 나머지 앱 소스는 깨끗합니다.

- `AccessibilityPermissionMonitor.swift` — `kAXTrustedCheckOptionPrompt`(전역 `var`) 참조
- `EventTapController.swift` — non-Sendable `CGEvent`를 동시성 경계 너머로 보냄 (CoreGraphics `@preconcurrency` import 권고 동반)
- `ModeIndicatorPanel.swift` — 페이드아웃 `completionHandler`(Sendable 클로저)에서 main actor 격리 `alphaValue`·`orderOut` 접근

**`SWIFT_VERSION=6.0` 오버라이드는 프로브로 쓸 수 없습니다** — 명령줄 설정은 SPM 의존성 Yams까지 Swift 6 모드로 컴파일해, Yams 에러로 앱 타깃에 닿기 전에 빌드가 멈춥니다. 대신 Swift 5 모드 그대로 `SWIFT_STRICT_CONCURRENCY=complete`를 주면 같은 문제가 경고로 나오고 빌드는 끝까지 갑니다. pbxproj를 고치지 말고 **명령줄 오버라이드**로 하면 되돌림 실수가 원천 봉쇄됩니다. `clean`이 필요합니다 — 증분 빌드는 컴파일을 건너뛰어 경고가 0건으로 보입니다:

```bash
xcodebuild clean build -project VimAction.xcodeproj -scheme VimAction \
  -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO SWIFT_STRICT_CONCURRENCY=complete \
  2>&1 | grep "warning:" | grep "$PWD/VimAction/" | sort -u
```

## Accessibility(TCC) 권한 — 로컬 개발 시 주의

앱은 런타임 TCC로 **Accessibility 권한만** 요청합니다 (Input Monitoring 불필요, App Sandbox 해제됨).

**도그푸딩은 Developer ID 서명 빌드 권장** (2026-08-10부터 — 이 머신 키체인에 Developer ID Application 인증서 있음). 서명 identity가 안정적이라 `/Applications`에 교체 설치해도 **TCC 부여가 리빌드에 유지**되어 아래 리셋 절차가 불필요합니다:

```bash
# 산출물 .app을 /Applications/VimAction.app 으로 교체 후 실행
xcodebuild build -project VimAction.xcodeproj -scheme VimAction -configuration Release \
  -destination 'platform=macOS' \
  CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM=X6DU3VVLRZ \
  CODE_SIGN_IDENTITY="Developer ID Application" ENABLE_HARDENED_RUNTIME=YES \
  CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO OTHER_CODE_SIGN_FLAGS=--timestamp
```

기본 로컬 빌드(ad-hoc 서명)로 도그푸딩할 때는 **리빌드마다 cdhash가 바뀌어 기존 TCC 부여가 무효화**됩니다 — 시스템 설정의 체크박스가 켜져 보여도 낡은 항목이라 `AXIsProcessTrusted()`는 false(메뉴바 글리프 `square.dashed`)일 수 있습니다.

해소 절차:

```bash
# 낡은 TCC 항목 리셋 후, 앱 실행 → 시스템 설정에서 현재 빌드에 재부여
tccutil reset Accessibility dev.pilyang.VimAction
```

재부여되면 앱 내 1초 폴링이 재시작 없이 감지해 탭을 설치합니다.

## README 데모 미디어 재생성

`docs/assets/`의 미디어(demo.gif · how-it-works.gif · menubar-*.png · icon.png)는 손으로 다시 만들지 않고, 메인 체크아웃의 `assets/readme/`에 있는 소스 녹화·스크린샷에서 Swift 스크립트(`render-demo-gif.swift`·`render-howitworks-gif.swift`)로 재생성합니다. 렌더는 AVFoundation·CoreGraphics·ImageIO만 쓰며 ffmpeg 등 외부 도구에 의존하지 않습니다.

- `assets/readme/`는 **git 비추적**이라 백업은 사용자 몫입니다.
- `menubar-secure-input.png`는 실제 캡처가 아니라 앱이 쓰는 `lock.square` SF Symbol을 캡처 배경 위에 렌더한 것입니다.
- `icon.png`는 설치된 `/Applications/VimAction.app`의 시스템 렌더링 아이콘을 `NSWorkspace.shared.icon(forFile:)`로 추출한 것입니다 — 앱 아이콘이 바뀌면 같은 방법으로 다시 추출합니다.
