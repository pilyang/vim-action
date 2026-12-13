//
//  EventTapController.swift
//  VimAction
//

import AppKit
import ApplicationServices
import Carbon.HIToolbox  // IsSecureEventInputEnabled() 제공 — 제거 시 빌드 실패 (곧 kVK_* 키코드도 사용).
import Observation
import os
import VimEngine

/// 유일한 메인 CGEventTap의 소유자. keyDown을 `KeyTranslator`→`VimEngine`으로 흘려
/// 엔진 결정(통과/삼킴/대체)을 이벤트에 적용하고, `ActionExecutor`가 마킹한 합성
/// 이벤트는 재해석 없이 통과시킨다. 대체(replace)의 actions는 게시 직렬 큐로 넘긴다 —
/// 콜백은 큐에 넣기만 하고, `CGEvent` 생성·게시는 큐 위에서 어댑터가 한다.
@MainActor
@Observable
final class EventTapController {
    /// `nonisolated` — 순수 값이라 격리를 상속할 이유가 없고, 상속하면 `Equatable` 준수까지
    /// 메인 격리라 사다리를 값으로 다루는 순수 계층(`MenuBarIndicator`·인디케이터 판정)이
    /// 비교조차 하지 못한다.
    nonisolated enum Status: Equatable {
        /// Accessibility 미허용 — 불변식에 따라 설치 거부 상태.
        case waitingForPermission
        /// 탭 설치·헬스 정상. 가로채기 on/off는 이 상태가 아니라 `isInterceptionEnabled`가
        /// 표현한다 — off로 설치돼 탭이 비활성이어도 설치 자체가 정상이면 `.running`이다.
        case running
        /// 권한 외 원인으로 tapCreate 실패, 또는 재활성화 후에도 탭 불능.
        case failed
        /// 재활성화가 먹지 않았고, 그 시점에 OS Secure Event Input(비밀번호 입력 등)이
        /// 함께 관측된 상태. `.failed`의 하위 구분이지 별개의 원인이 아니다 — SEI는
        /// 이벤트 *배달*만 억제할 뿐 탭 활성화를 막지 않는다 (macOS 26.5 실측 —
        /// `20260726_secure-input-delivery-only-revive-first.md`).
        ///
        /// 그래도 나눠 두는 이유: 이 조합에서는 어차피 키가 우리에게 오지 않으므로,
        /// 사용자에게 "고장"보다 덜 놀라운 표시가 정직하다. 워치독은 이 상태에서도
        /// 매 폴링 재활성화를 **계속 시도한다** (SEI와 싸우는 것이 아니다 — 애초에
        /// 활성화는 SEI와 무관하다).
        case secureInput
        /// 종료 정리 후.
        case stopped
    }

    private(set) var status: Status = .waitingForPermission

    /// 현재 모드 — `handle` 후 `engine.mode`의 복사본. 메뉴바 글리프가 관찰한다.
    private(set) var mode: Mode = .insert

    /// 가로채기 마스터 토글 (UserDefaults 영속). off 의미론: `tapEnable(false)`로 스트림
    /// 해방(포트는 유지) + 엔진 Insert 리셋 + `handleKeyDown` 번역 전 가드(탭이 어떤
    /// 이유로든 살아 있어도 전부 통과하는 이중 방어). 이 가드는 최상단이 아니라 마커
    /// 가드 **다음**이다 — 마커는 상태 무관 불변식이라 어떤 상태 가드보다 앞선다
    /// (`handleKeyDown`의 마커 가드 주석). off 중에는 아무도 탭을 되살리지
    /// 않는다 — 콜백의 `tapDisabledBy*` 재활성화도 게이트되며, 복귀 경로는 on 분기의
    /// 선제 tapEnable뿐이다.
    ///
    /// 런타임 SSOT는 이 프로퍼티다 — defaults는 didSet이 쓰는 팔로워라, 실행 중
    /// 외부 `defaults write`는 재시작까지 무시된다 (탈출 옵션도 같은 소유 모델).
    var isInterceptionEnabled: Bool {
        didSet {
            // didSet은 등가 대입에도 발화한다 — 가드 없이는 엔진 재생성·tapEnable이 중복 실행.
            guard oldValue != isInterceptionEnabled else { return }
            Self.persistInterceptionEnabled(isInterceptionEnabled, to: defaults)
            if isInterceptionEnabled {
                // 킬스위치 래치 해제 — on 복귀가 유일한 해제 지점이다. 빠뜨리면 킬스위치
                // 이후 콜백·워치독 재활성화가 영구 보류되는 조용한 고장이 된다.
                killSwitchRequested.withLock { $0 = false }
                // off가 탭을 비활성화하므로 이 재활성화가 유일한 복귀 경로다
                // (워치독 첫 폴링을 기다리지 않음).
                // 이 분기는 TEST_HOST에서 포트가 항상 nil이라 로그가 유일한 관측 수단 —
                // 하지 않은 재활성화를 성공처럼 남기면 안 된다.
                if tapPort != nil {
                    enableTapAndVerify(reason: "가로채기 on")
                    startWatchdog()
                } else {
                    // 포트가 없다 = tapCreate가 (권한 외 원인으로) 실패했거나 아직 설치 전.
                    // off→on 토글이 문서화된 수동 복구 경로이므로, 로그만 남기지 말고
                    // 실제로 전체 설치를 재시도한다 (권한 없으면 startIfPermitted가
                    // .waitingForPermission으로, 재실패면 .failed로 정리한다).
                    Logger.eventTap.notice(
                        "가로채기 on — 탭 포트 없음, 설치 재시도 (status=\(String(describing: self.status), privacy: .public))")
                    startIfPermitted()
                }
            } else {
                // 게시 중인 버스트 폐기 — off가 통과만 시키고 이미 나가던 출력은 끝까지
                // 소진하면 "껐는데 문서가 계속 바뀐다"가 된다. 잠금+증가뿐이라 맨 앞에 둔다.
                executionAbort.invalidate()
                resetEngine()
                // cancel을 비활성화보다 먼저 — 이후 새 폴링은 안 뜨므로, 남는 경합은
                // in-flight 핸들러 하나뿐.
                stopWatchdog()
                // off = 스트림 해방. 비활성화 없이 통과만 하면 모든 키가 여전히 메인 스레드
                // 콜백을 왕복해, 앱이 오동작(스톨)할 때 끄는 안전장치 목적을 못 지킨다.
                if let port = tapPort {
                    CGEvent.tapEnable(tap: port, enable: false)
                    // in-flight 틱이 위 disable 직후 탭을 되살릴 수 있다. 최종 disable을
                    // 워치독 시리얼 큐 *뒤에* 걸어 "마지막 동작은 반드시 disable"을 큐
                    // 순서로 보장한다 — applyWatchdogResult의 off 가드는 메인 홉이라
                    // 메인 스톨 중엔 못 닫는 경합을 이 경로가 메인 무관하게 닫는다.
                    nonisolated(unsafe) let offPort = port
                    watchdogQueue.async { CGEvent.tapEnable(tap: offPort, enable: false) }
                }
                Logger.eventTap.info("가로채기 off — 탭 비활성화, 엔진 Insert 리셋")
            }
        }
    }

    /// Normal 탈출 옵션 (UserDefaults 영속). 가로채기 토글과 같은 소유 모델 — 런타임
    /// SSOT는 이 프로퍼티이고, didSet이 저장과 엔진 주입을 함께 책임져 UI 표시와 엔진
    /// 동작이 어긋날 수 없다. 실행 중 외부 `defaults write`는 재시작까지 무시된다.
    var isNormalModeEscapeEnabled: Bool {
        didSet {
            guard oldValue != isNormalModeEscapeEnabled else { return }
            defaults.set(
                isNormalModeEscapeEnabled, forKey: PreferenceKeys.normalModeEscapeEnabled)
            updateConfiguration(
                makeConfiguration(normalModeEscapeEnabled: isNormalModeEscapeEnabled))
        }
    }

