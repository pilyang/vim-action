//
//  KeyTranslator.swift
//  VimAction
//

import Carbon.HIToolbox
import CoreGraphics
import Foundation
import os
import VimEngine

/// `CGEvent`를 엔진 입력 계약인 `Key`로 정규화하는 번역기.
///
/// 계약: 번역 불가(`nil`)면 호출측은 이벤트를 무조건 통과시킨다.
/// keyDown만 번역 가능하며, 그 외 타입은 번역 불가로 정의한다 —
/// 임의의 `CGEvent`에 대해 답이 정의된 total function이다.
/// TIS API가 메인 스레드를 요구하므로 `@MainActor`에 고정한다 —
/// 탭 콜백은 메인 런루프에서 돌므로 런타임 제약 변화는 없다.
///
/// 문자 키는 현재 입력 소스가 아니라 ASCII-capable 레이아웃으로 번역한다 — 한글 입력 소스에서
/// `keyboardGetUnicodeString`을 쓰면 `w`가 `ㅈ`이 되어 Normal 키가 전부 죽는다. keycode→문자
/// 고정표는 Dvorak 사용자를 깨뜨려 기각했다. ASCII-capable 번역은 대체 ASCII 레이아웃을
/// 존중하고 테스트를 로컬 입력 소스와 무관하게 만든다.
@MainActor
enum KeyTranslator {
    static func translate(_ event: CGEvent) -> Key? {
        registerLayoutChangeObserverIfNeeded()

        // keyDown 외 타입은 keycode 필드 오독(비키보드 이벤트는 0 → "a") 여지가 있다.
        guard event.type == .keyDown else { return nil }

        let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
        let modifiers = modifiers(from: event.flags)

        if let special = specialBase(for: keyCode) {
            return Key(special, modifiers)
        }

        // 탭에는 다른 프로세스가 합성한 이벤트도 흘러들어온다 — keycode 필드가
        // UInt16 범위를 벗어나면 크래시 대신 번역 불가(통과)로 처리한다.
        guard let virtualKey = UInt16(exactly: keyCode) else { return nil }
        guard let character = character(
            for: virtualKey,
            shifted: event.flags.contains(.maskShift)
        ) else {
            return nil
        }
        return Key(.char(character), modifiers)
    }

    /// 문자로 표현되지 않는 특수키는 keycode로 먼저 판별한다.
    private static func specialBase(for keyCode: Int64) -> Key.Base? {
        switch Int(keyCode) {
        case kVK_Escape: return .escape
        case kVK_Return: return .enter
        case kVK_Tab: return .tab
        case kVK_Space: return .space
        default: return nil
        }
    }

    /// shift/capsLock/fn은 무시한다 — shift는 문자에 흡수되는 정규화 규칙 참고.
    private static func modifiers(from flags: CGEventFlags) -> Set<Key.Modifier> {
        var result: Set<Key.Modifier> = []
        if flags.contains(.maskControl) { result.insert(.control) }
        if flags.contains(.maskAlternate) { result.insert(.option) }
        if flags.contains(.maskCommand) { result.insert(.command) }
        return result
    }

    /// 현재 ASCII-capable 레이아웃 데이터의 캐시. 키 입력마다 TIS 조회를 반복하지 않기 위한
    /// 것으로, 입력 소스 변경 노티피케이션이 무효화한다(클리어 → 다음 키에서 재조회).
    /// 조회 실패는 캐시하지 않는다 — 다음 키에서 재시도한다. 읽기는 테스트 검증용으로 연다.
    private(set) static var cachedLayoutData: Data?

    /// 입력 소스 변경 노티피케이션의 무효화 경로 — 옵저버 콜백과 테스트가 함께 쓴다.
    static func invalidateLayoutCache() {
        cachedLayoutData = nil
    }

