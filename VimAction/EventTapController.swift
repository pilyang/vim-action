//
//  EventTapController.swift
//  VimAction
//

import AppKit
import ApplicationServices
import Carbon.HIToolbox  // Provides IsSecureEventInputEnabled() — removing it breaks the build (kVK_* key codes soon too).
import Observation
import os
import VimEngine

/// Owner of the single main CGEventTap. Feeds keyDown through `KeyTranslator` → `VimEngine` and applies
/// the engine's decision (pass-through / swallow / replace) to the event; synthetic events marked by
/// `ActionExecutor` pass through without reinterpretation. A replace's actions go to the serial post queue —
/// the callback only enqueues, and the adapter creates and posts `CGEvent`s on the queue.
@MainActor
@Observable
final class EventTapController {
    /// `nonisolated` — a pure value has no reason to inherit isolation, and if it did, even its `Equatable`
    /// conformance would be main-isolated, so the pure layers that handle the ladder as values
    /// (`MenuBarIndicator`, the indicator display check) could not even compare it.
    nonisolated enum Status: Equatable {
        /// Accessibility not granted — installation refused, per the invariant.
        case waitingForPermission
        /// Tap installed and healthy. Interception on/off is expressed by `isInterceptionEnabled`, not by this
        /// state — even if installed with off and the tap disabled, it is `.running` as long as the install is healthy.
        case running
        /// tapCreate failed for a reason other than permission, or the tap is unusable even after re-enabling.
        case failed
        /// Re-enabling did not take, and OS Secure Event Input (password entry and the like) was observed at
        /// the same time. A subdivision of `.failed`, not a separate cause — SEI suppresses only event *delivery*
        /// and does not block tap enabling (measured on macOS 26.5 —
        /// `20260726_secure-input-delivery-only-revive-first.md`).
        ///
        /// Why it is still split out: in this combination keys would not reach us anyway, so a display less
        /// alarming than "broken" is the honest one. The watchdog **keeps trying** to re-enable on every poll
        /// in this state too (it is not fighting SEI — enabling has nothing to do with SEI in the first place).
        case secureInput
        /// After termination cleanup.
        case stopped
    }

    private(set) var status: Status = .waitingForPermission

    /// Current mode — a copy of `engine.mode` after `handle`. Observed by the menu bar glyph.
    private(set) var mode: Mode = .insert

    /// Interception master toggle (persisted in UserDefaults). Off semantics: release the stream with
    /// `tapEnable(false)` (the port is kept) + reset the engine to Insert + a guard before translation in
    /// `handleKeyDown` (a second defense that passes everything through even if the tap is alive for some
    /// reason). That guard is not at the very top but **after** the marker guard — the marker is a
    /// state-independent invariant and precedes every state guard (the marker guard comment in
    /// `handleKeyDown`). While off, nothing revives the tap — the callback's `tapDisabledBy*` re-enable is
    /// gated too, and the only way back is the preemptive tapEnable in the on branch.
    ///
    /// The runtime SSOT is this property — defaults is a follower written by didSet, so an external
    /// `defaults write` while running is ignored until restart (the escape option has the same ownership model).
    var isInterceptionEnabled: Bool {
        didSet {
            // didSet fires even on an equal assignment — without the guard, engine recreation and tapEnable would run twice.
            guard oldValue != isInterceptionEnabled else { return }
            Self.persistInterceptionEnabled(isInterceptionEnabled, to: defaults)
            if isInterceptionEnabled {
                // Clear the kill switch latch — returning to on is the only place it is cleared. Missing it would
                // be a silent failure where callback and watchdog re-enables are held back forever after a kill switch.
                killSwitchRequested.withLock { $0 = false }
                // Off disables the tap, so this re-enable is the only way back
                // (without waiting for the watchdog's first poll).
                // Under TEST_HOST the port is always nil in this branch, so the log is the only means of
                // observation — a re-enable that did not happen must not be logged as a success.
                if tapPort != nil {
                    enableTapAndVerify(reason: "interception on")
                    startWatchdog()
                } else {
                    // No port = tapCreate failed (for a reason other than permission) or nothing is installed yet.
                    // The off→on toggle is the documented manual recovery path, so do not just log —
                    // actually retry the full install (without permission startIfPermitted settles on
                    // .waitingForPermission, on another failure on .failed).
                    Logger.eventTap.notice(
                        "Interception on — no tap port, retrying install (status=\(String(describing: self.status), privacy: .public))")
                    startIfPermitted()
                }
            } else {
                // Discard the burst being posted — if off only passed keys through and let output already
                // going out drain to the end, "I turned it off but the document keeps changing". It is just
                // a lock + increment, so it goes first.
                executionAbort.invalidate()
                resetEngine()
                // cancel before disabling — no new polls fire after this, so the only contention left is
                // a single in-flight handler.
                stopWatchdog()
                // off = release the stream. Passing through without disabling would still round-trip every key
                // through the main-thread callback, defeating the purpose of a safety switch for when the app misbehaves (stalls).
                if let port = tapPort {
                    CGEvent.tapEnable(tap: port, enable: false)
                    // An in-flight tick could revive the tap right after the disable above. Queuing the final
                    // disable *behind* the watchdog serial queue guarantees by queue order that "the last action is
                    // always disable" — applyWatchdogResult's off guard is a main hop and cannot close the race
                    // during a main stall, but this path closes it independently of main.
                    nonisolated(unsafe) let offPort = port
                    watchdogQueue.async { CGEvent.tapEnable(tap: offPort, enable: false) }
                }
                Logger.eventTap.info("Interception off — tap disabled, engine reset to Insert")
            }
        }
    }