    /// 엔진 소유 — UI 관찰 대상이 아니다. 설정 변경 시 `updateConfiguration`으로 재생성.
    @ObservationIgnored private var engine: VimEngine
    @ObservationIgnored private var configuration: VimEngine.Configuration
    /// `nonisolated`인 이유는 킬스위치 경로 하나다 — 메인 스톨 중 발동하는
    /// `triggerKillSwitch`가 홉을 기다리지 않고 off를 영속해야 하기 때문이다
    /// (`persistInterceptionEnabled` 주석 참고).
    ///
    /// `(unsafe)`가 필요한 이유: `UserDefaults`는 SDK에 `Sendable` 표시가 없다. 실제로는
    /// 문서화된 스레드 안전 타입이라(`TapPortBox`의 CFMachPort 강캡처와 같은 부류의 근거)
    /// 컴파일러에 없는 사실을 여기서 단언한다.
    @ObservationIgnored private nonisolated(unsafe) let defaults: UserDefaults

    /// 가로채기 토글의 영속 단일 지점. 소유자는 여전히 didSet이고, 킬스위치 경로만
    /// 예외적으로 이 함수를 직접 부른다 — 메인이 굳어 홉이 착지하지 않을 때도 off가
    /// 남아야 재실행이 사용자를 같은 상태로 돌려보내지 않는다. 킬 경로가 먼저 써도
    /// 뒤늦게 착지한 홉의 didSet이 같은 값을 멱등하게 다시 쓸 뿐이다.
    private nonisolated static func persistInterceptionEnabled(
        _ enabled: Bool, to defaults: UserDefaults
    ) {
        defaults.set(enabled, forKey: PreferenceKeys.interceptionEnabled)
    }

    /// 앱 수준 게이트 — disable 앱에서는 엔진 진입 **전에** 원본 키를 통과시킨다.
    /// 콜백은 캐시만 읽고, 캐시 갱신은 앱 활성화 알림이 한다 (콜백 경량 불변식).
    @ObservationIgnored private let frontmostAppGate: FrontmostAppGate

    /// 요소 수준 리졸버 — 포커스 요소가 텍스트인지 아닌지를 캐시한다. 앱 게이트와 나란한
    /// 자리이고 규칙도 같다: **콜백은 캐시만 읽고**, 갱신은 알림(앱 활성화·`AXObserver`)이 한다.
    ///
    /// 게이트가 아니라 **디스패치 페이로드**인 것이 차이다 — 앱 게이트는 엔진 진입 전에 키를
    /// 통과시키지만, 요소 계열은 엔진이 낸 액션을 어댑터가 걸러낼지에만 쓰인다.
    @ObservationIgnored private let focusedElement: FocusedElementResolver

    /// auto 전략 프로브 협력자 — 게이트·리졸버와 나란한 자리이고 규칙도 같다: **콜백은
    /// 판정 캐시만 읽고**(딕셔너리 조회 1회), 프로브의 AX 접촉은 전부 전용 큐 위다.
    /// 콜백이 하는 나머지 하나는 `.replace` 디스패치 뒤 트리거 신호(`noteReplaceDispatch` —
    /// 플래그 부기 + enqueue뿐)다 (`20260813_auto-verdict-pid-lifetime-and-runtime-demotion.md`).
    @ObservationIgnored private let axTrustProber: AXTrustProber