    /// 레이아웃 캐시 무효화 옵저버를 최초 translate 시 1회 등록한다 (`@MainActor`라 경합 없음).
    /// 앱 수명 동안 유지되므로 해제하지 않는다.
    ///
    /// selector 기반 등록 + `.deliverImmediately`가 필수다: block 기반 API는
    /// suspensionBehavior를 지정할 수 없고, 기본(coalesce) 동작은 앱이 비활성인 동안
    /// 배달을 유예한다 — LSUIElement 메뉴바 앱은 사실상 항상 비활성이라 노티가 오지 않아
    /// 캐시가 조용히 낡는다. 선택 소스 변경 외에 enabled 소스 목록 변경도 관찰한다 —
    /// 캐시 대상(ASCII-capable 레이아웃)은 선택 소스가 그대로여도 목록 변경으로 바뀔 수 있다.
    private static var observerRegistered = false
    private static func registerLayoutChangeObserverIfNeeded() {
        guard !observerRegistered else { return }
        observerRegistered = true
        let names = [
            kTISNotifySelectedKeyboardInputSourceChanged as String,
            kTISNotifyEnabledKeyboardInputSourcesChanged as String,
        ]
        for name in names {
            DistributedNotificationCenter.default().addObserver(
                LayoutCacheInvalidator.shared,
                selector: #selector(LayoutCacheInvalidator.inputSourcesChanged(_:)),
                name: Notification.Name(name),
                object: nil,
                suspensionBehavior: .deliverImmediately
            )
        }
    }

    /// 현재 ASCII-capable 레이아웃 데이터 — 캐시 우선, 없으면 TIS 조회 후 적재.
    private static func currentLayoutData() -> Data? {
        if let cached = cachedLayoutData { return cached }
        guard
            let inputSource = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?
                .takeRetainedValue(),
            let layoutDataRef = TISGetInputSourceProperty(
                inputSource, kTISPropertyUnicodeKeyLayoutData
            )
        else {
            logSetupFailureOnce("ASCII-capable 키보드 레이아웃 데이터 획득 실패 — 문자 키 번역 불가")
            return nil
        }
        let data = Unmanaged<CFData>.fromOpaque(layoutDataRef).takeUnretainedValue() as Data
        cachedLayoutData = data
        refreshQwertyCommandKeys()
        return data
    }

    /// 합성 명령 키(`Cmd-Z/X/C/V`)의 물리 위치가 QWERTY와 일치하는가 — **출력 쪽** 치환
    /// 생략의 판별값이다. 입력 번역의 ASCII-capable 방어는 출력을 덮지 못한다: 매퍼는 ANSI
    /// 키코드를 논리 키코드로 내고 대상 앱이 활성 레이아웃으로 재해석하므로, 치환 없이는
    /// AZERTY에서 `u`의 `Cmd-Z`가 `Cmd-W`(창 닫기)가 된다
    /// (`20260730_cmd-z-ansi-layout-escalation.md`). true면 어댑터가 치환을 생략한다 —
    /// 현행 바이트 동일이 증명이고, 비-QWERTY에서만 `commandKeyCodes` 치환이 활성이다.
    ///
    /// 게시 큐의 어댑터가 읽으므로 잠금 상자다. 초기값 true인 이유: 값은 translate 경로(메인)가
    /// 레이아웃 캐시를 채울 때마다 갱신되고, 액션은 항상 translate를 거친 키에서만 나오므로
    /// 어댑터가 읽는 시점에는 그 키 기준 최신이다.
    private nonisolated static let qwertyCommandKeysBox = OSAllocatedUnfairLock(initialState: true)
    nonisolated static var hasQwertyCommandKeys: Bool { qwertyCommandKeysBox.withLock { $0 } }