    /// Normal-mode escape option (persisted in UserDefaults). Same ownership model as the interception
    /// toggle — the runtime SSOT is this property, and didSet handles both saving and engine injection, so the
    /// UI and engine behavior cannot disagree. An external `defaults write` while running is ignored until restart.
    var isNormalModeEscapeEnabled: Bool {
        didSet {
            guard oldValue != isNormalModeEscapeEnabled else { return }
            defaults.set(
                isNormalModeEscapeEnabled, forKey: PreferenceKeys.normalModeEscapeEnabled)
            updateConfiguration(
                makeConfiguration(normalModeEscapeEnabled: isNormalModeEscapeEnabled))
        }
    }

    /// Engine ownership — not observed by the UI. Recreated via `updateConfiguration` on config changes.
    @ObservationIgnored private var engine: VimEngine
    @ObservationIgnored private var configuration: VimEngine.Configuration
    /// `nonisolated` for one reason, the kill switch path — `triggerKillSwitch`, firing during a main stall,
    /// must persist off without waiting for a hop (see the `persistInterceptionEnabled` comment).
    ///
    /// Why `(unsafe)` is needed: `UserDefaults` is not marked `Sendable` in the SDK. It is in fact a documented
    /// thread-safe type (the same kind of grounds as `TapPortBox`'s strong capture of CFMachPort), so this
    /// asserts a fact the compiler does not have.
    @ObservationIgnored private nonisolated(unsafe) let defaults: UserDefaults

    /// The single persistence point for the interception toggle. didSet is still the owner; only the kill
    /// switch path calls this directly as an exception — off must be saved even when main is frozen and the
    /// hop never lands, so a relaunch does not return the user to the same state. If the kill path writes
    /// first, the late hop's didSet just rewrites the same value idempotently.
    private nonisolated static func persistInterceptionEnabled(
        _ enabled: Bool, to defaults: UserDefaults
    ) {
        defaults.set(enabled, forKey: PreferenceKeys.interceptionEnabled)
    }

    /// App-level gate — in a disabled app, the original key passes through **before** the engine.
    /// The callback only reads the cache; the app activation notification updates it (the lightweight-callback invariant).
    @ObservationIgnored private let frontmostAppGate: FrontmostAppGate

    /// Element-level resolver — caches whether the focused element is text. It sits beside the app gate under
    /// the same rule: **the callback only reads the cache**, and notifications (app activation, `AXObserver`) update it.
    ///
    /// The difference is that it is a **dispatch payload**, not a gate — the app gate passes keys through before
    /// the engine, while the element family is used only for whether the adapter filters the engine's actions.
    @ObservationIgnored private let focusedElement: FocusedElementResolver

    /// The auto strategy probe collaborator — beside the gate and the resolver under the same rule: **the
    /// callback only reads the verdict cache** (one dictionary lookup), and all the probe's AX contact happens on
    /// a dedicated queue. The one other thing the callback does is the trigger signal after a `.replace` dispatch
    /// (`noteReplaceDispatch` — flag bookkeeping + enqueue only) (`20260813_auto-verdict-pid-lifetime-and-runtime-demotion.md`).
    @ObservationIgnored private let axTrustProber: AXTrustProber

