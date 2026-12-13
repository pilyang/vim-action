//
//  CommandKeyMapper.swift
//  VimAction
//

import Carbon.HIToolbox
import CoreGraphics
import VimEngine

/// 붙여넣기 단위 — Vim 레지스터의 charwise/linewise에 해당한다.
///
/// v1은 레지스터가 없고 시스템 클립보드가 무명 레지스터다. 우리가 방금 게시한 편집이라면
/// wise를 우리가 알고 있고(`PasteWiseResolver`), **외부에서 복사된 내용만** 아래 끝 개행
/// 휴리스틱으로 추론한다 (`20260806_paste-wise-resolution.md`).
nonisolated enum PasteWise: Equatable, Sendable {
    case charwise
    case linewise

    /// 클립보드 텍스트 → wise. 붙여넣을 텍스트가 없으면 `nil`이다.
    ///
    /// `NSPasteboard` 읽기와 분리된 순수 함수인 것이 요점이다 — 판정은 여기서 테이블로
    /// 검증하고, 패스트보드 접근은 `Clipboard`가 어댑터 쪽에서 담당한다.
    ///
    /// `isNewline`은 `\n` 외에 `\r`·`\u{2028}` 등도 잡는다 — 의도한 것이다. 어느 줄
    /// 종결자로 끝나든 "줄 단위로 복사된 것"이라는 신호는 같다.
    init?(clipboardText text: String?) {
        guard let text, !text.isEmpty else { return nil }
        self = text.last?.isNewline == true ? .linewise : .charwise
    }
}