    /// 판별은 레이아웃 ID 화이트리스트가 아니라 **행동 검사**다 — 우리가 합성하는 키코드가
    /// 현재 레이아웃에서 기대 문자를 내는지 직접 번역해 본다. QWERTY 변형(ABC·British·
    /// Canadian 등)을 목록으로 다 세는 것은 불가능하고, 위험의 실체가 "그 위치에 다른
    /// 문자가 있다"이므로 검사도 그것이어야 한다.
    private static var isRefreshingQwertyCommandKeys = false
    private static func refreshQwertyCommandKeys() {
        // 재진입 가드 — 검사 중 UCKeyTranslate 실패가 캐시를 비우면 다음 pair의
        // `character`가 `currentLayoutData` 재조회를 타고 이 함수로 되돌아온다.
        guard !isRefreshingQwertyCommandKeys else { return }
        isRefreshingQwertyCommandKeys = true
        defer { isRefreshingQwertyCommandKeys = false }
        let expected: [(UInt16, Character)] = [
            (UInt16(kVK_ANSI_Z), "z"), (UInt16(kVK_ANSI_X), "x"),
            (UInt16(kVK_ANSI_C), "c"), (UInt16(kVK_ANSI_V), "v"),
        ]
        let matches = expected.allSatisfy { character(for: $0.0, shifted: false) == $0.1 }
        qwertyCommandKeysBox.withLock { $0 = matches }
        // 역조회는 같은 트리거에서 함께 갱신한다 — 판별과 표의 생명주기가 같아야 어긋날
        // 창이 없다. 위 행동 검사가 캐시를 비웠다면(번역 실패) 표도 비운다 — 빈 표는
        // 어댑터 게이트에서 전부 보류라 보수 방향이다.
        let codes = cachedLayoutData.map(commandKeyCodes(in:)) ?? [:]
        commandKeyCodesBox.withLock { $0 = codes }
    }

    /// 현재 레이아웃에서 합성 명령 키 문자(`z/x/c/v`)를 내는 키코드의 역조회 표 —
    /// 비-QWERTY에서 어댑터가 게시 직전 논리 ANSI 키코드(6/7/8/9)를 치환하는 입력이다.
    /// 잠금 상자·갱신 시점·초기값의 논리는 전부 `hasQwertyCommandKeys`와 같다
    /// (`20260806_non-qwerty-command-key-reverse-lookup.md`).
    private nonisolated static let commandKeyCodesBox = OSAllocatedUnfairLock<
        [Character: CGKeyCode]
    >(initialState: [
        "z": CGKeyCode(kVK_ANSI_Z), "x": CGKeyCode(kVK_ANSI_X),
        "c": CGKeyCode(kVK_ANSI_C), "v": CGKeyCode(kVK_ANSI_V),
    ])
    nonisolated static var commandKeyCodes: [Character: CGKeyCode] {
        commandKeyCodesBox.withLock { $0 }
    }

    /// 레이아웃 데이터에서 `z/x/c/v`를 내는 키코드를 찾는다 — 키코드 0~50(ANSI 문자 구역)
    /// 단일 패스, 문자당 첫 키코드, 4개를 다 찾으면 조기 종료(QWERTY는 키코드 9에서 끝난다).
    /// 못 찾은 문자는 항목이 없다 — 어댑터는 그 문자가 필요한 액션만 보류한다.
    /// shifted는 보지 않는다 — redo(`Shift-Cmd-Z`)는 z 키코드에 Shift 플래그를 얹으면 된다.
    ///
    /// `layoutData`를 받는 이유는 테스트 seam이다 — 실 레이아웃 데이터(TIS 목록에서 전환
    /// 없이 획득한 French·Dvorak)로 역조회를 단언한다.
    static func commandKeyCodes(in layoutData: Data) -> [Character: CGKeyCode] {
        let wanted: Set<Character> = ["z", "x", "c", "v"]
        var codes: [Character: CGKeyCode] = [:]
        for keyCode: UInt16 in 0...50 {
            guard
                let character = try? character(for: keyCode, shifted: false, layoutData: layoutData),
                wanted.contains(character), codes[character] == nil
            else { continue }
            codes[character] = CGKeyCode(keyCode)
            if codes.count == wanted.count { break }
        }
        return codes
    }

    /// 현재 ASCII-capable 레이아웃으로 keycode → 문자 번역.
    private static func character(for keyCode: UInt16, shifted: Bool) -> Character? {
        guard let layoutData = currentLayoutData() else { return nil }
        do {
            return try character(for: keyCode, shifted: shifted, layoutData: layoutData)
        } catch let error as TranslationFailure {
            // API 실패는 셋업 문제 — 캐시된 데이터가 원인일 수 있다. 유지하면 영구
            // 무번역이 되므로 버려서 다음 키가 새로 조회하게 한다 (캐시 도입 전의
            // 키마다 재조회 자가 치유 복원).
            cachedLayoutData = nil
            logSetupFailureOnce("UCKeyTranslate 실패 status=\(error.status)")
            return nil
        } catch {
            return nil  // 도달 불가 — 던지는 에러는 TranslationFailure뿐이다.
        }
    }