    /// 실행 시퀀스의 유일한 출구. 기본값(`keyboardActionSink`)이 게시 직렬 큐와
    /// `KeyboardAdapter`를 캡처하므로 큐의 수명은 이 프로퍼티(= 컨트롤러)와 같다.
    ///
    /// 클로저인 이유는 `ActionExecutor.postEvent`와 같다 — 테스트가 동기 수집기로 대체해
    /// 큐 홉 없이 배선을 단언하고, 실제 키를 머신에 주입하지 않는다.
    ///
    /// 컨텍스트(계열·프로파일)가 인자로 실리는 것은 계약이다 — 콜백(메인)에서 읽은 **키 입력
    /// 시점의 값**이어야 하며, 게시 큐가 나중에 캐시를 읽으면 그 사이 옮겨간 포커스·앱을
    /// 기준으로 걸러진다.
    ///
    /// **`lazy`인 것은 실패 보고 경로 때문이다** — 프로덕션 sink는 어댑터에 `self`(컨트롤러의
    /// `reportExecutionFailure`)로 돌아오는 클로저를 넘겨야 하는데, 저장 프로퍼티의 초기화식은
    /// 클래스 phase-1이 끝나기 전이라 `self`를 캡처할 수 없다. lazy는 첫 접근(= `handleKeyDown`,
    /// 메인 격리)까지 미뤄 그 제약을 없앤다. 주입값은 `injectedDispatchActions`가 든다.
    @ObservationIgnored private lazy var dispatchActions:
        @Sendable ([VimAction], DispatchContext) -> Void = injectedDispatchActions
        ?? Self.keyboardActionSink(
            abort: executionAbort,
            reportFailure: { [weak self] failedAt in
                // 카운터는 컨트롤러의 MainActor 격리 안에서만 쓴다 — 홉을 유지하고 **시각만**
                // 게시 큐에서 캡처해 실어 보낸다 (`AXWriteEffects.apply` 주석의 거짓 트립).
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { self?.reportExecutionFailure(at: failedAt) }
                }
            },
            reportAutoAXUnavailable: { [weak self] processID, bundleID, failedAt in
                // 강등 카운터·판정 캐시는 프로버의 MainActor 계약이다 — `reportFailure`와
                // 같은 모양으로 홉만 얹고, 시각·pid·번들 ID는 게시 큐에서 캡처돼 온다.
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        self?.axTrustProber.noteAutoAXUnavailable(
                            processID: processID, bundleID: bundleID, at: failedAt)
                    }
                }
            })

    /// 주입된 sink — `nil`이면 위 lazy가 프로덕션 것을 만든다.
    @ObservationIgnored private let injectedDispatchActions:
        (@Sendable ([VimAction], DispatchContext) -> Void)?

    /// 최전면 앱 bundle id → 실행용 프로파일. `ConfigStore` 조회를 `AppState`가 주입한다 —
    /// 컨트롤러는 설정 계층을 모른다 (게이트·리졸버와 같은 단방향 의존).
    /// 호출은 `handleKeyDown`(메인) 한 곳이고 딕셔너리 읽기뿐이다 (콜백 경량 불변식).
    /// `nil` = 프로파일 없음(`.empty`) — 설정 배선 없이 뜨는 테스트·프리뷰의 기본이다.
    @ObservationIgnored private let profileProvider: ((String?) -> ResolvedProfile)?

    /// 프로덕션 실행 경로: 게시 직렬 큐 위에서 `KeyboardAdapter`를 부른다.
    ///
    /// **어댑터 호출이 큐 안인 것이 계약이다** — `CGEvent`는 비-`Sendable`이라 생성과 게시가
    /// 같은 컨텍스트여야 한다 (격리를 건너는 값이 애초에 없게). 큐가 직렬인 것도 계약이다:
    /// 키 입력 여러 건의 키스트로크 순서가 뒤섞이면 캐럿이 엉뚱한 곳으로 간다.
    ///
    /// 큐를 컨트롤러의 `private let`이 아니라 이 sink 클로저가 쥐는 이유: 배선 테스트가
    /// `ActionExecutor(postEvent:)`와 같은 seam으로 동기 수집기를 넣어 즉시 단언한다 —
    /// 큐 홉의 존재는 어차피 실기기 검증 몫이다.
    ///
    /// 이 큐는 디스패치 경로 **AX 읽기**의 컨텍스트이기도 하다: 어댑터가 `context.processID`로
    /// 액션마다 캐럿 주변을 읽으므로(lazy), 콜백·메인은 AX 무접촉을 유지한 채 Notion의
    /// 키당 7~16ms짜리 `selectedRange`가 이 버스트 안에만 머문다.
    ///
    /// 단위 테스트에서는 no-op이다 — TEST_HOST가 앱 프로세스라 그냥 두면 `.replace`를 만드는
    /// 테스트가 개발자 머신에 실제 화살표 키를 주입한다 (`startIfPermitted`의 XCTest 가드와
    /// 같은 규칙). 배선을 관측하는 테스트는 자체 sink를 명시 주입한다.
    ///
    /// 래치는 여기서 세대만 오가고 **`dispatchActions`의 시그니처는 그대로다** — 중단은 실행
    /// 계층의 관심사라 컨트롤러가 세대를 들고 다닐 이유가 없다.
    ///
    /// `reportFailure`는 어댑터가 AX 쓰기 실패를 돌려보내는 통로다 — **실패 시각을 인자로
    /// 받는다**(게시 큐 캡처). 컨트롤러의 카운터는 MainActor 계약이라 클로저 쪽이 홉을 지고,
    /// 이 sink는 그것을 어댑터에 꽂아 주기만 한다.
    ///
    /// `reportAutoAXUnavailable`은 auto 유래 `.axUnavailable`이 프로버의 런타임 강등
    /// 진입점으로 돌아가는 통로다 — 시각(게시 큐 캡처)·홉의 규칙이 `reportFailure`와 같고,
    /// 착지점만 컨트롤러 카운터가 아니라 `axTrustProber`다.
    private static func keyboardActionSink(
        abort: ExecutionAbortLatch,
        reportFailure: @escaping @Sendable (TimeInterval) -> Void,
        reportAutoAXUnavailable: @escaping @Sendable (pid_t, String?, TimeInterval) -> Void
    ) -> @Sendable ([VimAction], DispatchContext) -> Void {
        guard !isRunningUnderXCTest() else { return { _, _ in } }
        let queue = DispatchQueue(label: "dev.pilyang.VimAction.execution", qos: .userInitiated)
        let adapter = KeyboardAdapter(
            reportExecutionFailure: reportFailure,
            reportAutoAXUnavailable: reportAutoAXUnavailable)
        return { actions, context in
            // `beginRun`은 **큐 밖**(탭 콜백 스레드)이어야 한다 — 큐 안이면 이미 도는 버스트가
            // 끝난 뒤에야 세대가 올라가 아무것도 끊지 못한다. 비용은 잠금 1회 + 증가 1회라
            // 콜백 경량 불변식을 지킨다.
            let run = abort.beginRun()
            queue.async {
                adapter.execute(
                    actions, family: context.family, profile: context.profile,
                    effectiveStrategy: context.effectiveStrategy,
                    processID: context.processID, bundleID: context.bundleID,
                    isCurrent: { abort.isCurrent(run) })
            }
        }
    }

    /// 실행 실패 폭주 감지기 — `reportExecutionFailure`가 유일한 소비자다.
    @ObservationIgnored private var failureBurst = FailureBurstCounter()

    /// 메인 탭 포트. 저장은 잠금 상자다 — 킬 탭의 전용 스레드가 `triggerKillSwitch`에서
    /// 같은 포트를 읽어 즉시 비활성화하기 때문이다(메인 격리로는 스톨 중 도달 불가).
    /// 미러를 따로 두면 두 상태가 어긋날 수 있으므로 상자 하나를 SSOT로 둔다.
    @ObservationIgnored private nonisolated let tapPortBox = TapPortBox()
    private var tapPort: CFMachPort? {
        get { tapPortBox.get() }
        set { tapPortBox.set(newValue) }
    }

    /// 킬스위치 요청 래치 — 킬 탭 스레드가 세우고, 토글 on 복귀가 내린다.
    ///
    /// `reenableAfterDisable`·워치독 틱의 토글 가드와 역할이 같지만 그 가드들은 발동 ②의
    /// **메인 홉이 착지한 뒤에야** 참이 된다. 킬 스레드가 탭을 끄는 즉시 OS가 메인 콜백에
    /// `tapDisabledBy*` 통지를 보내므로 홉보다 통지가 먼저 도착하고, 방금 끈 탭이 되살아난다
    /// (실기기 로그로 확인). 래치는 그 창을 메인 격리 밖에서 닫는다 — "래치가 서 있으면
    /// 아무도 탭을 되살리지 않는다"가 불변식이다.
    @ObservationIgnored private nonisolated let killSwitchRequested =
        OSAllocatedUnfairLock(initialState: false)

    /// 래치 상태. 읽기는 테스트 검증용으로 연다 — 해제 누락은 "킬스위치 이후 재활성화가
    /// 영구 보류"라는 조용한 고장이라 계약으로 고정한다.
    nonisolated var isKillSwitchRequested: Bool { killSwitchRequested.withLock { $0 } }

    /// 실행 중단 래치 — 게시 중인 버스트를 끊는 신호. 세우는 주체 셋(새 사용자 입력·마스터
    /// 토글 off·킬스위치)이 전부 여기 모이고, 소비자는 게시 큐 위의 어댑터 하나다.
    ///
    /// 소유자가 컨트롤러인 것이 요점이다 — 큐를 sink 클로저가 단독 소유하던 배선에서는
    /// 컨트롤러에 취소 핸들이 없어 킬스위치가 in-flight를 못 멈췄다(단계 0 실측). 이제
    /// 컨트롤러와 sink가 같은 래치를 공유한다.
    ///
    /// internal인 이유는 `isKillSwitchRequested`와 같다 — 무효화 지점 누락은 조용한
    /// 고장이라 테스트가 세대를 직접 관측해 계약으로 고정한다.
    @ObservationIgnored nonisolated let executionAbort: ExecutionAbortLatch

    @ObservationIgnored private var runLoopSource: CFRunLoopSource?
    @ObservationIgnored private var terminationObserver: NSObjectProtocol?

    /// 메인 탭 설치가 성공할 때마다 호출된다 — `AppState`가 킬 탭 설치(재)시도를 여기 건다.
    /// 컨트롤러는 킬 탭의 존재를 모른다 (의존은 여전히 단방향).
    ///
    /// **설치 뒤에 부르는 것이 계약이다**: 세션 폴백 경로에서 두 탭은 같은 위치에
    /// head-insert되고 나중에 삽입된 쪽이 먼저 받으므로, 킬 탭은 항상 메인 탭 *다음*에
    /// 들어가야 한다. 이 훅이 그 순서를 구조적으로 보장한다 — bootstrap의 호출 순서에만
    /// 의존하면 설치 실패 후 재설치 경로에서 순서가 뒤집힌다.
    @ObservationIgnored var onTapInstalled: (() -> Void)?

    /// 모드가 실제로 바뀔 때마다 불린다 — 온스크린 인디케이터의 트리거다. `mode`가
    /// `@Observable`이라 SwiftUI는 알아서 갱신되지만, 오버레이는 뷰가 아니라 협력자라
    /// 밀어 줄 훅이 필요하다 (`onTapInstalled`와 같은 배선).
    ///
    /// **탭 콜백의 동기 구간에서 불린다** — 훅이 하는 일은 큐 적재까지이고 AX·창 작업은
    /// 그 뒤로 밀려야 한다 (콜백 경량 불변식).
    @ObservationIgnored var onModeChange: (() -> Void)?

    /// 인디케이터 기하 읽기의 pid 출처. **디스패치 경로(`DispatchContext.processID`)와 같은
    /// 곳이다** — 최전면 게이트(`FrontmostAppGate`)가 아니라 리졸버가 관측 중인 앱이라,
    /// 오버레이가 겨누는 요소와 키가 실제로 나가는 요소가 갈라질 수 없다.
    var observedProcessID: pid_t? { focusedElement.observedProcessID }

    /// 인디케이터 재앵커 훅의 통로 — 리졸버가 포커스·앱·창 변화를 알린다. 저장 상태 없이
    /// 그대로 넘기는 것이 요점이다(`observedProcessID`와 같은 형태): 리졸버는 컨트롤러가
    /// 소유하고 `AppState`는 컨트롤러만 보므로, 배선 하나를 위해 리졸버를 밖으로 내보이거나
    /// 훅을 두 벌로 들고 있을 이유가 없다.
    var onFocusGeometryChanged: (() -> Void)? {
        get { focusedElement.onFocusGeometryChanged }
        set { focusedElement.onFocusGeometryChanged = newValue }
    }

    /// 탭 워치독 — 콜백 재활성화가 못 덮는 실패 모드(완전 정지/장기 스톨은 `tapDisabledBy*`
    /// 통지 자체가 유실됨) 대응으로 탭 활성 여부를 백그라운드에서 주기 폴링한다.
    /// 복구 시점은 정지/스톨이 풀린 뒤다 — 스톨 "중"에는 재활성화를 보류한다 (스톨 게이트).
    @ObservationIgnored private var watchdogTimer: DispatchSourceTimer?
    @ObservationIgnored private let watchdogQueue =
        DispatchQueue(label: "dev.pilyang.VimAction.tapWatchdog", qos: .utility)
    /// 스톨 게이트의 신호: 직전 틱의 status 홉이 아직 메인에서 소비되지 않았으면 true.
    /// bg 틱이 세우고 메인 홉이 내린다 — 잠금은 두 스레드 간 가시성·원자성용.
    @ObservationIgnored private nonisolated let watchdogHopPending =
        OSAllocatedUnfairLock(initialState: false)

    /// `defaults`~`dispatchActions` 주입 4종은 전부 테스트용이다. `defaults`는 `.standard`를
    /// 쓰면 TEST_HOST가 앱 프로세스라 실기기에서 영속된 값이 새어 들어온다. 나머지 셋은
    /// 각자의 기본 팩토리가 XCTest 하위에서 이미 무해하지만(실제 최전면 앱 미조회 /
    /// AX·알림 미구독 / 게시 no-op), 게이트·리졸버·배선 **동작을 검증**하는 테스트는
    /// 여기로 자기 것을 넣는다.
    ///
    /// `profileProvider`는 프로덕션 주입점이기도 하다 — `AppState`가 `ConfigStore` 조회를
    /// 건다 (게이트 인스턴스를 함께 주입하는 것과 같은 배선).
    ///
    /// `nil` 기본값들인 것은 격리 때문이다 — 기본 인수 식은 nonisolated 컨텍스트에서
    /// 평가되므로 `@MainActor` 팩토리를 그 자리에 둘 수 없다. `nil` = "프로덕션 기본을 쓴다".
    init(
        defaults: UserDefaults = .standard,
        frontmostAppGate: FrontmostAppGate? = nil,
        focusedElement: FocusedElementResolver? = nil,
        axTrustProber: AXTrustProber? = nil,
        dispatchActions: (@Sendable ([VimAction], DispatchContext) -> Void)? = nil,
        profileProvider: ((String?) -> ResolvedProfile)? = nil
    ) {
        self.defaults = defaults
        self.frontmostAppGate = frontmostAppGate ?? .forCurrentEnvironment()
        self.focusedElement = focusedElement ?? .forCurrentEnvironment()
        self.axTrustProber = axTrustProber ?? .forCurrentEnvironment()
        self.profileProvider = profileProvider
        self.executionAbort = ExecutionAbortLatch()
        // 프로덕션 sink 생성은 `dispatchActions`(lazy)로 미뤄져 있다 — 실패 보고 클로저가
        // `self`를 캡처해야 하는데 여기서는 아직 phase-1 중이다.
        self.injectedDispatchActions = dispatchActions
        self.isInterceptionEnabled = defaults.bool(
            forKey: PreferenceKeys.interceptionEnabled, default: true)
        let escapeEnabled = defaults.bool(
            forKey: PreferenceKeys.normalModeEscapeEnabled,
            default: PreferenceKeys.normalModeEscapeEnabledDefault)
        self.isNormalModeEscapeEnabled = escapeEnabled
        let configuration = makeConfiguration(normalModeEscapeEnabled: escapeEnabled)
        self.configuration = configuration
        self.engine = VimEngine(configuration: configuration)
    }

    /// 설정 변경 주입 — 엔진 재생성이라 모드는 Insert로 리셋된다 (설정 조작 중이므로 수용).
    /// 호출 경로는 설정 프로퍼티의 didSet뿐 — 프로퍼티를 우회한 주입은 SSOT를 깬다.
    private func updateConfiguration(_ configuration: VimEngine.Configuration) {
        self.configuration = configuration
        resetEngine()
        // 사용자 가시 전이(모드 리셋 + 동작 변경) — 로그 없이는 "엔진 버그"와 구분 불가.
        Logger.eventTap.info(
            "엔진 재생성 — 설정 주입 (escapeModifiers=\(String(describing: configuration.normalModeEscapeModifiers), privacy: .public)), 모드 Insert 리셋")
    }

    private func resetEngine() {
        engine = VimEngine(configuration: configuration)
        updateMode(.insert)
    }

    /// `mode` 대입의 **유일한 자리**. 등가 가드가 여기 하나로 모여 있어야 `@Observable`
    /// 과발화(Insert 타이핑 내내 매 keyDown마다 메뉴바 무효화)와 인디케이터 과발화가 같은
    /// 판정을 공유한다 — 대입 지점이 갈리면 한쪽만 고쳐도 컴파일이 통과한다.
    private func updateMode(_ newMode: Mode) {
        guard mode != newMode else { return }
        mode = newMode
        onModeChange?()
    }

    /// Accessibility 권한이 있을 때만 탭을 설치한다 (권한 없으면 설치 거부 — 불변식).
    func startIfPermitted() {
        // 단위 테스트(TEST_HOST=앱 프로세스)가 이 경로를 타면 라이브 탭을 설치한다 —
        // off→on 토글 테스트가 didSet을 통해 여기 도달하므로 bootstrap과 같은 가드가 필요하다.
        guard !isRunningUnderXCTest() else { return }
        guard tapPort == nil else { return }
        // 실행 sink의 lazy 초기화를 **여기서** 끝낸다 — 첫 접근이 `handleKeyDown`이면 게시 큐
        // 생성과 어댑터 할당이 탭 콜백의 동기 구간에 들어간다(콜백 경량 불변식). 탭이 설치되기
        // 전이라 그 사이에 키가 들어올 수도 없다.
        _ = dispatchActions
        guard AXIsProcessTrusted() else {
            status = .waitingForPermission
            Logger.eventTap.info("Accessibility 미허용 — 탭 설치 보류")
            return
        }

        let mask: CGEventMask =
            (CGEventMask(1) << CGEventType.keyDown.rawValue) |
            (CGEventMask(1) << CGEventType.flagsChanged.rawValue)

        // refcon 가정: self는 AppState가 앱 수명 동안 보유하고, 해제 전에 stop()으로 invalidate된다.
        guard let port = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: eventTapCallback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else {
            status = .failed
            Logger.eventTap.fault("CGEvent.tapCreate 실패 — 권한 외 원인 의심")
            return
        }
        tapPort = port

        // 메인 런루프에 부착한다 — 전용 CFRunLoop 스레드는 재검토 끝에 기각됐다. 탭 생존은
        // 스레드 배치가 아니라 콜백 경량 불변식이 지킨다
        // (`20260725_tap-main-runloop-and-callback-light.md` — 재검토 조건도 거기 있다).
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0)
        runLoopSource = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        Logger.eventTap.info(
            "탭 설치 완료 (secureInput=\(IsSecureEventInputEnabled()), 가로채기=\(self.isInterceptionEnabled))")
        // 설치 시점에도 off 의미론을 지킨다 — persisted off로 부팅하거나 권한이 나중에
        // 부여돼 이 경로가 뒤늦게 돌 때, 무조건 enable하면 off 상태인데 탭이 살아 키가
        // 메인 스레드 콜백을 왕복한다 (didSet off 분기와 같은 규칙: 포트 유지·탭 비활성).
        if isInterceptionEnabled {
            // enable 성공을 검증한 뒤에만 .running으로 — 검증 없이 .running을 찍으면
            // (예: 설치 시점 secure input) 탭이 죽었는데 UI가 활성인 척한다.
            enableTapAndVerify(reason: "탭 설치")
            // verify 실패(.failed)여도 시작 — 일시적 실패의 자동 재확인(연속 폴링)이
            // 워치독 몫이므로, 게이팅은 status가 아니라 "탭 설치됨 && 토글 on"이다.
            startWatchdog()
        } else {
            CGEvent.tapEnable(tap: port, enable: false)
            // 탭 설치·헬스는 정상 — 가로채기 off는 status가 아니라 토글이 표현한다.
            status = .running
        }

        if terminationObserver == nil {
            terminationObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.willTerminateNotification, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.stop()
                }
            }
        }

        // 킬 탭 (재)설치는 반드시 여기 — 메인 탭이 삽입된 **뒤**여야 순서 계약이 지켜진다.
        // 킬 탭 설치는 멱등이라(자체 설치 가드) 이미 살아 있으면 no-op이고, bootstrap에서
        // 생성이 실패했던 경우에만 실제로 재시도된다.
        onTapInstalled?()
    }

    /// 탭 정리: 워치독 정지 → 비활성화 → 런루프 소스 제거 → 포트 invalidate. 앱 종료 시 호출된다.
    func stop() {
        stopWatchdog()
        guard let port = tapPort else { return }
        CGEvent.tapEnable(tap: port, enable: false)
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }
        CFMachPortInvalidate(port)
        tapPort = nil
        runLoopSource = nil
        status = .stopped
        Logger.eventTap.info("탭 제거 완료")
    }

    /// 시스템이 탭을 비활성화(타임아웃/사용자 개입)했을 때 재활성화한다.
    ///
    /// 반환값은 "재활성화를 **시도했는가**"(성공 여부가 아니다) — `applyWatchdogResult`와
    /// 같은 이유로 internal이다: 두 가드가 실제로 걸리는지는 TEST_HOST에서 포트가 항상
    /// nil이라 status로는 관측할 수 없고(가드가 없어도 enableTapAndVerify가 no-op), 이
    /// 판정값만이 유일한 관측 수단이다. 프로덕션 호출자(`eventTapCallback`)는 무시한다.
    @discardableResult
    func reenableAfterDisable(type: CGEventType) -> Bool {
        // 킬스위치가 끈 탭은 되살리지 않는다 — 아래 토글 가드는 발동 ②의 메인 홉이
        // 착지해야 참이 되는데, 우리가 끈 데 대한 OS 통지가 그보다 먼저 도착한다.
        guard !isKillSwitchRequested else {
            Logger.eventTap.notice(
                "킬스위치 요청 — 탭 재활성화 보류 (\(Self.disableReasonName(type), privacy: .public))")
            return false
        }
        // off 중에는 되살리지 않는다 — off가 탭을 비활성화하므로 여기서 재활성화하면
        // 안전장치가 풀린다 (비활성화 직전 in-flight 통지가 이 가드에 걸린다).
        guard isInterceptionEnabled else { return false }
        enableTapAndVerify(reason: "탭 비활성화 통지(\(Self.disableReasonName(type)))")
        return true
    }

    /// `tapDisabledBy*` 통지의 사람이 읽는 이름 — raw는 0xFFFFFFFE/0xFFFFFFFF라
    /// 로그에서 판독이 안 된다.
    private nonisolated static func disableReasonName(_ type: CGEventType) -> String {
        switch type {
        case .tapDisabledByTimeout: "timeout"
        case .tapDisabledByUserInput: "userInput"
        default: "type=\(type.rawValue)"
        }
    }

    /// tapEnable(true)→tapIsEnabled 검증 쌍 — CGEvent는 스레드 안전 C API라 메인
    /// (`enableTapAndVerify`)과 워치독 bg 틱이 공유한다. 재시도·지연 등 enable 시퀀스
    /// 수정은 반드시 여기서 — 두 복구 경로가 어긋나지 않게 하는 단일 지점이다.
    /// status 반영은 각자의 격리에서 별도로 한다.
    private nonisolated static func enableAndCheck(_ port: CFMachPort) -> Bool {
        CGEvent.tapEnable(tap: port, enable: true)
        return CGEvent.tapIsEnabled(tap: port)
    }

    /// tapEnable(true) → tapIsEnabled 검증 → status 전이의 단일 지점. on 복귀·설치·
    /// 시스템 재활성화 세 경로가 공유한다 — 검증 없이 tapEnable만 하면 실제로는 죽은
    /// 탭을 .running으로 표시(UI 거짓)하게 된다. `.running`은 "탭 설치·헬스 정상"을
    /// 뜻하고, 가로채기 on/off는 `isInterceptionEnabled`가 별도로 표현한다.
    ///
    /// 자동 재확인(일시적 실패 후 재시도)은 워치독 몫 — 여기서는 정직한 상태 전이까지만
    /// 하고, 실패 후 복구는 토글 off→on 재시도(또는 워치독)로 이뤄진다.
    ///
    /// 워치독은 백그라운드 큐에서 도므로 이 @MainActor 헬퍼를 그대로 재사용하지 못한다 —
    /// CGEvent 쌍(`enableAndCheck`)만 공유하고 status 반영은 홉 뒤 `applyWatchdogResult`가 한다.
    @discardableResult
    private func enableTapAndVerify(reason: String) -> Bool {
        guard let port = tapPort else { return false }
        let live = Self.enableAndCheck(port)
        if live {
            // 등가 가드 — @Observable은 등가 대입에도 발화하므로 반복 성공 시 과발화 방지.
            if status != .running { status = .running }
            Logger.eventTap.info("\(reason, privacy: .public) — 탭 재활성화")
        } else if IsSecureEventInputEnabled() {
            // 활성화는 **이미 시도했고 실패했다**. SEI는 그 실패의 원인이 아니라(SEI는
            // 배달만 억제한다 — watchdogTick 주석 참고) 동시에 관측된 상태일 뿐이다.
            // 그래도 `.failed`와 가르는 이유: 이 조합에서는 어차피 키가 우리에게 오지
            // 않으므로 사용자에게 "고장"보다 덜 놀라운 표시가 정직하다. 복귀는 워치독 몫.
            if status != .secureInput { status = .secureInput }
            Logger.eventTap.info(
                "\(reason, privacy: .public) — tapEnable 실패, Secure Input 동시 관측")
        } else {
            // 실패 분기에도 등가 가드 — tapDisabledBy* 반복 실패가 콜백 경로에서 돌 수 있다.
            if status != .failed { status = .failed }
            Logger.eventTap.error("\(reason, privacy: .public) — tapEnable 후에도 탭 비활성 (가로채기 불능)")
        }
        return live
    }

    /// 워치독 가동 — 게이팅은 "탭 설치됨 && 토글 on" (status 무관 — .failed여도 돌아야
    /// 일시적 실패가 다음 폴링에서 자동 재확인된다).
    ///
    /// 목적: 완전 정지/장기 스톨 중 OS가 끈 탭은 `tapDisabledBy*` 통지가 유실돼 콜백
    /// 재활성화가 못 살린다 — 정지가 *풀린 뒤에도* 죽은 채 방치되는 탭을 폴링으로
    /// 감지해 복구한다. 스톨 "중"의 복구는 목적이 아니다: 탭 소스가 메인 런루프에
    /// 있어 스톨 중 되살린 탭은 키를 처리하지 못한다 (핸들러의 스톨 게이트 주석 참고).
    ///
    /// 핵심 불변식: 폴링·재활성화는 전용 백그라운드 큐에서 `tapIsEnabled`/`tapEnable`을
    /// 직접 호출한다 — SIGSTOP류 완전 정지에서 깨어난 직후, 메인 큐 적체와 무관하게
    /// 첫 틱이 즉시 복구·로그할 수 있어야 한다. status 반영만 main.async 홉
    /// (폴링은 메인을 기다리지 않는다).
    ///
    /// 실측(2026-07-13): SIGSTOP 중 키 입력 → OS가 탭을 타임아웃 비활성화하지만
    /// `tapDisabledByTimeout`은 정지된 프로세스에 배달되지 못해 유실되고, SIGCONT 뒤에도
    /// 재전송되지 않는다. 그래서 SIGSTOP으로는 콜백 재활성화 경로를 검증할 수 없다
    /// (정지가 아니라 지연을 일으켜야 한다).
    private func startWatchdog() {
        guard watchdogTimer == nil, isInterceptionEnabled, let tapPort else { return }
        // CFMachPort 강캡처 — 스레드 안전 C API 대상이라 bg 호출이 안전하고, stop()이
        // invalidate한 뒤의 늦은 호출은 무해한 no-op이다 (약참조·매 폴링 재조회가
        // 오히려 nil 경합·격리 위반을 만든다).
        nonisolated(unsafe) let port = tapPort
        let timer = DispatchSource.makeTimerSource(queue: watchdogQueue)
        timer.schedule(
            deadline: .now() + .seconds(2), repeating: .seconds(2), leeway: .milliseconds(500))
        // [weak self]: 핸들러가 self를 잡으면 self→timer→handler→self 사이클이 cancel에만
        // 의존한다 — stop() 없는 해제 경로가 생기는 순간 좀비 워치독이 2초마다 탭을
        // 되살리는 최악 부류의 누수라, 사이클 자체를 두지 않는다. CGEvent 호출은 별도
        // 강캡처된 port만 쓰므로 weak 전환의 기능 비용은 없다.
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            // 스톨 게이트: 직전 홉이 아직 메인에서 소비되지 않았다 = 메인이 ≥1 폴링
            // 주기만큼 적체(스톨)됐다. 이때는 틱을 통째로 건너뛴다 —
            // ① 재활성화 보류: 탭 소스가 메인 런루프에 있어 스톨 중 되살린 탭은 키를
            //    처리하지 못한 채 ~1초씩 잡아두다 OS에 다시 꺼진다 (2초마다 타이핑
            //    지연만 반복하며 OS 보호와 싸움). 꺼진 탭은 키를 즉시 통과시키므로
            //    스톨 중엔 그대로 두는 게 올바른 degrade다.
            // ② 홉 미적재: 장기 스톨에 홉이 2초당 1건씩 메인 큐에 붇는 것을 막는다
            //    (pending 최대 1건). 복구는 스톨 해소 → 홉 소진 → 다음 틱(≤2초)이 한다.
            // 전제: 탭 소스가 메인 런루프에 있다. 탭을 전용 스레드로 옮기면(탭 런루프 유지
            // 결정의 재검토 조건) 이 게이트를 다시 판단한다.
            guard !watchdogHopPending.withLock({ $0 }) else { return }
            // 킬스위치 게이트: 이 틱은 토글 가드 없이 enableAndCheck를 부르므로
            // (토글 반영은 didSet의 stopWatchdog 몫이고 그건 메인 홉 뒤다) 발동 직후
            // in-flight 틱이 방금 끈 탭을 되살릴 수 있다 — 콜백 경로와 같은 래치로 닫는다.
            // 래치 판정은 전부 watchdogTick 안이다 (진입·재활성화 직전·관측 후 3지점).
            guard let observation = Self.watchdogTick(
                isKillRequested: { self.isKillSwitchRequested },
                isEnabled: { CGEvent.tapIsEnabled(tap: port) },
                enableAndVerify: { Self.enableAndCheck(port) },
                isSecureInput: { IsSecureEventInputEnabled() }
            ) else { return }
            if observation == .recovered {
                // 성공 로그만 bg에서 직접 — 희귀 이벤트라 스팸 불가능하고, 메인 스톨
                // 중에도 즉시 기록돼야 복구를 관측할 수 있다. 실패 로그는 메인 전이
                // 가드 뒤 1건 (매 시도 로그는 장기 불능 시 2초당 1건씩 도배).
                Logger.eventTap.info("워치독 — 비활성 탭 복구")
            }
            // 매 폴링 홉: 비활성 감지 시에만 홉하면 "탭은 살았는데 status만 .failed"인
            // 낡은 래치를 영원히 못 고친다. 항상 관측값을 흘려 status↔실제가 ≤2초 내
            // 수렴시키고, 등가 가드가 과발화를 흡수한다.
            //
            // 홉은 main.async — unstructured Task의 메인 액터 실행 순서는 FIFO 보장이
            // 없어, 탭이 flap하면 낡은 dead 홉이 최신 홉을 덮어쓸 수 있다. GCD
            // 메인 큐는 FIFO라 이 버그 클래스가 없다 (스톨 게이트의 pending ≤1건과
            // 합쳐 홉 순서 문제가 이중으로 봉인된다).
            watchdogHopPending.withLock { $0 = true }
            DispatchQueue.main.async {
                self.watchdogHopPending.withLock { $0 = false }
                MainActor.assumeIsolated { self.applyWatchdogResult(observation) }
            }
        }
        timer.resume()
        watchdogTimer = timer
    }

    private func stopWatchdog() {
        // cancel은 in-flight 핸들러를 기다리지 않는다 — 남는 경합은 강캡처(메모리 안전)와
        // 시리얼 큐 최종 disable + applyWatchdogResult의 가드(의미론)가 수용한다.
        watchdogTimer?.cancel()
        watchdogTimer = nil
    }

    /// 워치독 틱의 관측 결과 — bg 틱이 산출하고 `applyWatchdogResult`가 소비한다.
    enum WatchdogObservation: Equatable {
        /// 탭이 이미 활성 — 재활성화 시도 없음.
        case live
        /// 비활성 탭을 재활성화해 살렸다.
        case recovered
        /// 재활성화 후에도 비활성 — 가로채기 불능.
        case dead
        /// 재활성화 후에도 비활성이고 그때 Secure Event Input이 함께 관측됐다 — `.dead`의 표시
        /// 구분이지 원인이 아니다 (재활성화는 이미 시도했다. `watchdogTick` 주석 참고).
        case secureInput
    }

    /// 워치독 틱의 판정 로직 — CGEvent 의존을 클로저로 주입받는 순수 함수. 실탭 경로는
    /// TEST_HOST 포트가 항상 nil이라 CI에서 도달 불가하므로, 판정만 분리해 단위 테스트한다
    /// (타이머 스케줄·실탭 결합은 실기기 GREEN 몫). 프로덕션 주입은 `startWatchdog` 핸들러.
    ///
    /// Secure Input은 **재활성화를 보류하는 근거가 아니다**. SEI는 이벤트 *배달*만
    /// 억제할 뿐 탭의 활성화를 막지도, 활성 탭을 끄지도 않는다 (macOS 26.5 실측:
    /// SEI 중에도 tapCreate·tapEnable·tapIsEnabled 모두 정상). 따라서 여기 도달해
    /// 탭이 꺼져 있다면 원인은 SEI가 아니라 타임아웃 등 실제 고장이고, 그때 되살리기를
    /// 건너뛰면 **진짜 죽은 탭의 복구를 거부**하게 된다.
    ///
    /// 그래서 순서는 "되살리기 먼저, SEI는 그다음"이다 — SEI 확인은 되살리기가
    /// **실패한 뒤에만**, 고장(.dead)과 보호 상태(.secureInput)의 표시를 가르는
    /// 용도로 쓴다 (원인 판정이 아니다).
    ///
    /// 킬스위치 래치도 여기서 본다 — `isKillRequested`는 **매번 다시 읽는다**. 래치는 킬
    /// 스레드가 세우므로 틱이 도는 **중에** 설 수 있고, 한 번만 읽으면 그 창으로 방금
    /// 킬스위치가 끈 탭을 되살린다. nil = "관측 없음, 아무것도 하지 않는다" — 래치 중에는
    /// 되살리지 않을 뿐 아니라 관측값도 흘리지 않는다 (흘리면 메인이 거짓 status를 찍는다).
    nonisolated static func watchdogTick(
        isKillRequested: () -> Bool,
        isEnabled: () -> Bool,
        enableAndVerify: () -> Bool,
        isSecureInput: () -> Bool
    ) -> WatchdogObservation? {
        // ① 진입: 래치가 이미 서 있으면 탭을 건드리지도, 관측하지도 않는다.
        guard !isKillRequested() else { return nil }
        let observation: WatchdogObservation
        if isEnabled() {
            observation = .live
        } else {
            // ② 재활성화 직전: ①과 이 지점 사이에 래치가 섰으면 되살리면 안 된다.
            guard !isKillRequested() else { return nil }
            if enableAndVerify() {
                observation = .recovered
            } else {
                // 되살리지 못한 뒤에만 SEI를 본다 — 재활성화를 막는 게 아니라 표시를
                // 가르는 용도다 (위 주석 참고: SEI는 활성화가 아니라 배달을 억제한다).
                observation = isSecureInput() ? .secureInput : .dead
            }
        }
        // ③ 관측 후: 관측 중에 래치가 섰으면 값을 통째로 버린다 (①이 막았을 틱과 같게).
        return isKillRequested() ? nil : observation
    }

    /// 워치독 관측값의 메인측 status 반영 — `enableTapAndVerify`와 같은 전이 규칙
    /// (live→.running / dead→.failed)의 4번째 소비자. 탭 설치와 무관한 순수 경로라
    /// internal — 늦은 홉 무시·off 가드를 단위 테스트하는 계약.
    func applyWatchdogResult(_ observation: WatchdogObservation) {
        // 토글 off 경합 자가 치유: off 직전 in-flight 폴링이 탭을 되살렸을 수 있다.
        // 시리얼 큐 최종 disable이 1차로 닫고, 이 가드는 늦은 홉의 status 오염 방지 +
        // 이중 방어의 되돌림이다.
        guard isInterceptionEnabled else {
            if let tapPort { CGEvent.tapEnable(tap: tapPort, enable: false) }
            return
        }
        // stop() 이후·설치 전 늦은 홉 무시 — 탭 없는 status를 오염시키지 않는다.
        guard tapPort != nil else { return }
        switch observation {
        case .live, .recovered:
            if status != .running { status = .running }
        case .secureInput:
            if status != .secureInput {
                status = .secureInput
                Logger.eventTap.info("워치독 — 재활성화 실패, Secure Input 동시 관측")
            }
        case .dead:
            if status != .failed {
                status = .failed
                Logger.eventTap.error("워치독 — tapEnable 후에도 탭 비활성 (가로채기 불능)")
            }
        }
    }

    /// 실행 실패 1건 보고 — 폭주(기본 1초 5회)면 가로채기를 자동으로 끈다.
    ///
    /// M1 시점엔 호출자가 없다: 엔진은 throw하지 않고 어댑터도 아직 없어서 보고할
    /// 오류원 자체가 없다. 실행 계층(Keyboard 어댑터)이 들어올 때 실패 지점들이 이리로
    /// 모인다 — 그때 새 off 경로를 만들지 말 것.
    ///
    /// off는 `isInterceptionEnabled = false` 대입뿐이다 — 기존 소프트 off 경로의 didSet이
    /// 엔진 Insert 리셋·워치독 정지·탭 비활성·경합 봉인·영속·메뉴바 반영을 이미 책임진다.
    /// 사용자 알림도 그 경로가 만드는 메뉴바 글리프 변화 + 아래 로그가 전부다
    /// (새 알림 프레임워크·권한을 들이지 않는다).
    ///
    /// `now` 주입은 테스트용 — 프로덕션은 `systemUptime`(단조 증가라 시스템 시계 조정에
    /// 흔들리지 않는다).
    func reportExecutionFailure(at now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        // 이미 off면 셀 필요는 있어도(창은 계속 굴러간다) 끌 것도 알릴 것도 없다.
        guard failureBurst.record(at: now), isInterceptionEnabled else { return }
        Logger.eventTap.fault("실행 실패 폭주 감지 — 가로채기 자동 off")
        isInterceptionEnabled = false
    }

    /// 안전장치 단축키 발동 — 킬 탭의 **전용 스레드에서** 호출된다. 효과는 두 겹이다.
    ///
    /// ① 메인 스톨과 무관하게 스트림을 즉시 놓는다. 새 off "의미론"이 아니라 ②가 멱등하게
    ///    반복할 disable의 선행 실행이다 — 메인이 굳어 있어도 이 한 줄은 실행된다.
    /// ② 나머지(엔진 Insert 리셋·워치독 정지·경합 봉인·영속·메뉴바 글리프)는 전부 기존
    ///    소프트 off의 didSet에 위임한다. `reportExecutionFailure`와 같은 규칙 —
    ///    자동/외부 off 전용 경로를 만들지 않는다.
    ///
    /// ①이 도로 풀리지 않게 하는 것은 `killSwitchRequested` 래치다 — 홉이 착지하기 전까지
    /// 콜백·워치독의 토글 가드는 아직 on을 보고 있어, 래치 없이는 우리가 끈 탭을 이들이
    /// 즉시 되살린다. 마지막 방어는 didSet off 분기의 "워치독 시리얼 큐 뒤 최종 disable".
    /// 반환값은 "이번 호출이 킬을 수행했는가" — 같은 에피소드(발동~토글 on 복귀)의
    /// 재발동은 no-op이며 `false`다. 오토리핏 콤보도 발동 경로로 오므로
    /// (`KillSwitchTap.shouldSwallow` 주석 참고) 여기의 1회성이 fault 로그·홉·영속의
    /// 도배를 막는다.
    @discardableResult
    nonisolated func triggerKillSwitch() -> Bool {
        // 실행 중단 래치가 맨 앞이다 — "발동은 즉시인데 이미 게시된 이벤트는 끝까지 소진된다"가
        // 단계 0이 실증한 킬스위치의 한계였고, 이 한 줄이 그 창을 닫는다. 잠금+증가뿐이라
        // 아래 어떤 단계도 이것을 기다리지 않는다. dedupe **앞**·무조건이다 — 재발동에서도
        // 게시 중 버스트는 계속 끊는다.
        executionAbort.invalidate()
        // 래치는 반드시 disable **앞에** — 순서가 뒤집히면 그 사이에 도착한 비활성화 통지가
        // 래치 없는 상태로 판정돼 탭이 되살아난다. test-and-set인 이유는 위 1회성이다.
        let alreadyRequested = killSwitchRequested.withLock { requested -> Bool in
            let was = requested
            requested = true
            return was
        }
        guard !alreadyRequested else { return false }
        if let port = tapPortBox.get() {
            CGEvent.tapEnable(tap: port, enable: false)
        }
        Logger.eventTap.fault("킬스위치 발동 — 메인 탭 즉시 비활성")
        // 홉은 main.async — 워치독 홉과 같은 이유로 FIFO 보장이 필요하다.
        DispatchQueue.main.async {
            MainActor.assumeIsolated { self.isInterceptionEnabled = false }
        }
        // ③ 영속은 홉과 **독립으로** 한 번 더. 메인이 굳으면 위 홉은 영영 착지하지 않고,
        // 그 상태의 유일한 탈출구가 강제 종료다 — 홉에만 맡기면 재실행의 init이 다시 on을
        // 읽어 사용자를 같은 상태로 돌려보낸다. 홉이 정상 착지하면 didSet이 같은 값을
        // 멱등하게 다시 쓸 뿐이라 어긋나지 않는다 (didSet은 여전히 영속의 소유자 —
        // 같은 함수를 공유한다).
        //
        // **맨 뒤인 것이 계약이다**: 이 호출만 cfprefsd로 나가는 XPC라 유일하게 블록될 수
        // 있다. 앞의 래치·disable·로그·홉은 어떤 경우에도 이것을 기다리지 않는다.
        Self.persistInterceptionEnabled(false, to: defaults)
        return true
    }

    /// keyDown 하나를 엔진 결정으로 번역해 적용한다. 탭 설치와 무관한 순수 경로라
    /// internal이다 — 합성 CGEvent 시퀀스로 단위 테스트하는 계약.
    func handleKeyDown(_ event: CGEvent) -> Unmanaged<CGEvent>? {
        // 우리가 게시한 합성 이벤트 — 번역·엔진 재해석 없이 즉시 통과.
        // 어떤 가드보다도 앞이다: "자기 출력을 재해석하지 않는다"는 앱 상태(토글 포함)와
        // 무관한 불변식이라 어떤 상태 조합보다 먼저 판정해야 한다. 뒤로 밀리면 상태
        // 조합 하나가 무한 루프의 입구가 된다.
        guard !SyntheticEventMarker.isMarked(event) else {
            return Unmanaged.passUnretained(event)
        }
        // 실제 사용자 키다 = 게시 중인 버스트의 잔여를 폐기한다.
        //
        // **마커 가드 뒤인 것이 계약이다** — 앞에 두면 우리가 게시한 합성 이벤트가 탭으로
        // 되돌아오며 자기 버스트를 끊는다(첫 청크 이후 전부 폐기).
        //
        // 결정(`.replace`)을 만드는 키만이 아니라 **모든** 사용자 키가 세운다. 단계 0이 실증한
        // 순서 역전은 버스트 중 `i`+`abc` 타이핑이 캐럿 도착 전에 흩어져 삽입되는 것이었고,
        // 그 `abc`는 passthrough라 replace만 보면 목표를 못 이룬다. 비용은 잠금 1회 + 증가
        // 1회로 콜백 경량 불변식 범위 안이다.
        executionAbort.invalidate()
        // 마스터 토글 off — 번역 전에 전부 통과 (off 의미론).
        guard isInterceptionEnabled else {
            return Unmanaged.passUnretained(event)
        }
        // 앱 게이트 — disable 앱에서는 VimAction이 존재하지 않는 것처럼 통과시킨다.
        // 엔진 진입 **전**이라 모드 상태는 자연히 동결된다: 리셋하지 않으므로 disable 앱에
        // 다녀와도 이전 모드 그대로다. 디스패치 시점에 막으면 엔진이 평소처럼 키를 삼키는데
        // 실행만 안 돼 "죽은 키"가 된다.
        guard !frontmostAppGate.isFrontmostAppDisabled else {
            return Unmanaged.passUnretained(event)
        }
        // 번역 불가는 무조건 통과 — 번역기 계약.
        guard let key = KeyTranslator.translate(event) else {
            return Unmanaged.passUnretained(event)
        }
        let output = engine.handle(key)
        // 등가 가드는 `updateMode` 안이다: @Observable은 등가 비교 없이 대입만으로 발화하므로,
        // 무조건 대입이면 Insert 타이핑 내내 매 keyDown마다 메뉴바 SwiftUI 무효화와
        // 인디케이터 트리거가 콜백 경로에서 돈다.
        updateMode(engine.mode)

        // 로그는 swallow/replace만 — passthrough(Insert 타이핑)까지 남기면 키로거가 된다.
        switch output.decision {
        case .passthrough:
            return Unmanaged.passUnretained(event)
        case .swallow:
            #if DEBUG
            Logger.eventTap.debug("swallow")
            #endif
            return nil
        case .replace:
            // 원본은 삼키고 actions는 게시 직렬 큐로 넘긴다 — 콜백은 큐에 넣기만 하고
            // `CGEvent` 생성·게시는 큐 위에서 어댑터가 한다 (콜백 경량 불변식).
            //
            // 로그는 요약 1건만: 카운트 반복으로 actions가 수천 개일 수 있어 콜백 내 다발
            // 로그는 탭 타임아웃을 유발한다. 어댑터의 "미지원 액션 스킵" 요약과 대조하면
            // 게이트·배선 문제와 매핑 문제를 가를 수 있어 배선 후에도 유지한다.
            #if DEBUG
            Logger.eventTap.debug(
                "replace ×\(output.actions.count, privacy: .public): \(String(describing: output.actions.first), privacy: .public)"
            )
            #endif
            // 계열·프로파일은 **여기서** 읽는다 — 콜백은 메인 격리라 캐시 읽기가 동기
            // 프로퍼티 접근·딕셔너리 조회뿐이고(콜백 경량 불변식), 그 값이 곧 키 입력
            // 시점의 스냅샷이다.
            //
            // bundleID는 지역에 묶어 프로파일 조회와 컨텍스트가 **같은 값**을 쓰게 한다 —
            // 두 번 읽으면 그 사이 앱 전환이 로그 라벨과 프로파일을 어긋나게 할 수 있다.
            let bundleID = frontmostAppGate.frontmostBundleID
            // provider 미주입(설정 계층이 없는 테스트)만 `.empty`다 — 프로덕션에서 프로파일
            // 파일이 없는 앱은 `ConfigStore`가 `.noProfile`로 답한다.
            let profile = profileProvider?(bundleID) ?? .empty
            // 전략은 **여기서 접는다** — 실행 계층은 `.auto`를 모른다. pid는 리졸버의 것을
            // 컨텍스트와 같은 값으로 쓴다 — 판정을 pid에 묶고 소비 시 같은 출처로 조회해야
            // 번들 ID(게이트)와 pid(리졸버)가 별개 옵저버라 생기는 앱 전환 어긋남 창이 닫힌다
            // (`20260813_auto-verdict-pid-lifetime-and-runtime-demotion.md`).
            let processID = focusedElement.observedProcessID
            let effective = effectiveStrategy(
                profile.strategy, verdict: axTrustProber.verdict(for: processID))
            dispatchActions(
                output.actions,
                DispatchContext(
                    family: focusedElement.family,
                    processID: processID, bundleID: bundleID,
                    profile: profile, effectiveStrategy: effective))
            // 트리거는 디스패치 **뒤**다 — 이 키는 방금 접은 판정(pending이면 keyboard)으로
            // 이미 나갔고, 프로브가 바꾸는 것은 다음 키부터다 (첫 몇 키의 keyboard 실행은
            // 결정된 수용 비용).
            axTrustProber.noteReplaceDispatch(
                processID: processID, bundleID: bundleID, declaredStrategy: profile.strategy)
            return nil
        }
    }
}