/// 네이티브 명령 위임 계열의 액션 → 합성 키스트로크 시퀀스.
/// `MotionKeyMapper`·`EditKeyMapper`·`VisualKeyMapper`와 같은 순수 함수다.
///
/// 이 매퍼가 맡는 다섯 액션(`o`/`O`, `p`/`P`, `u`, `Ctrl-r`, 스크롤)의 공통점은
/// **앱의 네이티브 명령·키에 그대로 위임한다**는 것이다 — 모션의 캐럿 이동이나 편집의
/// "선택 후 오퍼레이터"와 달리 우리가 의미를 조립하지 않는다. 그래서 위치를 잡는 접두만
/// 모션 매핑을 재사용하고, 끝은 항상 명령 키 한 종류다.
///
/// 반환 `nil`은 **미지원**(스킵+로그)이다. 네 매퍼 공통으로 "지원 ⟹ 빈 시퀀스 아님"이
/// 불변식이라, 게시할 것이 없는 경우는 `nil`로만 표현한다.
nonisolated enum CommandKeyMapper {
    /// `.openLine` / `.undo` / `.redo` / `.scroll`. 붙여넣기는 클립보드 판정이 필요해
    /// `pasteStrokeGroups(before:count:wise:family:profile:)`로 갈라져 있다.
    ///
    /// 프로파일의 모션 재정의·disable은 위치 접두(`move`)를 통해 여기에도 전파된다 —
    /// disable된 모션을 접두로 쓰는 액션은 통째로 `nil`(정직한 스킵)이 된다.
    ///
    /// `viewportLines`는 스크롤만 소비하는 정확화 입력이다 (`EditKeyMapper.keyStrokes(text:)`와
    /// 같은 자리) — `nil`이면 현행 폴백 사다리(프로파일 → 코드 상수) 그대로라 바이트 동일이
    /// 보장되고, 정확화가 `nil`을 새로 만들지 않으므로 어댑터의 프로브도 둘 그대로다.
    static func keyStrokes(
        for action: VimAction, family: ElementFamily, profile: ResolvedProfile = .empty,
        viewportLines: Int? = nil
    ) -> [KeyStroke]? {
        switch action {
        case .openLine(let above):
            // 계열 게이트(`.textField` = `Return`이 submit)는 위임분 안에 있다 — 하이브리드가
            // 접두만 갈아끼우고 같은 게이트를 지나야 한다.
            guard let delegated = openLineDelegatedStrokes(
                above: above, family: family, profile: profile)
            else { return nil }
            // 접두는 줄 시작/끝 모션이고, 개행과 `O`의 복귀는 위임분이 낸다 — 하이브리드는
            // 접두만 AX 캐럿 쓰기로 갈아끼운다.
            guard let prefix = move(above ? .lineStart : .lineEnd, profile) else { return nil }
            return prefix + delegated

        case .undo:
            return profile.undoStrokes ?? [undoKey]

        case .redo:
            return profile.redoStrokes ?? [redoKey]

        case .scroll(let extent, let forward):
            // macOS에는 **캐럿을 한 뷰포트만큼 옮기는 키 프리미티브가 없다**. PageUp/PageDown은
            // 뷰만 옮기고 캐럿을 두고 가며, Vim 레이어는 모든 키가 모션이라 다음 키 한 번에
            // 스크롤이 통째로 되돌아온다(실측). Vim의 `Ctrl-d`/`Ctrl-f`는 본래 **커서 이동**이므로
            // 화살표 반복으로 근사하고, 줄 수는 읽은 뷰포트가 정확화한다
            // (`20260730_scroll-arrow-repetition.md`).
            guard let line = move(forward ? .lineDown : .lineUp, profile) else { return nil }
            return repeated(line, lineCount(for: extent, profile, viewportLines))

        default:
            // `VimAction`에 exhaustive switch를 걸지 않는 것이 계약이다.
            return nil
        }
    }

    /// `p`/`P` — 위치 접두는 **1회만**, `Cmd-V`만 count만큼 반복한다. 붙여넣기 후 캐럿이
    /// 삽입된 텍스트 끝에 남으므로 연타가 그대로 이어붙는다.
    ///
    /// 다른 매퍼와 달리 **원자 그룹으로 갈라서** 낸다. `.paste`는 액션 **1개** 안에서 카운트가
    /// 곱해지는 유일한 액션이라(`1000p` = `Cmd-V` 1,000타) 통짜로 내면 실행 중단 래치가
    /// 파고들 틈이 없다. 가를 수 없는 것은 `접두 + 첫 Cmd-V` 하나뿐이다 — 접두만 게시되고
    /// 끊기면 "붙여넣기 없이 캐럿만 움직이는" 조용한 오동작이 된다. 그 뒤의 `Cmd-V`는 각각
    /// 독립이라 어디서 끊겨도 "덜 붙여넣음"으로 끝난다.
    ///
    /// 매핑 자체는 그대로다 — 평탄화하면 이전과 같은 시퀀스다.
    /// 이 붙여넣기가 캐럿 주변 읽기를 묻는가 — 어댑터가 읽을지 정하는 술어다
    /// (`EditKeyMapper.consultsFocusedText`와 같은 자리). charwise `p`만 줄 끝 증명을
    /// 위해 묻고, `P`·linewise는 읽기 없이도 접두가 정확하므로 AX 왕복이 0건 유지된다.
    static func pasteConsultsFocusedText(before: Bool, wise: PasteWise) -> Bool {
        !before && wise == .charwise
    }

    static func pasteStrokeGroups(
        before: Bool, count: Int, wise: PasteWise, family: ElementFamily,
        profile: ResolvedProfile = .empty, text: FocusedText? = nil
    ) -> [[KeyStroke]]? {
        guard
            let prefix = prefix(before: before, wise: wise, profile: profile, text: text),
            let groups = pasteDelegatedGroups(
                count: count, appendsLine: false, family: family, profile: profile)
        else { return nil }
        // 접두는 첫 그룹의 맨 앞에 붙는다 — 원자 그룹 ③(`접두 + 첫 Cmd-V`).
        return [prefix + groups[0]] + groups.dropFirst()
    }

    /// `p`/`P`의 **위치 접두를 뺀 위임분** — `Cmd-V`를 count만큼 낸 그룹들이다. 하이브리드(AX
    /// 캐럿 접두)와 keyboard 경로가 같은 함수를 쓰는 것이 `openLineDelegatedStrokes`와 같은
    /// 계약이다(`paste` 재정의·`new_line` 재정의가 두 경로에서 갈리지 않는다).
    ///
    /// `appendsLine`은 **마지막 줄(뒤 개행 없음)의 linewise `p`** 다 — 문서 끝 캐럿만으로는
    /// 구분 개행을 만들 수 없어 첫 그룹이 `[Return, Cmd-V]`(원자 그룹)가 된다. TextEdit 실측
    /// (문서 `alpha\nbravo`, 클립보드 `PASTE\n`): 다음 줄 시작 캐럿 + `Cmd-V`는 정확하고,
    /// 문서 끝 캐럿 + `Cmd-V`는 `alpha\nbravoPASTE\n`으로 병합 훼손이며, 문서 끝 캐럿 +
    /// `Return` + `Cmd-V`는 위치가 정확하고 끝 개행 1개가 남는다(수용). 개행이 `newLine(profile)`을
    /// 타는 것은 `o`/`O`와 같은 이유다 — 줄을 만드는 키는 앱마다 다르다.
    ///
    /// **`appendsLine`은 `.textField`·`open_line` disable에서 `nil`이다** — 단일행 필드는 항상
    /// "종결자 없는 마지막 줄"이라 linewise `p`가 상시 이 경로로 떨어지는데, 거기서 `Return`은
    /// 대개 submit이다(`.openLine` 게이트와 같은 축·같은 근거). 호출측이 위임으로 낙하하면
    /// 현행 동작(`P` 퇴행)이라 새 위험이 없다.
    ///
    /// count는 `Cmd-V` 연타라 undo도 count 단위다. 패스트보드에 count배 텍스트를 써서 한 번에
    /// 붙이는 폴딩은 기각했다 — 사용자 클립보드를 훼손하고 앱의 비동기 읽기와 경합한다.
    static func pasteDelegatedGroups(
        count: Int, appendsLine: Bool, family: ElementFamily, profile: ResolvedProfile = .empty
    ) -> [[KeyStroke]]? {
        // 엔진은 count 1 이상만 낸다(0은 `0` 모션 규칙이 선점한다). 그래도 가드가 있는 이유는
        // 접두만 남은 시퀀스가 "붙여넣기 없이 캐럿만 움직인다"는 조용한 오동작이기 때문이다.
        guard count >= 1 else { return nil }
        let paste = profile.pasteStrokes ?? [pasteKey]
        guard appendsLine else { return [paste] + Array(repeating: paste, count: count - 1) }
        // 개행 합성은 `o`/`O`와 **같은 두 게이트**를 지난다 — 단일행 필드(`Return` = submit)와
        // `open_line` disable. 어느 쪽이든 호출측이 위임으로 낙하해 현행 `P` 퇴행이 된다.
        guard family != .textField, let newLine = newLine(profile) else { return nil }
        return [newLine + paste] + Array(repeating: paste, count: count - 1)
    }

    /// 붙여넣기 지점으로 캐럿을 옮기는 접두. `P`(before)는 Vim에서 캐럿 위치가 곧 삽입점이라
    /// charwise에서 접두가 없다. `nil`은 접두 모션이 프로파일에서 disable된 경우다 —
    /// 접두 없이 `Cmd-V`만 내면 위치가 틀린 채 붙으므로 붙여넣기 전체를 접는다.
    private static func prefix(
        before: Bool, wise: PasteWise, profile: ResolvedProfile, text: FocusedText?
    ) -> [KeyStroke]? {
        switch (wise, before) {
        case (.charwise, true):
            return []

        case (.charwise, false):
            // **줄 끝이 증명되면 접두가 없다** — Vim 커서는 줄 끝을 넘지 못하므로(마지막 글자
            // 위) "커서 뒤"가 곧 지금 캐럿 자리다. `→`를 내면 다음 줄 시작으로 포화해 붙여넣기가
            // 줄을 넘는다 (도그푸딩 실측 — 줄 끝 `xp`가 글자를 다음 줄로 보냈다). 편집 정확화와
            // 같은 줄 끝 Vim 커서 모델이고, 빈 줄·문서 끝도 같은 판정에 덮인다. 살아 있는 선택은
            // 출발점을 증명할 수 없어 제외한다 (정확화 표의 공통 발동 조건).
            if let text, text.selection.length == 0, text.isAtLineEnd { return [] }
            // 캐럿은 문자 **사이**이고 Vim의 커서는 문자 **위**라, "커서 문자 뒤"는 한 칸 오른쪽이다.
            return move(.charRight, profile)

        case (.linewise, true):
            return move(.lineStart, profile)

        case (.linewise, false):
            // 다음 줄 시작으로. 꼬리 `Cmd-←`는 멱등 보정자다 — 내부 줄에서는 이미 줄 시작이라
            // no-op이고, **마지막 줄에서는 `→`가 포화**하므로 그것이 없으면 `Cmd-V`가 마지막
            // 줄에 내용을 이어붙이고 개행을 남긴다(기존 텍스트 훼손). 보정자가 있으면 최악이
            // "`p`가 `P`로 퇴행"(한 줄 위, 구조는 온전)이다.
            // 기각: `Cmd-→, Return` + `Cmd-V`는 클립보드가 이미 개행으로 끝나 모든 linewise
            // 붙여넣기가 빈 줄을 남기고 `Return`의 submit 위험이 `p`로 번진다. `↓, Cmd-←`는
            // 마지막 줄에서 `↓`의 동작이 엔진마다 더 크게 갈린다.
            guard let lineEnd = move(.lineEnd, profile),
                let charRight = move(.charRight, profile),
                let lineStart = move(.lineStart, profile)
            else { return nil }
            return lineEnd + charRight + lineStart
        }
    }

    /// `o`/`O`의 **위치 접두를 뺀 위임분** — 개행과, `O`의 "새로 생긴 빈 줄로 복귀"다.
    /// 하이브리드(AX 캐럿 접두)와 keyboard 경로가 **같은 함수**를 쓰는 것이 계약이다
    /// (`EditKeyMapper.operatorStrokes`와 같은 자리): `.textField` 게이트와 `new_line` 재정의가
    /// 두 경로에서 갈리면 한쪽만 조용히 submit을 낸다.
    ///
    /// `O`가 `↑, Cmd-→, Return`이 아니라 "줄 시작에서 개행 → `↑`"인 이유는 **첫 줄**이다 —
    /// 거기서는 선행 `↑`가 no-op이라 조용히 `o`로 퇴행한다(`O`를 가장 많이 쓰는 자리에서
    /// 틀린다). 이 순서는 첫 줄에서도 맞는다.
    ///
    /// 수용: autoindent가 없어 0열에서 시작하고, 소프트 랩 문단에서 `O`는 빈 줄을 만들지
    /// 못한다(`Cmd-←`가 시각 행 시작이라 `Return`이 문단을 쪼갠다). `Ctrl-O`
    /// (`insertNewlineIgnoringFieldEditor:`)는 웹/Electron이 바인딩 사전을 보지 않아 커버리지가
    /// 반쪽이라 이연했다 — 캐럿 위치를 실측한 뒤 재검토한다.
    ///
    /// `nil`은 셋이다 — `.textField` 게이트, `open_line` disable(`newLine`), `O`의 복귀 모션
    /// disable. 전부 호출측이 위임 경로로 낙하시키면 기존 분류가 `.unsupported`/
    /// `.disabledByProfile`로 정직하게 집계한다.
    static func openLineDelegatedStrokes(
        above: Bool, family: ElementFamily, profile: ResolvedProfile = .empty
    ) -> [KeyStroke]? {
        // **여기가 계열이 실제로 시퀀스를 가르는 유일한 자리다.** 단일행 필드에서 `Return`은
        // 줄을 만드는 대신 대개 **submit**이라(폼 전송·주소창 이동) 되돌릴 수 없다.
        // 엔진은 이미 Insert로 전이한 뒤라 "줄 없이 Insert"라는 불일치가 남지만, 그 실패
        // 모드는 Esc 한 번으로 끝나 무해하다.
        guard family != .textField, let newLine = newLine(profile) else { return nil }
        guard above else { return newLine }
        guard let lineUp = move(.lineUp, profile) else { return nil }
        return newLine + lineUp
    }

    /// 줄을 만드는 키 — 앱마다 다르다. Slack처럼 `Return`이 전송인 앱은 `Shift-Return`이
    /// 줄바꿈이므로 프로파일이 이 키만 갈아끼운다(위치 접두는 그대로 모션을 탄다).
    ///
    /// **`nil`은 사용자가 `open_line`을 disable한 경우다.** 기본 `Return`으로 fail-open 하면
    /// 안 된다 — `Return`이 전송인 앱에서 disable을 택한 사용자에게 개행 합성이 메시지를
    /// 보낸다. `o`/`O`는 어댑터의 `actions:` 게이트가 앞서지만 마지막 줄 linewise `p`의 개행
    /// 합성은 `.paste` 액션이라 그 게이트를 지나지 않으므로, 방어선이 여기 있어야 한다.
    /// 어댑터 게이트에 `.paste`용 특례를 두면 액션↔`ConfigAction` 대응이 1:1이 아니게 된다.
    private static func newLine(_ profile: ResolvedProfile) -> [KeyStroke]? {
        guard !profile.newLineDisabled else { return nil }
        return profile.newLineStrokes ?? [returnKey]
    }

    /// 뷰포트를 읽지 못했을 때 스크롤 1회가 옮길 줄 수 — 폴백 사다리의 마지막 칸이다.
    /// 읽기 실패 앱(Slack·VS Code — 포커스 요소 미노출)에서는 이 근사가 상시 경로다.
    private static let halfPageLines = 15
    private static let fullPageLines = 30

    /// AX 유래 줄 수의 상한. 파서의 `scrollLineRange`(1...200) 상한과 정렬한다 — 어느 출처든
    /// 스크롤 줄 수는 1...200이라는 이야기가 하나가 된다. 하한 `max(1, …)`은 안전 필수다:
    /// 뷰포트 1~2줄에서 `full = n − 2`가 0·음수가 되는데 `Array(repeating:count:)`는 음수에서
    /// 트랩하고, 0은 "지원 ⟹ 빈 시퀀스 아님" 불변식을 깬다.
    /// 상한은 실뷰포트 제한이 아니라 오보·폭주 차단이다 — 실측 최대(TextEdit 세로 풀스크린
    /// 118~120줄)에 맞춘 120은 4K 세로(~150줄)에서 덜 스크롤해 기각했다.
    private static let viewportLineClamp = 200

    /// 이 스크롤이 뷰포트 읽기를 묻는가 — 어댑터가 읽을지 정하는 술어다
    /// (`pasteConsultsFocusedText`와 같은 자리). **그 extent의 프로파일 명시값이 있으면 묻지
    /// 않는다** — 우선순위상 AX 값이 어차피 쓰이지 않으므로 왕복 자체를 생략한다(번들 Notion
    /// 프로파일처럼 명시값이 곧 오보 앱의 방어선인 경우 헛 읽기도 함께 사라진다).
    static func scrollConsultsViewport(
        extent: VimAction.ScrollExtent, profile: ResolvedProfile
    ) -> Bool {
        (extent == .halfPage ? profile.halfPageLines : profile.fullPageLines) == nil
    }

    /// 우선순위 사다리: **프로파일 명시값 > AX 정확값 > 코드 상수 15/30.** 사용자가 적은 값은
    /// 언제나 이기고, AX는 코드 상수만 대체한다 — 그래서 읽기 실패(`nil`)의 폴백이 현행과
    /// 바이트 동일이다. 산식은 Vim 그대로다: half = 뷰포트 절반, full = 뷰포트 − 2(`Ctrl-f`의
    /// 문맥 2줄 겹침).
    ///
    /// AX > 프로파일은 기각했다 — AX가 visible을 오보하는 앱(Notion 실측)에서 사용자가 고칠
    /// 수단이 사라진다. 번들 Notion 프로파일의 12/24가 그 실사례다.
    private static func lineCount(
        for extent: VimAction.ScrollExtent, _ profile: ResolvedProfile, _ viewportLines: Int?
    ) -> Int {
        extent == .halfPage
            ? profile.halfPageLines ?? viewportLines.map { clamped($0 / 2) } ?? halfPageLines
            : profile.fullPageLines ?? viewportLines.map { clamped($0 - 2) } ?? fullPageLines
    }

    private static func clamped(_ lines: Int) -> Int {
        min(max(1, lines), viewportLineClamp)
    }

    /// 모션 스트로크 그대로 — 위치를 잡는 접두에 쓴다. `EditKeyMapper`와 같은 재사용이라
    /// 모션 매핑이 개선되거나 프로파일이 재정의하면 이 시퀀스들이 함께 따라온다.
    private static func move(_ motion: Motion, _ profile: ResolvedProfile) -> [KeyStroke]? {
        MotionKeyMapper.keyStrokes(for: motion, profile: profile)
    }

    private static func repeated(_ strokes: [KeyStroke], _ count: Int) -> [KeyStroke] {
        Array(repeating: strokes, count: count).flatMap { $0 }
    }

    /// `Return`은 화살표처럼 레이아웃 무관 고정 키코드다.
    private static let returnKey = KeyStroke(kVK_Return)

    /// 명령 단축키는 ANSI 키코드를 **논리 키코드**로 낸다. 비-QWERTY에서는 어댑터가 게시 직전
    /// 실제 키코드로 치환한다 — 그대로 나가면 AZERTY에서 이 `Cmd-Z` 자리는 `w`라 `u`가
    /// `Cmd-W`(창 닫기)로 나간다 (`20260806_non-qwerty-command-key-handling.md`).
    private static let pasteKey = KeyStroke(kVK_ANSI_V, [.maskCommand])
    private static let undoKey = KeyStroke(kVK_ANSI_Z, [.maskCommand])
    private static let redoKey = KeyStroke(kVK_ANSI_Z, [.maskShift, .maskCommand])
}