    /// UCKeyTranslate의 API 수준 실패 — 정상적인 번역 불가(`nil`)와 구분해 던진다.
    /// 라이브 경로만 캐시 폐기 자가 치유를 해야 해서다 (주입 데이터는 캐시와 무관).
    private struct TranslationFailure: Error {
        let status: OSStatus
    }

    /// 주어진 레이아웃 데이터로 keycode → 문자 번역 — 라이브 경로와 역조회·테스트가
    /// 같은 번역 본체를 쓴다.
    ///
    /// base 문자 유도에는 shift만 반영한다 — ctrl/opt/cmd/capsLock를 섞으면
    /// `Ctrl-d` 같은 조합에서 제어 문자가 나와 base를 잃기 때문이다.
    private static func character(
        for keyCode: UInt16, shifted: Bool, layoutData: Data
    ) throws -> Character? {
        let modifierKeyState: UInt32 = shifted ? UInt32((shiftKey >> 8) & 0xFF) : 0
        var deadKeyState: UInt32 = 0
        var chars = [UniChar](repeating: 0, count: 4)
        var length = 0

        let status = layoutData.withUnsafeBytes { buffer -> OSStatus in
            guard let layout = buffer.bindMemory(to: UCKeyboardLayout.self).baseAddress else {
                return OSStatus(paramErr)
            }
            return UCKeyTranslate(
                layout,
                keyCode,
                UInt16(kUCKeyActionDown),
                modifierKeyState,
                UInt32(LMGetKbdType()),
                0,  // dead key 상태를 실제로 추적한다 (NoDeadKeys 아님)
                &deadKeyState,
                chars.count,
                &length,
                &chars
            )
        }

        // API 실패는 셋업 문제(호출측에서 1회 기록), dead key 진행·빈 출력은 정상적인 번역 불가.
        guard status == noErr else { throw TranslationFailure(status: status) }
        guard deadKeyState == 0, length > 0 else { return nil }

        let string = String(utf16CodeUnits: chars, count: Int(length))
        guard string.count == 1, let character = string.first else { return nil }
        guard isPrintable(character) else { return nil }
        return character
    }

    /// 셋업 실패(레이아웃 데이터 없음, UCKeyTranslate 에러)는 모든 문자 키를 조용히
    /// 통과시키는 실패 모드라 진단이 필요하지만, 키 입력마다 반복되므로 최초 1회만
    /// 기록한다 — 이후 비용은 boolean 체크뿐이다.
    private static var didLogSetupFailure = false
    private static func logSetupFailureOnce(_ message: String) {
        guard !didLogSetupFailure else { return }
        didLogSetupFailure = true
        Logger.eventTap.fault("\(message, privacy: .public)")
    }

    /// 제어 문자·비출력 문자(화살표/펑션 키가 만드는 PUA 포함)는 거부한다.
    private static func isPrintable(_ character: Character) -> Bool {
        for scalar in character.unicodeScalars {
            let value = scalar.value
            if value < 0x20 || value == 0x7F { return false }
            if (0xF700...0xF8FF).contains(value) { return false }
        }
        return true
    }
}

/// 분산 노티 옵저버 셔틀 — suspensionBehavior를 받는 API가 selector 기반뿐이라
/// NSObject가 필요하다 (`KeyTranslator`는 enum). 등록 이유는 등록 지점 주석 참고.
private final class LayoutCacheInvalidator: NSObject {
    static let shared = LayoutCacheInvalidator()

    /// 배달 스레드는 문서상 보장이 없다 — 가정 대신 메인 액터로 홉해 무효화한다.
    /// 홉의 지연은 무해하다: 그 사이 키는 이전 캐시로 번역되고, 이는 노티 기반
    /// 무효화에 원래 내재한 창이다.
    @objc nonisolated func inputSourcesChanged(_: Notification) {
        Task { @MainActor in
            KeyTranslator.invalidateLayoutCache()
        }
    }
}