/// C 함수 포인터 콜백 — 프로젝트 기본 MainActor 격리를 벗어나야 하므로 명시적 nonisolated.
/// 탭 소스를 메인 런루프에 붙였으므로 항상 메인 스레드에서 실행된다 — `assumeIsolated`의 근거.
/// (런루프 선택이 바뀌면 이 가정부터 깨진다.)
private nonisolated func eventTapCallback(
    proxy: CGEventTapProxy,
    type: CGEventType,
    event: CGEvent,
    refcon: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    guard let refcon else { return Unmanaged.passUnretained(event) }
    let controller = Unmanaged<EventTapController>.fromOpaque(refcon).takeUnretainedValue()

    return MainActor.assumeIsolated { () -> Unmanaged<CGEvent>? in
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            // 키 이벤트가 아니라 아웃오브밴드 제어 통지 — 반환값은 시스템이 무시한다.
            // 재활성화만 하고, 이벤트가 흐르지 않음을 드러내려 nil 반환.
            controller.reenableAfterDisable(type: type)
            return nil
        case .keyDown:
            return controller.handleKeyDown(event)
        default:
            break
        }
        // flagsChanged 등 나머지는 무수정 통과 — modifier는 keyDown의 flags로 이미
        // 엔진에 전달되므로 flagsChanged를 엔진에 넣지 않는다.
        return Unmanaged.passUnretained(event)
    }
}