    /// The only exit for execution sequences. The default (`keyboardActionSink`) captures the serial post
    /// queue and `KeyboardAdapter`, so the queue lives as long as this property (= the controller).
    ///
    /// It is a closure for the same reason as `ActionExecutor.postEvent` — tests replace it with a synchronous
    /// collector to assert the wiring without a queue hop, and no real keys are injected into the machine.
    ///
    /// Carrying the context (family, profile) as an argument is the contract — it must be the **value at key
    /// input time** read in the callback (main); if the post queue read the cache later, filtering would follow
    /// whatever focus or app had moved in between.
    ///
    /// **It is `lazy` because of the failure report path** — the production sink must hand the adapter a
    /// closure that comes back to `self` (the controller's `reportExecutionFailure`), but a stored property's
    /// initializer runs before class phase 1 ends and cannot capture `self`. lazy defers it to first access
    /// (= `handleKeyDown`, main-isolated), removing that constraint. The injected value lives in `injectedDispatchActions`.
    @ObservationIgnored private lazy var dispatchActions:
        @Sendable ([VimAction], DispatchContext) -> Void = injectedDispatchActions
        ?? Self.keyboardActionSink(
            abort: executionAbort,
            reportFailure: { [weak self] failedAt in
                // The counter is used only inside the controller's MainActor isolation — keep the hop, and
                // capture **only the time** on the post queue to send along (the false trip in the `AXWriteEffects.apply` comment).
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { self?.reportExecutionFailure(at: failedAt) }
                }
            },
            reportAutoAXUnavailable: { [weak self] processID, bundleID, failedAt in
                // The demotion counter and the verdict cache are the prober's MainActor contract — same shape as
                // `reportFailure`, just adding the hop; time, pid and bundle ID arrive captured on the post queue.
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        self?.axTrustProber.noteAutoAXUnavailable(
                            processID: processID, bundleID: bundleID, at: failedAt)
                    }
                }
            })

    /// Injected sink — when `nil`, the lazy above builds the production one.
    @ObservationIgnored private let injectedDispatchActions:
        (@Sendable ([VimAction], DispatchContext) -> Void)?

    /// Frontmost app bundle id → the profile used for execution. `AppState` injects the `ConfigStore` lookup —
    /// the controller does not know the config layer (one-way dependency, like the gate and the resolver).
    /// It is called in one place, `handleKeyDown` (main), and is only a dictionary read (the lightweight-callback invariant).
    /// `nil` = no profile (`.empty`) — the default for tests and previews that come up without config wiring.
    @ObservationIgnored private let profileProvider: ((String?) -> ResolvedProfile)?

    /// Production execution path: calls `KeyboardAdapter` on the serial post queue.
    ///
    /// **Calling the adapter inside the queue is the contract** — `CGEvent` is non-`Sendable`, so creation and
    /// posting must share a context (so no value crosses isolation in the first place). The queue being serial
    /// is also the contract: if the keystroke order of several key inputs got mixed, the caret would go astray.
    ///
    /// Why the sink closure holds the queue rather than a `private let` on the controller: wiring tests plug
    /// in a synchronous collector through the same seam as `ActionExecutor(postEvent:)` and assert immediately —
    /// the existence of the queue hop is left to real-device checks anyway.
    ///
    /// This queue is also the context for the dispatch path's **AX reads**: the adapter reads around the caret
    /// per action with `context.processID` (lazily), so the callback and main stay free of AX contact, and
    /// Notion's 7–16 ms-per-key `selectedRange` stays inside this burst.
    ///
    /// It is a no-op under unit tests — TEST_HOST is the app process, so left alone, tests that produce
    /// `.replace` would inject real arrow keys into the developer's machine (the same rule as the XCTest guard
    /// in `startIfPermitted`). Tests that observe the wiring inject their own sink explicitly.
    ///
    /// Only the generation travels through the latch here, and **`dispatchActions`'s signature is unchanged** —
    /// aborting is the execution layer's concern, so the controller has no reason to carry generations around.
    ///
    /// `reportFailure` is the channel through which the adapter sends AX write failures back — **it takes the
    /// failure time as an argument** (captured on the post queue). The controller's counter is a MainActor
    /// contract, so the closure side takes the hop, and this sink only plugs it into the adapter.
    ///
    /// `reportAutoAXUnavailable` is the channel through which an auto-originated `.axUnavailable` goes back to
    /// the prober's runtime demotion entry point — the rules for time (captured on the post queue) and the hop
    /// are the same as `reportFailure`; only the landing point is `axTrustProber` instead of the controller counter.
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
            // `beginRun` must be **outside the queue** (on the tap callback thread) — inside the queue, the
            // generation would go up only after the running burst finished, cutting nothing. The cost is one lock +
            // one increment, which keeps the lightweight-callback invariant.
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

    /// Execution failure burst detector — `reportExecutionFailure` is its only consumer.
    @ObservationIgnored private var failureBurst = FailureBurstCounter()

    /// Main tap port. Stored in a locked box — the kill tap's dedicated thread reads the same port in
    /// `triggerKillSwitch` to disable it at once (main isolation is unreachable during a stall).
    /// A separate mirror could let the two states disagree, so the single box is the SSOT.
    @ObservationIgnored private nonisolated let tapPortBox = TapPortBox()
    private var tapPort: CFMachPort? {
        get { tapPortBox.get() }
        set { tapPortBox.set(newValue) }
    }

    /// Kill switch request latch — set by the kill tap thread, cleared by returning the toggle to on.
    ///
    /// Same role as the toggle guards in `reenableAfterDisable` and the watchdog tick, but those guards become
    /// true only **after firing step ②'s main hop lands**. The moment the kill thread disables the tap, the OS
    /// sends the main callback a `tapDisabledBy*` notification, so the notification arrives before the hop and
    /// the tap just disabled comes back to life (confirmed in real-device logs). The latch closes that window
    /// outside main isolation — the invariant is "while the latch is set, nothing revives the tap".
    @ObservationIgnored private nonisolated let killSwitchRequested =
        OSAllocatedUnfairLock(initialState: false)

    /// Latch state. Reading is open for test verification — a missed clear is the silent failure "re-enable
    /// held back forever after a kill switch", so it is pinned as a contract.
    nonisolated var isKillSwitchRequested: Bool { killSwitchRequested.withLock { $0 } }

    /// Execution abort latch — the signal that cuts a burst being posted. All three setters (new user input,
    /// master toggle off, kill switch) meet here, and the only consumer is the adapter on the post queue.
    ///
    /// The point is that the controller owns it — in the wiring where the sink closure alone owned the queue,
    /// the controller had no cancel handle and the kill switch could not stop in-flight work (measured in
    /// step 0). Now the controller and the sink share the same latch.
    ///
    /// It is internal for the same reason as `isKillSwitchRequested` — a missing invalidation point is a silent
    /// failure, so tests observe the generation directly to pin it as a contract.
    @ObservationIgnored nonisolated let executionAbort: ExecutionAbortLatch

    @ObservationIgnored private var runLoopSource: CFRunLoopSource?
    @ObservationIgnored private var terminationObserver: NSObjectProtocol?

    /// Called every time a main tap install succeeds — `AppState` hooks the kill tap install (retry) here.
    /// The controller does not know the kill tap exists (the dependency stays one-way).
    ///
    /// **Calling it after the install is the contract**: on the session fallback path both taps are
    /// head-inserted at the same location and the later one receives first, so the kill tap must always go in
    /// *after* the main tap. This hook guarantees that order structurally — relying only on bootstrap's call
    /// order would flip the order on the reinstall path after an install failure.
    @ObservationIgnored var onTapInstalled: (() -> Void)?

    /// Called every time the mode actually changes — the trigger for the on-screen indicator. `mode` is
    /// `@Observable`, so SwiftUI updates on its own, but the overlay is a collaborator, not a view, and needs a
    /// hook to push it (the same wiring as `onTapInstalled`).
    ///
    /// **Called in the tap callback's synchronous section** — the hook only enqueues, and AX and window work
    /// must be pushed after it (the lightweight-callback invariant).
    @ObservationIgnored var onModeChange: (() -> Void)?

    /// The pid source for the indicator's geometry reads. **The same source as the dispatch path
    /// (`DispatchContext.processID`)** — the app the resolver is observing, not the frontmost gate
    /// (`FrontmostAppGate`), so the element the overlay targets and the element keys actually go to cannot diverge.
    var observedProcessID: pid_t? { focusedElement.observedProcessID }

    /// Pass-through for the indicator's re-anchor hook — the resolver reports focus, app and window changes. The
    /// point is to forward it without stored state (the same shape as `observedProcessID`): the controller owns
    /// the resolver and `AppState` sees only the controller, so there is no reason to expose the resolver or hold
    /// two copies of the hook for one piece of wiring.
    var onFocusGeometryChanged: (() -> Void)? {
        get { focusedElement.onFocusGeometryChanged }
        set { focusedElement.onFocusGeometryChanged = newValue }
    }

    /// Tap watchdog — periodically polls in the background whether the tap is enabled, to cover the failure mode
    /// the callback re-enable cannot (on a full stop or long stall the `tapDisabledBy*` notification itself is lost).
    /// Recovery happens after the stop or stall is lifted — re-enabling is held back *during* a stall (the stall gate).
    @ObservationIgnored private var watchdogTimer: DispatchSourceTimer?
    @ObservationIgnored private let watchdogQueue =
        DispatchQueue(label: "dev.pilyang.VimAction.tapWatchdog", qos: .utility)
    /// The stall gate's signal: true if the previous tick's status hop has not been consumed on main yet.
    /// Set by the background tick, cleared by the main hop — the lock is for visibility and atomicity across the two threads.
    @ObservationIgnored private nonisolated let watchdogHopPending =
        OSAllocatedUnfairLock(initialState: false)

    /// The four injections from `defaults` to `dispatchActions` are all for tests. With `.standard` for
    /// `defaults`, values persisted on the real device leak in, since TEST_HOST is the app process. The other
    /// three already have default factories that are harmless under XCTest (no real frontmost app lookup /
    /// no AX or notification subscription / posting is a no-op), but tests that **verify the behavior** of the
    /// gate, the resolver or the wiring put their own in here.
    ///
    /// `profileProvider` is also a production injection point — `AppState` hooks up the `ConfigStore` lookup
    /// (the same wiring as injecting the gate instance alongside).
    ///
    /// The defaults are `nil` because of isolation — default argument expressions are evaluated in a
    /// nonisolated context, so `@MainActor` factories cannot go there. `nil` = "use the production default".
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
        // Building the production sink is deferred to `dispatchActions` (lazy) — the failure report closure
        // must capture `self`, and we are still in phase 1 here.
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

    /// Injects a config change — the engine is recreated, so the mode resets to Insert (accepted, since the
    /// user is changing settings). The only call path is the setting property's didSet — injecting around the property breaks the SSOT.
    private func updateConfiguration(_ configuration: VimEngine.Configuration) {
        self.configuration = configuration
        resetEngine()
        // A user-visible transition (mode reset + behavior change) — without a log it is indistinguishable from an "engine bug".
        Logger.eventTap.info(
            "Engine recreated — config injected (escapeModifiers=\(String(describing: configuration.normalModeEscapeModifiers), privacy: .public)), mode reset to Insert")
    }

    private func resetEngine() {
        engine = VimEngine(configuration: configuration)
        updateMode(.insert)
    }

    /// **The only place** `mode` is assigned. With the equality guard gathered here, `@Observable` over-firing
    /// (invalidating the menu bar on every keyDown while typing in Insert) and indicator over-firing share one
    /// check — with split assignment points, fixing only one side would still compile.
    private func updateMode(_ newMode: Mode) {
        guard mode != newMode else { return }
        mode = newMode
        onModeChange?()
    }

    /// Installs the tap only when Accessibility is granted (no permission means no install — an invariant).
    func startIfPermitted() {
        // A unit test (TEST_HOST = the app process) taking this path would install a live tap —
        // off→on toggle tests reach here through didSet, so the same guard as bootstrap is needed.
        guard !isRunningUnderXCTest() else { return }
        guard tapPort == nil else { return }
        // Finish the execution sink's lazy initialization **here** — if the first access were `handleKeyDown`,
        // creating the post queue and allocating the adapter would land in the tap callback's synchronous section
        // (the lightweight-callback invariant). The tap is not installed yet, so no key can come in meanwhile.
        _ = dispatchActions
        guard AXIsProcessTrusted() else {
            status = .waitingForPermission
            Logger.eventTap.info("Accessibility not granted — tap install held back")
            return
        }

        let mask: CGEventMask =
            (CGEventMask(1) << CGEventType.keyDown.rawValue) |
            (CGEventMask(1) << CGEventType.flagsChanged.rawValue)

        // refcon assumption: AppState holds self for the app's lifetime, and stop() invalidates it before release.
        guard let port = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: eventTapCallback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else {
            status = .failed
            Logger.eventTap.fault("CGEvent.tapCreate failed — suspect a cause other than permission")
            return
        }
        tapPort = port

        // Attach to the main run loop — a dedicated CFRunLoop thread was rejected after review. The tap's survival
        // is protected by the lightweight-callback invariant, not by thread placement
        // (`20260725_tap-main-runloop-and-callback-light.md` — the conditions for revisiting are there too).
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0)
        runLoopSource = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        Logger.eventTap.info(
            "Tap installed (secureInput=\(IsSecureEventInputEnabled()), interception=\(self.isInterceptionEnabled))")
        // Honor off semantics at install time too — when booting with a persisted off, or when the permission is
        // granted later and this path runs late, an unconditional enable would keep the tap alive while off and
        // round-trip keys through the main-thread callback (same rule as didSet's off branch: keep the port, disable the tap).
        if isInterceptionEnabled {
            // Go .running only after verifying the enable succeeded — stamping .running without verification
            // (e.g. secure input at install time) would let the UI pretend to be active while the tap is dead.
            enableTapAndVerify(reason: "tap install")
            // Start even if verification failed (.failed) — automatic recheck of transient failures (continuous polling)
            // is the watchdog's job, so the gating is "tap installed && toggle on", not status.
            startWatchdog()
        } else {
            CGEvent.tapEnable(tap: port, enable: false)
            // Tap install and health are fine — interception off is expressed by the toggle, not status.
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

        // The kill tap (re)install must be here — the order contract holds only **after** the main tap is inserted.
        // Kill tap installation is idempotent (its own install guard), so it is a no-op if already alive and
        // actually retries only when creation failed at bootstrap.
        onTapInstalled?()
    }

    /// Tap cleanup: stop the watchdog → disable → remove the run loop source → invalidate the port. Called at app termination.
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
        Logger.eventTap.info("Tap removed")
    }

    /// Re-enables the tap when the system disabled it (timeout / user input).
    ///
    /// The return value is "was a re-enable **attempted**" (not whether it succeeded) — internal for the same
    /// reason as `applyWatchdogResult`: whether the two guards actually trip cannot be observed through status
    /// under TEST_HOST, where the port is always nil (enableTapAndVerify is a no-op even without the guards), so
    /// this value is the only means of observation. The production caller (`eventTapCallback`) ignores it.
    @discardableResult
    func reenableAfterDisable(type: CGEventType) -> Bool {
        // Do not revive a tap the kill switch turned off — the toggle guard below becomes true only when firing
        // step ②'s main hop lands, and the OS notification about our disabling arrives before that.
        guard !isKillSwitchRequested else {
            Logger.eventTap.notice(
                "Kill switch requested — tap re-enable held back (\(Self.disableReasonName(type), privacy: .public))")
            return false
        }
        // Do not revive while off — off disables the tap, so re-enabling here would undo the safety mechanism
        // (an in-flight notification from just before the disable hits this guard).
        guard isInterceptionEnabled else { return false }
        enableTapAndVerify(reason: "tap disable notification (\(Self.disableReasonName(type)))")
        return true
    }

    /// Human-readable name of a `tapDisabledBy*` notification — the raw values are 0xFFFFFFFE/0xFFFFFFFF,
    /// unreadable in a log.
    private nonisolated static func disableReasonName(_ type: CGEventType) -> String {
        switch type {
        case .tapDisabledByTimeout: "timeout"
        case .tapDisabledByUserInput: "userInput"
        default: "type=\(type.rawValue)"
        }
    }

    /// The tapEnable(true) → tapIsEnabled verification pair — CGEvent is a thread-safe C API, so main
    /// (`enableTapAndVerify`) and the watchdog's background tick share it. Any change to the enable sequence,
    /// such as retries or delays, must be made here — the single point that keeps the two recovery paths aligned.
    /// Status is applied separately in each one's own isolation.
    private nonisolated static func enableAndCheck(_ port: CFMachPort) -> Bool {
        CGEvent.tapEnable(tap: port, enable: true)
        return CGEvent.tapIsEnabled(tap: port)
    }

    /// The single point for tapEnable(true) → tapIsEnabled verification → status transition. Shared by three
    /// paths: returning to on, install and system re-enable — tapEnable alone without verification would show a
    /// tap that is actually dead as .running (a UI lie). `.running` means "tap installed and healthy";
    /// interception on/off is expressed separately by `isInterceptionEnabled`.
    ///
    /// Automatic recheck (retry after a transient failure) is the watchdog's job — this only makes the honest
    /// state transition, and recovery after failure comes from a toggle off→on retry (or the watchdog).
    ///
    /// The watchdog runs on a background queue and cannot reuse this @MainActor helper as is — it shares only
    /// the CGEvent pair (`enableAndCheck`), and `applyWatchdogResult` applies status after the hop.
    @discardableResult
    private func enableTapAndVerify(reason: String) -> Bool {
        guard let port = tapPort else { return false }
        let live = Self.enableAndCheck(port)
        if live {
            // Equality guard — @Observable fires even on equal assignments, so this prevents over-firing on repeated success.
            if status != .running { status = .running }
            Logger.eventTap.info("\(reason, privacy: .public) — tap re-enabled")
        } else if IsSecureEventInputEnabled() {
            // Enabling **was already attempted and failed**. SEI is not the cause of that failure (SEI only
            // suppresses delivery — see the watchdogTick comment); it is merely a state observed at the same time.
            // Why it is still split from `.failed`: in this combination keys would not reach us anyway, so a display
            // less alarming than "broken" is the honest one. Recovery is the watchdog's job.
            if status != .secureInput { status = .secureInput }
            Logger.eventTap.info(
                "\(reason, privacy: .public) — tapEnable failed, Secure Input observed at the same time")
        } else {
            // Equality guard on the failure branch too — repeated tapDisabledBy* failures can cycle through the callback path.
            if status != .failed { status = .failed }
            Logger.eventTap.error("\(reason, privacy: .public) — tap still disabled after tapEnable (interception unavailable)")
        }
        return live
    }

    /// Starts the watchdog — gated on "tap installed && toggle on" (status-independent — it must run even in
    /// .failed so a transient failure is rechecked automatically on the next poll).
    ///
    /// Purpose: for a tap the OS turned off during a full stop or long stall, the `tapDisabledBy*` notification is
    /// lost and the callback re-enable cannot revive it — polling detects and recovers a tap left dead *even after
    /// the stop is lifted*. Recovery *during* a stall is not the goal: the tap source is on the main run loop, so a
    /// tap revived mid-stall cannot process keys (see the handler's stall gate comment).
    ///
    /// Core invariant: polling and re-enabling call `tapIsEnabled`/`tapEnable` directly on a dedicated background
    /// queue — right after waking from a SIGSTOP-style full stop, the first tick must be able to recover and log at
    /// once, regardless of main queue backlog. Only applying status takes a main.async hop
    /// (polling does not wait for main).
    ///
    /// Measured (2026-07-13): keys typed during SIGSTOP → the OS disables the tap on timeout, but
    /// `tapDisabledByTimeout` cannot be delivered to the stopped process and is lost, and is not resent after
    /// SIGCONT either. So SIGSTOP cannot verify the callback re-enable path
    /// (it takes a delay, not a stop).
    private func startWatchdog() {
        guard watchdogTimer == nil, isInterceptionEnabled, let tapPort else { return }
        // Strong capture of CFMachPort — it is the target of a thread-safe C API, so background calls are safe, and
        // a late call after stop() invalidates it is a harmless no-op (a weak reference or re-fetching on every poll
        // would instead create nil races and isolation violations).
        nonisolated(unsafe) let port = tapPort
        let timer = DispatchSource.makeTimerSource(queue: watchdogQueue)
        timer.schedule(
            deadline: .now() + .seconds(2), repeating: .seconds(2), leeway: .milliseconds(500))
        // [weak self]: if the handler held self, the self→timer→handler→self cycle would depend on cancel alone —
        // the moment a release path without stop() appeared, a zombie watchdog would revive the tap every 2 seconds,
        // the worst kind of leak, so the cycle is not allowed at all. CGEvent calls use only the separately strongly
        // captured port, so switching to weak costs nothing functionally.
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            // Stall gate: the previous hop has not been consumed on main yet = main is backed up (stalled) by
            // ≥1 polling period. Skip the whole tick then —
            // ① Hold back the re-enable: the tap source is on the main run loop, so a tap revived mid-stall holds
            //    keys for ~1 s each without processing them and gets turned off by the OS again (repeating only
            //    typing lag every 2 seconds while fighting the OS protection). A disabled tap passes keys through at
            //    once, so leaving it during a stall is the right degrade.
            // ② Do not enqueue a hop: keeps hops from piling onto the main queue at one per 2 s during a long stall
            //    (at most 1 pending). Recovery comes from stall cleared → hop drained → next tick (≤2 s).
            // Premise: the tap source is on the main run loop. If the tap moves to a dedicated thread (a condition
            // for revisiting the tap run loop decision), reconsider this gate.
            guard !watchdogHopPending.withLock({ $0 }) else { return }
            // Kill switch gate: this tick calls enableAndCheck without a toggle guard (applying the toggle is
            // didSet's stopWatchdog job, which comes after a main hop), so an in-flight tick right after firing could
            // revive the tap just turned off — closed with the same latch as the callback path.
            // All latch checks live in watchdogTick (3 points: entry, right before re-enable, after observation).
            guard let observation = Self.watchdogTick(
                isKillRequested: { self.isKillSwitchRequested },
                isEnabled: { CGEvent.tapIsEnabled(tap: port) },
                enableAndVerify: { Self.enableAndCheck(port) },
                isSecureInput: { IsSecureEventInputEnabled() }
            ) else { return }
            if observation == .recovered {
                // Only the success log is written directly in the background — a rare event that cannot spam, and it
                // must be recorded at once even during a main stall for recovery to be observable. The failure log is one
                // entry behind the main transition guard (logging every attempt would flood at one per 2 s during a long outage).
                Logger.eventTap.info("Watchdog — recovered disabled tap")
            }
            // A hop on every poll: hopping only when a disabled tap is detected would never fix a stale latch of
            // "the tap is alive but status is .failed". Always passing the observation along makes status↔reality
            // converge within ≤2 s, and the equality guards absorb over-firing.
            //
            // The hop is main.async — an unstructured Task has no FIFO guarantee for main actor execution order, so
            // if the tap flaps, a stale dead hop could overwrite the latest one. The GCD main queue is FIFO, so this
            // class of bug does not exist (together with the stall gate's ≤1 pending, hop ordering is sealed twice).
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
        // cancel does not wait for an in-flight handler — the remaining race is absorbed by the strong capture
        // (memory safety) and by the serial queue's final disable + applyWatchdogResult's guard (semantics).
        watchdogTimer?.cancel()
        watchdogTimer = nil
    }

    /// Observation result of a watchdog tick — produced by the background tick, consumed by `applyWatchdogResult`.
    enum WatchdogObservation: Equatable {
        /// The tap is already enabled — no re-enable attempted.
        case live
        /// A disabled tap was revived by re-enabling.
        case recovered
        /// Still disabled after re-enabling — interception unavailable.
        case dead
        /// Still disabled after re-enabling, with Secure Event Input observed at the time — a display distinction
        /// of `.dead`, not a cause (the re-enable was already attempted; see the `watchdogTick` comment).
        case secureInput
    }

    /// The watchdog tick's decision logic — a pure function with its CGEvent dependencies injected as closures.
    /// The live tap path is unreachable in CI because the TEST_HOST port is always nil, so only the decision is
    /// split out and unit-tested (timer scheduling and live tap coupling are left to real-device GREEN).
    /// The production injection is the `startWatchdog` handler.
    ///
    /// Secure Input is **no ground for holding back a re-enable**. SEI suppresses only event *delivery*; it neither
    /// blocks enabling a tap nor turns off an enabled one (measured on macOS 26.5: tapCreate, tapEnable and
    /// tapIsEnabled all work during SEI). So if the tap is off when we get here, the cause is a real failure such
    /// as a timeout, not SEI, and skipping the revival would **refuse to recover a truly dead tap**.
    ///
    /// Hence the order "revive first, SEI after" — the SEI check is used **only after the revival failed**, to
    /// separate the display of a failure (.dead) from a protected state (.secureInput) (not to judge the cause).
    ///
    /// The kill switch latch is checked here too — `isKillRequested` is **re-read every time**. The kill thread sets
    /// the latch, so it can be set **while** the tick runs, and reading it only once would revive, through that
    /// window, a tap the kill switch just turned off. nil = "no observation, do nothing" — while the latch is set,
    /// the tick neither revives nor passes along an observation (passing it would make main stamp a false status).
    nonisolated static func watchdogTick(
        isKillRequested: () -> Bool,
        isEnabled: () -> Bool,
        enableAndVerify: () -> Bool,
        isSecureInput: () -> Bool
    ) -> WatchdogObservation? {
        // ① Entry: if the latch is already set, neither touch nor observe the tap.
        guard !isKillRequested() else { return nil }
        let observation: WatchdogObservation
        if isEnabled() {
            observation = .live
        } else {
            // ② Right before re-enabling: if the latch was set between ① and here, do not revive.
            guard !isKillRequested() else { return nil }
            if enableAndVerify() {
                observation = .recovered
            } else {
                // Look at SEI only after failing to revive — not to block the re-enable but to separate the
                // display (see the comment above: SEI suppresses delivery, not enabling).
                observation = isSecureInput() ? .secureInput : .dead
            }
        }
        // ③ After observing: if the latch was set during observation, discard the value entirely (as ① would have).
        return isKillRequested() ? nil : observation
    }

    /// Applies a watchdog observation to status on the main side — the 4th consumer of the same transition rules
    /// as `enableTapAndVerify` (live→.running / dead→.failed). A pure path independent of tap installation, so it
    /// is internal — the contract under which ignoring late hops and the off guard are unit-tested.
    func applyWatchdogResult(_ observation: WatchdogObservation) {
        // Self-healing for the toggle-off race: an in-flight poll from just before off may have revived the tap.
        // The serial queue's final disable closes it first; this guard keeps a late hop from polluting status +
        // reverts it as a second defense.
        guard isInterceptionEnabled else {
            if let tapPort { CGEvent.tapEnable(tap: tapPort, enable: false) }
            return
        }
        // Ignore late hops after stop() or before install — do not pollute status when there is no tap.
        guard tapPort != nil else { return }
        switch observation {
        case .live, .recovered:
            if status != .running { status = .running }
        case .secureInput:
            if status != .secureInput {
                status = .secureInput
                Logger.eventTap.info("Watchdog — re-enable failed, Secure Input observed at the same time")
            }
        case .dead:
            if status != .failed {
                status = .failed
                Logger.eventTap.error("Watchdog — tap still disabled after tapEnable (interception unavailable)")
            }
        }
    }

    /// Reports one execution failure — on a burst (default 5 in 1 second), interception turns off automatically.
    ///
    /// At M1 there are no callers: the engine does not throw and there is no adapter yet, so there is no source
    /// of errors to report. When the execution layer (the Keyboard adapter) arrives, its failure points gather
    /// here — do not create a new off path then.
    ///
    /// Off is just the assignment `isInterceptionEnabled = false` — the didSet of the existing soft-off path
    /// already handles engine Insert reset, watchdog stop, tap disable, race sealing, persistence and the menu
    /// bar update. The user notification is likewise just the menu bar glyph change that path produces + the log
    /// below (no new notification framework or permission is brought in).
    ///
    /// `now` is injected for tests — production uses `systemUptime` (monotonic, so system clock adjustments
    /// do not affect it).
    func reportExecutionFailure(at now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        // If already off, counting still matters (the window keeps rolling), but there is nothing to turn off or report.
        guard failureBurst.record(at: now), isInterceptionEnabled else { return }
        Logger.eventTap.fault("Execution failure burst detected — interception turned off automatically")
        isInterceptionEnabled = false
    }

    /// Fires the safety shortcut — called **on the kill tap's dedicated thread**. The effect has two layers.
    ///
    /// ① Release the stream at once, regardless of main stalls. Not new off "semantics" but an early run of the
    ///    disable that ② repeats idempotently — this one line runs even when main is frozen.
    /// ② Everything else (engine Insert reset, watchdog stop, race sealing, persistence, menu bar glyph) is
    ///    delegated to the existing soft off's didSet. The same rule as `reportExecutionFailure` — no dedicated
    ///    path for automatic/external off.
    ///
    /// What keeps ① from being undone is the `killSwitchRequested` latch — until the hop lands, the callback's and
    /// watchdog's toggle guards still see on, and without the latch they would revive the tap we just turned off.
    /// The last defense is didSet's off branch, "the final disable behind the watchdog serial queue".
    /// The return value is "did this call perform the kill" — re-firing within the same episode (firing until the
    /// toggle returns to on) is a no-op and returns `false`. Autorepeat combos come down the firing path too
    /// (see the `KillSwitchTap.shouldSwallow` comment), so this one-time behavior keeps the fault log, hops and
    /// persistence from flooding.
    @discardableResult
    nonisolated func triggerKillSwitch() -> Bool {
        // The execution abort latch comes first — "firing is instant, but events already posted drain to the end"
        // was the kill switch limitation proven in step 0, and this one line closes that window. It is just a lock +
        // increment, so no step below waits on it. It is **before** the dedupe and unconditional — even on re-firing
        // it keeps cutting bursts being posted.
        executionAbort.invalidate()
        // The latch must come **before** the disable — reversed, a disable notification arriving in between would be
        // judged without the latch and the tap would come back. It is test-and-set for the one-time behavior above.
        let alreadyRequested = killSwitchRequested.withLock { requested -> Bool in
            let was = requested
            requested = true
            return was
        }
        guard !alreadyRequested else { return false }
        if let port = tapPortBox.get() {
            CGEvent.tapEnable(tap: port, enable: false)
        }
        Logger.eventTap.fault("Kill switch fired — main tap disabled immediately")
        // The hop is main.async — it needs the FIFO guarantee for the same reason as the watchdog hop.
        DispatchQueue.main.async {
            MainActor.assumeIsolated { self.isInterceptionEnabled = false }
        }
        // ③ Persist once more, **independently** of the hop. If main is frozen the hop above never lands, and the only
        // way out of that state is a force quit — left to the hop alone, the relaunch's init would read on again and
        // return the user to the same state. If the hop lands normally, didSet just rewrites the same value
        // idempotently, so nothing diverges (didSet is still the owner of persistence — they share the same function).
        //
        // **Being last is the contract**: only this call is an XPC out to cfprefsd, so it is the only one that can
        // block. The latch, disable, log and hop before it never wait on it.
        Self.persistInterceptionEnabled(false, to: defaults)
        return true
    }

    /// Translates one keyDown into an engine decision and applies it. A pure path independent of tap installation,
    /// so it is internal — the contract under which it is unit-tested with synthetic CGEvent sequences.
    func handleKeyDown(_ event: CGEvent) -> Unmanaged<CGEvent>? {
        // A synthetic event we posted — passes through at once, without translation or engine reinterpretation.
        // It precedes every guard: "never reinterpret our own output" is an invariant independent of app state
        // (the toggle included), so it must be checked before any state combination. Pushed further down, a single
        // state combination would become the entrance to an infinite loop.
        guard !SyntheticEventMarker.isMarked(event) else {
            return Unmanaged.passUnretained(event)
        }
        // A real user key = discard the rest of the burst being posted.
        //
        // **Being after the marker guard is the contract** — placed before it, synthetic events we posted would come
        // back through the tap and cut their own burst (everything after the first chunk discarded).
        //
        // **Every** user key sets it, not only keys that produce a decision (`.replace`). The order inversion proven in
        // step 0 was `i`+`abc` typed during a burst getting scattered and inserted before the caret arrived, and that
        // `abc` is passthrough, so looking only at replace would miss the goal. The cost is one lock + one increment,
        // within the lightweight-callback invariant.
        executionAbort.invalidate()
        // Master toggle off — pass everything through before translation (off semantics).
        guard isInterceptionEnabled else {
            return Unmanaged.passUnretained(event)
        }
        // App gate — in a disabled app, pass through as if VimAction did not exist.
        // It is **before** the engine, so the mode state is naturally frozen: with no reset, the previous mode is
        // still there after visiting a disabled app. Blocking at dispatch time would let the engine swallow keys
        // as usual with nothing executed — "dead keys".
        guard !frontmostAppGate.isFrontmostAppDisabled else {
            return Unmanaged.passUnretained(event)
        }
        // Untranslatable keys always pass through — the translator's contract.
        guard let key = KeyTranslator.translate(event) else {
            return Unmanaged.passUnretained(event)
        }
        let output = engine.handle(key)
        // The equality guard is inside `updateMode`: @Observable fires on assignment alone, without an equality check,
        // so an unconditional assignment would run menu bar SwiftUI invalidation and the indicator trigger on the
        // callback path for every keyDown while typing in Insert.
        updateMode(engine.mode)

        // Log only swallow/replace — logging passthrough (Insert typing) too would make it a keylogger.
        switch output.decision {
        case .passthrough:
            return Unmanaged.passUnretained(event)
        case .swallow:
            #if DEBUG
            Logger.eventTap.debug("swallow")
            #endif
            return nil
        case .replace:
            // Swallow the original and hand the actions to the serial post queue — the callback only enqueues, and the
            // adapter creates and posts `CGEvent`s on the queue (the lightweight-callback invariant).
            //
            // Only one summary log: count repetition can produce thousands of actions, and a burst of logs inside the
            // callback causes a tap timeout. Compared against the adapter's "unsupported action skip" summary, it
            // separates gate and wiring problems from mapping problems, so it stays after wiring.
            #if DEBUG
            Logger.eventTap.debug(
                "replace ×\(output.actions.count, privacy: .public): \(String(describing: output.actions.first), privacy: .public)"
            )
            #endif
            // Family and profile are read **here** — the callback is main-isolated, so reading the caches is only a
            // synchronous property access and dictionary lookup (the lightweight-callback invariant), and the values
            // are the snapshot at key input time.
            //
            // bundleID is bound to a local so the profile lookup and the context use **the same value** — reading
            // it twice would let an app switch in between make the log label and the profile disagree.
            let bundleID = frontmostAppGate.frontmostBundleID
            // Only a missing provider (tests without a config layer) gives `.empty` — in production, `ConfigStore`
            // answers `.noProfile` for an app without a profile file.
            let profile = profileProvider?(bundleID) ?? .empty
            // The strategy is **folded here** — the execution layer does not know `.auto`. The pid is the resolver's,
            // the same value as the context — binding the verdict to the pid and looking it up from the same source
            // on consumption closes the app-switch mismatch window that arises because the bundle ID (gate) and the
            // pid (resolver) come from separate observers (`20260813_auto-verdict-pid-lifetime-and-runtime-demotion.md`).
            let processID = focusedElement.observedProcessID
            let effective = effectiveStrategy(
                profile.strategy, verdict: axTrustProber.verdict(for: processID))
            dispatchActions(
                output.actions,
                DispatchContext(
                    family: focusedElement.family,
                    processID: processID, bundleID: bundleID,
                    profile: profile, effectiveStrategy: effective))
            // The trigger comes **after** the dispatch — this key already went out under the verdict just folded
            // (keyboard if pending), and the probe changes things only from the next key on (keyboard execution of the
            // first few keys is a decided, accepted cost).
            axTrustProber.noteReplaceDispatch(
                processID: processID, bundleID: bundleID, declaredStrategy: profile.strategy)
            return nil
        }
    }
}

/// C function pointer callback — explicitly nonisolated, since it must escape the project's default MainActor isolation.
/// The tap source is attached to the main run loop, so it always runs on the main thread — the basis for `assumeIsolated`.
/// (If the run loop choice changes, this assumption is the first to break.)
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
            // Not a key event but an out-of-band control notification — the system ignores the return value.
            // Only re-enable, and return nil to make clear that no event flows.
            controller.reenableAfterDisable(type: type)
            return nil
        case .keyDown:
            return controller.handleKeyDown(event)
        default:
            break
        }
        // flagsChanged and the rest pass through unmodified — modifiers already reach the engine through keyDown's
        // flags, so flagsChanged is not fed to the engine.
        return Unmanaged.passUnretained(event)
    }
}
