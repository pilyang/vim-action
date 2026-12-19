//
//  AXTrustProber.swift
//  VimAction
//

import AppKit
import ApplicationServices
import Foundation
import Observation
import os
import VimActionConfig

/// Probe collaborator for the auto strategy — one type owns both the **pid-keyed verdict cache**
/// and the **probe on a dedicated serial queue** (same shape as `FocusedElementResolver`: a
/// `@MainActor` cache + AX on a dedicated queue + discarding late landings).
///
/// Being a **separate type** outside the resolver is part of the contract: the resolver's contract
/// is that it knows only a pid, while the probe pulls in dependencies on the bundle ID (deny list)
/// and the profile (whether it is auto). Putting it on the resolver would pollute that contract,
/// and sharing the read queue would let the probe's worst case of ~3s (backoff after the wake)
/// delay the element family check, widening the `.unresolved` window by as much
/// (`20260813_auto-verdict-pid-lifetime-and-runtime-demotion.md`).
///
/// **The key and lifetime of the verdict cache is the pid** (one run of the app) — restarting the
/// app is a re-probe, and the app-switch mismatch window that comes from the bundle ID (gate) and
/// the pid (resolver) being separate observer caches is closed in principle by looking up
/// `context.processID` at consumption. **The trigger is the app's first `.replace` dispatch** (the
/// callback only sets a flag; the probe runs on the queue) — an app where no vim key is used makes
/// zero round trips, and an app with the master toggle off or config off has no `.replace` at all,
/// so "no probe" holds structurally.
///
/// **A probe moves the cache only toward trusted** (the monotonicity guard in `update`) — the only
/// counter-evidence is runtime evidence (a sliding window of `.axUnavailable` from executions auto
/// routed — `noteAutoAXUnavailable`), so there is no path on which the verdict flip-flops.
/// Untrusted only has its re-probe eligibility re-armed by app activation (not an immediate probe —
/// the dispatch is the only probe entry point; the deny list and runtime demotion are terminal and
/// excluded), and the number of re-probes is bounded by a per-pid cap constant.
///
/// It is `@Observable` because the menu bar has to draw the frontmost app's verdict (the
/// "Strategy:" line) — same reasoning and same cost analysis as `FrontmostAppGate`: all the
/// callback's `verdict(for:)` read adds is an `access(keyPath:)` that returns immediately outside a
/// tracking scope, and every entry mutation happens at user pace (probe trigger, completion,
/// activation, demotion).
@MainActor
@Observable
final class AXTrustProber {
    /// Serial queue dedicated to probe AX. It is serial for the same reason as the resolver's read
    /// queue — to avoid concurrent AX calls. Why it is **separate** from the resolver's queue: see
    /// the type comment above (delaying the element family check).
    private nonisolated static let probeQueue = DispatchQueue(
        label: "dev.pilyang.VimAction.axTrustProbe", qos: .utility)

    /// Per-pid cap on untrusted re-probes — a dogfooding tunable. Re-arming happens per app
    /// activation, so the frequency is already bounded by user pace; this constant only cuts the
    /// total.
    nonisolated static let reProbeAttemptCap = 3
    /// Runtime demotion threshold — when `.axUnavailable` from executions auto routed reaches this
    /// count inside the sliding window (`demotionWindow`), trusted is demoted to untrusted. A
    /// dogfooding tunable.
    ///
    /// It approximates the decision's "N times in a row" with a window (confirmed by the user —
    /// session 3): the signal folds a whole execute (one key input), so there is at most one per
    /// key input, and target failures (tree asleep, element handle invalidated) are persistent
    /// states, so 3 inside the window at typing pace are effectively 3 in a row — chosen over
    /// opening a new success-report seam in the execution path
    /// (`20260813_auto-verdict-pid-lifetime-and-runtime-demotion.md`).
    nonisolated static let demotionThreshold = 3
    /// Length of the demotion window above (seconds) — a dogfooding tunable.
    nonisolated static let demotionWindow: TimeInterval = 10
    /// Bounded retry count for cold-form failures — the cap when this run did **not** use the wake
    /// (a re-probe of an app already woken). Based on PR-A measurements (cold warm-up: 2–3 retries,
    /// +10–23ms).
    nonisolated static let coldRetryCount = 2
    /// Retry cap for a run that used the wake — Chromium takes several seconds to build the tree
    /// after the wake (enabling accessibility) (dogfooding measurement: a warm tree takes 0.1–2.6ms
    /// of a 50ms budget, a cold one fails every try of a ~450ms budget), so the backoff covers up
    /// to ~3s (`20260814_probe-electron-tree-wake.md`).
    nonisolated static let postWakeRetryCount = 4
    /// Base delay of the retry backoff — the nth wait is `coldRetryDelay << n` (200, 400, 800,
    /// 1600ms).
    nonisolated static let coldRetryDelay: TimeInterval = 0.2
    /// Electron tree wake attribute. A string because there is no SDK constant
    /// (`20260814_probe-electron-tree-wake.md`).
    nonisolated static let manualAccessibilityAttribute = "AXManualAccessibility"

    /// Creates the production prober. Under unit tests (TEST_HOST = the app process) it does not
    /// subscribe to live notifications and **drops probe enqueues too** — an isolated
    /// `NotificationCenter` cuts re-arming's dependence on machine state, and the dropping schedule
    /// blocks live AX contact at the source (as strong as the resolver's `nil` pid). Neutralizing
    /// schedule alone is enough because all of this type's AX contact is inside schedule. Even with
    /// the default strategy flipped to auto (session 5), wiring tests that inject a real pid do not
    /// go through the live probe queue or the wake write. Tests that verify probe behavior inject
    /// the seams explicitly.
    ///
    /// The browser set is also looked up live only here — the initializer default is the empty set
    /// (inert), so partially injecting tests do not inherit the development machine's browser list
    /// (same rule as the `FrontmostAppGate` seed).
    static func forCurrentEnvironment() -> AXTrustProber {
        isRunningUnderXCTest()
            ? AXTrustProber(notificationCenter: NotificationCenter(), schedule: { _ in })
            : AXTrustProber(browserBundleIDs: browsersViaLaunchServices())
    }

    /// The browser set of layer 1 ⓑ — bundle IDs of **apps registered with LaunchServices as https
    /// URL handlers**. It is not a static list because a browser is a class, not an app (listing
    /// every new product never ends, and registering as an https handler is the very definition of
    /// a browser). Computed once at app launch — a browser installed while running is caught from
    /// the next launch, and until then behavior is the same as before D2. False positives
    /// (utilities that register as https handlers — measured: Hammerspoon, iTerm) only make that
    /// app run on keyboard, which is the safe direction
    /// (`20260818_auto-probe-layer1-deny-list-and-browser-class.md`).
    nonisolated static func browsersViaLaunchServices() -> Set<String> {
        guard let probeURL = URL(string: "https://example.com") else { return [] }
        return Set(
            NSWorkspace.shared.urlsForApplications(toOpen: probeURL)
                .compactMap { Bundle(url: $0)?.bundleIdentifier })
    }

    /// One pid's verdict and trigger bookkeeping. Lifetime = pid (only `clearVerdicts` erases
    /// entries).
    private struct Entry {
        var verdict: AXTrustVerdict = .pending
        var failedLayer: AXTrustProbeLayer?
        /// How many re-probes have run since untrusted — cut by `reProbeAttemptCap`.
        var reProbeCount = 0
        /// Eligibility flag set by app activation and consumed by the re-probe enqueue.
        var reArmed = false
        /// A probe is queued or running — keeps rapid `.replace`s in the same app from enqueuing
        /// duplicate probes.
        var inFlight = false
        /// Whether the deny-list override `.notice` was already logged — once per pid.
        var overrideLogged = false
        /// Whether the `AXManualAccessibility` wake write was already done for this app — **once
        /// per pid**, and carried over to re-probes (`20260814_probe-electron-tree-wake.md`).
        var wokeTree = false
        /// Sliding window of `.axUnavailable` from executions auto routed — it runs only while
        /// trusted (`noteAutoAXUnavailable`), and reaching the threshold is the runtime demotion.
        /// Reuses `FailureBurstCounter` as is, with only the window and threshold changed (a pure
        /// type with injected time — the "reuse shape" of the decision). Being an entry field, it
        /// inherits the pid lifetime (termination reclaim, clearing) for free.
        var axUnavailableBurst = FailureBurstCounter(
            window: AXTrustProber.demotionWindow, threshold: AXTrustProber.demotionThreshold)

        /// Whether this is **terminal** for the pid's lifetime — layer 1 (deny list, browser class:
        /// "untrusted immediately, no retry") and runtime demotion ("re-promotion only by relaunching
        /// the app"). Re-arming (`noteActivation`) and the probe's upward overwrite (`update`) must
        /// look at the same check, so there is no silent regression from fixing only one side.
        var isTerminal: Bool {
            failedLayer == .denyList || failedLayer == .browser || failedLayer == .runtime
        }
    }

    private var entries: [pid_t: Entry] = [:]
    /// Generation token for discarding stale probe results that land after the cache is cleared
    /// (same shape as `FocusedElementResolver.refreshToken`). Exposed because tests that call the
    /// completion entry point directly have to read the current value.
    private(set) var probeGeneration = 0

    // MARK: - seam (headless tests — no real AX contact)

    private let collectSignals: @Sendable (pid_t) -> AXTrustProbeSignals
    private let wakeTree: @Sendable (pid_t) -> Void
    /// Layer 1 ⓑ — the browser class set. A value injected once at creation, so it has nothing to
    /// do with the probe queue, and the default is the empty set (inert) — only
    /// `forCurrentEnvironment()` looks it up live.
    private let browserBundleIDs: Set<String>
    private let coldRetryPause: @Sendable (Int) -> Void
    /// Where probe work is put on the dedicated queue — tests pass a capturing executor to observe
    /// the enqueue synchronously (running the queued closure is equivalent to calling the
    /// completion entry point `completeProbe` directly).
    private let schedule: @Sendable (@escaping @Sendable () -> Void) -> Void

    private let notificationCenter: NotificationCenter
    /// Observers are removed in the nonisolated `deinit`, so this must be readable outside
    /// isolation (same reason and same assertion as `FrontmostAppGate`: it is accessed only in
    /// init and deinit). `@ObservationIgnored` is also as in the gate — if the macro wraps the
    /// accessors, access from the nonisolated `deinit` breaks. It is not a value to observe anyway.
    @ObservationIgnored private nonisolated(unsafe) var observerTokens: [NSObjectProtocol] = []

    init(
        notificationCenter: NotificationCenter = NSWorkspace.shared.notificationCenter,
        collectSignals: @escaping @Sendable (pid_t) -> AXTrustProbeSignals = AXTrustProber
            .collectViaAccessibility,
        wakeTree: @escaping @Sendable (pid_t) -> Void = AXTrustProber.wakeViaAccessibility,
        coldRetryPause: @escaping @Sendable (Int) -> Void = { attempt in
            Thread.sleep(
                forTimeInterval: AXTrustProber.coldRetryDelay * TimeInterval(1 << attempt))
        },
        schedule: @escaping @Sendable (@escaping @Sendable () -> Void) -> Void = {
            AXTrustProber.probeQueue.async(execute: $0)
        },
        browserBundleIDs: Set<String> = []
    ) {
        self.notificationCenter = notificationCenter
        self.browserBundleIDs = browserBundleIDs
        self.collectSignals = collectSignals
        self.wakeTree = wakeTree
        self.coldRetryPause = coldRetryPause
        self.schedule = schedule
        observerTokens.append(
            notificationCenter.addObserver(
                forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
            ) { [weak self] notification in
                let app =
                    notification.userInfo?[NSWorkspace.applicationUserInfoKey]
                    as? NSRunningApplication
                // Delivered on queue: .main, so always the main thread — the basis for
                // assumeIsolated (same pattern as the gate and the resolver).
                MainActor.assumeIsolated {
                    self?.noteActivation(processID: app?.processIdentifier)
                }
            })
        // The termination reclaim is what makes "lifetime = one run of the app" true in code —
        // without erasing, the real lifetime becomes "the pid value", and pid wraparound (cycling
        // at 99999) hands a stale verdict to an unrelated new app. Inheriting trusted is especially
        // dangerous — the only recovery edge is runtime demotion (`noteAutoAXUnavailable`), and if
        // the inheriting app is not auto, that edge never reaches it either.
        observerTokens.append(
            notificationCenter.addObserver(
                forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main
            ) { [weak self] notification in
                let app =
                    notification.userInfo?[NSWorkspace.applicationUserInfoKey]
                    as? NSRunningApplication
                MainActor.assumeIsolated {
                    self?.noteTermination(processID: app?.processIdentifier)
                }
            })
    }

    deinit {
        for token in observerTokens { notificationCenter.removeObserver(token) }
    }

    // MARK: - Lookup (read by the callback)

    /// The pid's current verdict — absent or no pid is `.pending`. A single dictionary read, so it
    /// stays within the callback's lightweight invariant; the callback folds this value into
    /// `effectiveStrategy` and carries it on `DispatchContext`.
    func verdict(for processID: pid_t?) -> AXTrustVerdict {
        guard let processID else { return .pending }
        return entries[processID]?.verdict ?? .pending
    }

    // MARK: - Trigger (called by the callback after a `.replace` dispatch)

    /// Result of the trigger check — the output of the pure function `probeDecision`, so it is
    /// tested as a table.
    nonisolated enum ProbeDecision: Hashable, Sendable {
        /// Do nothing.
        case none
        /// An explicit `accessibility` beat layer 1 (deny list, browser class) — log a `.notice`
        /// once, nothing else.
        case logDenyListOverride
        /// Layer 1 — untrusted immediately with no AX contact (no retry). The caller knows which
        /// axis.
        case applyDenyListVerdict
        /// Put a probe on the queue.
        case probe
    }

    /// The trigger check — a **pure function** (same kind as the gate's `isDisabled`, tested as a
    /// table independently of the cache).
    ///
    /// The precedence is exactly the decision's wording: an explicit strategy is not probed (and
    /// does not look at the verdict either — `effectiveStrategy`), and only the combination of
    /// explicit `accessibility` + layer 1 records an override observation. Under auto it branches
    /// in the order layer 1 → pending → untrusted (re-arm, cap) → trusted (sticky)
    /// (`20260818_auto-probe-layer1-deny-list-and-browser-class.md`). `isDenyListed` is the union
    /// of layer 1's two axes (deny list, browser class) — this function does not tell them apart.
    nonisolated static func probeDecision(
        declaredStrategy: ProfileStrategy,
        isDenyListed: Bool,
        verdict: AXTrustVerdict,
        reArmed: Bool,
        reProbeCount: Int,
        inFlight: Bool,
        overrideLogged: Bool
    ) -> ProbeDecision {
        if declaredStrategy == .accessibility, isDenyListed {
            return overrideLogged ? .none : .logDenyListOverride
        }
        guard declaredStrategy == .auto else { return .none }
        if isDenyListed {
            // Plant the verdict only from pending — if already untrusted, applying again is
            // pointless (no transition, no log). There is no normal path for a listed app to reach
            // trusted (the probe runs only after passing this check), and once the verdict is
            // planted, the deny-list terminal guard in `update` also blocks an upward overwrite by
            // a probe result that lands late.
            return verdict == .pending ? .applyDenyListVerdict : .none
        }
        guard !inFlight else { return .none }
        switch verdict {
        case .pending:
            return .probe
        case .trusted:
            // sticky — no re-check round trip. The only counter-evidence edge is session 3's
            // runtime demotion.
            return .none
        case .untrusted:
            return (reArmed && reProbeCount < reProbeAttemptCap) ? .probe : .none
        }
    }

    /// The signal of one `.replace` dispatch — called by the callback. All it does is the pure
    /// trigger check + flag bookkeeping + a queue enqueue, so it stays within the callback's
    /// lightweight invariant (all of the probe's AX contact is on the queue).
    ///
    /// Without a bundleID it does nothing — both the deny-list check and the transition log label
    /// are impossible, and staying pending means keyboard, the safe direction.
    ///
    /// Accepted residue: the bundleID comes from the gate and the pid from the resolver, separate
    /// observer values, so the pair can mismatch at the moment of an app switch. The verdict
    /// lookup side is closed by the pid key, but this trigger window stays open, and the known
    /// outcome is a layer 1 untrusted attached to an unrelated app's pid — accepted as low cost,
    /// since keyboard is fully functional and the app's termination reclaim releases it.
    func noteReplaceDispatch(processID: pid_t?, bundleID: String?, declaredStrategy: ProfileStrategy)
    {
        guard let processID, let bundleID else { return }
        var entry = entries[processID] ?? Entry()
        // Layer 1's two axes — deny list first (only the precedence of the observation label; the
        // effect is the same).
        let layerOne: AXTrustProbeLayer? =
            axTrustDenyList.contains(bundleID)
            ? .denyList : browserBundleIDs.contains(bundleID) ? .browser : nil
        let decision = Self.probeDecision(
            declaredStrategy: declaredStrategy,
            isDenyListed: layerOne != nil,
            verdict: entry.verdict,
            reArmed: entry.reArmed,
            reProbeCount: entry.reProbeCount,
            inFlight: entry.inFlight,
            overrideLogged: entry.overrideLogged)
        switch decision {
        case .none:
            return
        case .logDenyListOverride:
            entry.overrideLogged = true
            entries[processID] = entry
            // There is no dogfooding case of this combination yet — this log is the first
            // observation data (`20260818_auto-probe-layer1-deny-list-and-browser-class.md`).
            Logger.eventTap.notice(
                "AX trust layer 1 override — explicit accessibility wins (\(Self.layerLabel(layerOne), privacy: .public)) [\(bundleID, privacy: .public)]"
            )
        case .applyDenyListVerdict:
            // `update` stores the entry — this branch does not change entry, so there is nothing
            // else to write.
            update(
                verdict: .untrusted, failedLayer: layerOne ?? .denyList, for: processID,
                bundleID: bundleID)
        case .probe:
            if entry.verdict == .untrusted {
                entry.reArmed = false
                entry.reProbeCount += 1
            }
            entry.inFlight = true
            entries[processID] = entry
            enqueueProbe(processID: processID, bundleID: bundleID, alreadyWokeTree: entry.wokeTree)
        }
    }

    // MARK: - Cache update entry points (probe completion, re-arm, clear — tests call them directly)

    /// Where the verdict is updated — shared by probe completion and tests (same split as
    /// `FocusedElementResolver.update`: the queue and notification wiring are verified on a real
    /// device, and unit tests call this entry point directly).
    ///
    /// **The monotonicity guard lives here**: a probe result can only produce
    /// `pending → trusted/untrusted` and `untrusted → trusted`, and this entry point has no edge
    /// that pulls trusted down — demotion is handled by the separate entry point
    /// `noteAutoAXUnavailable`, reserved for runtime evidence (no flip-flop — that one, the other
    /// way round, only goes down from trusted).
    /// Only a real transition logs one verdict-transition `.notice` line (bundle ID + verdict +
    /// failing layer) — default level, so it survives in release and is **persisted to disk**,
    /// recoverable afterwards with `log show` (macOS keeps `.info` only in memory and discards it,
    /// and a day of dogfooding evaporated). **The window's text cannot be included, since the
    /// signal type is Bool only** (`AXTrustProbeSignals`).
    func update(
        verdict: AXTrustVerdict, failedLayer: AXTrustProbeLayer?, for processID: pid_t,
        bundleID: String?
    ) {
        guard verdict != .pending else { return }
        var entry = entries[processID] ?? Entry()
        guard entry.verdict != .trusted else { return }
        // A probe cannot overwrite a terminal verdict (`Entry.isTerminal`) — without this guard, a
        // probe (of a mismatched pair) enqueued before the verdict could land later and overwrite
        // the terminal verdict through the untrusted → trusted upward edge.
        guard !entry.isTerminal else { return }
        let transitioned = entry.verdict != verdict
        entry.verdict = verdict
        entry.failedLayer = failedLayer
        entries[processID] = entry
        guard transitioned else { return }
        switch verdict {
        case .trusted:
            Logger.eventTap.notice(
                "auto verdict transition — trusted [\(bundleID ?? "unknown app", privacy: .public)]")
        case .untrusted:
            Logger.eventTap.notice(
                "auto verdict transition — untrusted (failed: \(Self.layerLabel(failedLayer), privacy: .public)) [\(bundleID ?? "unknown app", privacy: .public)]"
            )
        case .pending:
            break  // unreachable because of the guard above
        }
    }

    /// **Runtime demotion entry point** — where the `.axUnavailable` signal from an execution auto
    /// routed lands via the post queue → main hop. A separate edge standing **alongside** `update`
    /// (probe-only — its monotonicity guard blocks trusted from going down) rather than bypassing
    /// it, and the only path that pulls trusted down. Reaching the threshold inside the window
    /// demotes to untrusted, and since the failed action itself was already folded (no
    /// re-execution — no conflict with "no fallback after a write"), the whole effect is that the
    /// next key's callback fold reads untrusted
    /// (`20260813_auto-verdict-pid-lifetime-and-runtime-demotion.md`).
    ///
    /// Without an entry it creates none and discards the signal — this signal always starts at a
    /// moment when a trusted entry existed, so absence is evidence of a termination reclaim or a
    /// clear, and reviving it would make the reclaim meaningless (same defense as
    /// `completeProbe`). It is also discarded when not trusted — pending and untrusted run on
    /// keyboard, so the signal itself is a stale hop. A window where a stale report slips in
    /// between a termination or clear and trusted being re-established remains in principle, but
    /// the time is the value captured on the post queue, so the sliding window expires stale times
    /// naturally.
    ///
    /// Demotion is sticky for the pid's lifetime — re-promotion only by relaunching the app (= a
    /// blank entry + re-probe), and the re-arm exclusion in `noteActivation` and the terminal guard
    /// in `update` both exclude `.runtime`, turning that wording into code. The one demotion
    /// `.notice` line serves as both the verdict transition (bundle ID + verdict + failing layer)
    /// and the observation of the demotion event — it does not duplicate the `update` transition
    /// log (only this entry point makes this transition).
    func noteAutoAXUnavailable(processID: pid_t, bundleID: String?, at failedAt: TimeInterval) {
        guard var entry = entries[processID], entry.verdict == .trusted else { return }
        guard entry.axUnavailableBurst.record(at: failedAt) else {
            entries[processID] = entry
            return
        }
        entry.verdict = .untrusted
        entry.failedLayer = .runtime
        entries[processID] = entry
        Logger.eventTap.notice(
            "auto verdict demotion — untrusted (failed: \(Self.layerLabel(.runtime), privacy: .public), within the \(Self.demotionWindow, format: .fixed(precision: 0), privacy: .public)s window, .axUnavailable ×\(Self.demotionThreshold, privacy: .public) — keyboard from the next action) [\(bundleID ?? "unknown app", privacy: .public)]"
        )
    }

    /// App activation — only re-arms untrusted's re-probe eligibility (not an immediate probe —
    /// the `.replace` dispatch is the only probe entry point). Terminal verdicts
    /// (`Entry.isTerminal` — the deny list is static, and runtime demotion is "re-promotion only by
    /// relaunching the app = re-probe") are not re-armed.
    func noteActivation(processID: pid_t?) {
        guard let processID, var entry = entries[processID],
            entry.verdict == .untrusted, !entry.isTerminal
        else { return }
        entry.reArmed = true
        entries[processID] = entry
    }

    /// App termination — reclaims the whole entry. The verdict, the re-probe cap and the
    /// once-only wake bookkeeping all belong to one run of the app, so the next process that
    /// inherits the same pid starts from a blank slate (app restart = re-probe).
    func noteTermination(processID: pid_t?) {
        guard let processID else { return }
        entries[processID] = nil
    }

    /// Config reload = clearing the verdict cache. The re-probe cap and the once-only wake
    /// bookkeeping are reset too, and probe results queued before the clear are discarded by the
    /// generation token.
    func clearVerdicts() {
        probeGeneration &+= 1
        entries.removeAll()
    }

    /// Probe completion entry point — shared by the queue plumbing and tests. If the generation
    /// mismatches (landed after a clear) or the entry is gone (the app terminated in between —
    /// the enqueue always sets up the entry first, so absence is evidence of a reclaim), the
    /// result is discarded — reviving a dead pid's verdict would make the termination reclaim
    /// meaningless.
    func completeProbe(
        processID: pid_t, bundleID: String, wokeTree: Bool, verdict: AXTrustVerdict,
        failedLayer: AXTrustProbeLayer?, signals: AXTrustProbeSignals? = nil, generation: Int
    ) {
        guard generation == probeGeneration, var entry = entries[processID] else { return }
        entry.inFlight = false
        entry.wokeTree = entry.wokeTree || wokeTree
        entries[processID] = entry
        // An untrusted completion also logs the 5 signal Bools — an untrusted → untrusted
        // re-probe is caught by `update`'s transition guard and logs nothing, so without this
        // line "why does it keep failing" is invisible in release (dogfooding measurement).
        if verdict == .untrusted, let signals {
            Logger.eventTap.notice(
                "auto probe complete — untrusted (element \(signals.focusedElementFound, privacy: .public), exposed \(signals.exposesSelectedTextRange, privacy: .public), geometry \(signals.hasVisibleExtent, privacy: .public), reads \(signals.readsSucceeded, privacy: .public), settable \(signals.selectedTextRangeSettable, privacy: .public), wake \(entry.wokeTree, privacy: .public), re-probe \(entry.reProbeCount, privacy: .public)/\(Self.reProbeAttemptCap, privacy: .public)) [\(bundleID, privacy: .public)]"
            )
        }
        update(verdict: verdict, failedLayer: failedLayer, for: processID, bundleID: bundleID)
    }

    // MARK: - Running the probe

    private func enqueueProbe(processID: pid_t, bundleID: String, alreadyWokeTree: Bool) {
        let collect = collectSignals
        let wake = wakeTree
        let pause = coldRetryPause
        let generation = probeGeneration
        schedule { [weak self] in
            let run = Self.runProbe(
                processID: processID, alreadyWokeTree: alreadyWokeTree,
                collect: collect, wake: wake, retryPause: pause)
            let verdict = classifyAXTrustProbe(run.signals)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.completeProbe(
                        processID: processID, bundleID: bundleID, wokeTree: run.wokeTree,
                        verdict: verdict.verdict, failedLayer: verdict.failedLayer,
                        signals: run.signals, generation: generation)
                }
            }
        }
    }

    /// **Synchronous orchestration** of one probe — a function that only calls seams, so it is
    /// tested alone without a queue.
    ///
    /// Collect → on a cold-form failure (`isColdFormFailure`), bounded retries — settable=false on
    /// its own is a definite answer and is not retried. Before retrying, if this app has never been
    /// woken, write the `AXManualAccessibility=true` wake **once** — the trigger is cold-form
    /// failure **in general** (not only an element proof failure but also cold reads): Chromium's
    /// auto-disable shows up in a half-cold form, "the element is visible but only reads are cold"
    /// (dogfooding measurement — two Slack probes in a row failed in this form), and without the
    /// wake then, the probe loses the warm-up race every time. On non-Electron apps it is a
    /// harmless error. A run that used the wake extends the retry budget to `postWakeRetryCount`,
    /// and the waits back off exponentially — values that wait for the tree build (several
    /// seconds) the wake started (`20260814_probe-electron-tree-wake.md`). The verdict comes from
    /// the last collection's signals.
    nonisolated static func runProbe(
        processID: pid_t,
        alreadyWokeTree: Bool,
        collect: (pid_t) -> AXTrustProbeSignals,
        wake: (pid_t) -> Void,
        retryPause: (Int) -> Void
    ) -> (signals: AXTrustProbeSignals, wokeTree: Bool) {
        var signals = collect(processID)
        var wokeTree = false
        var retriesLeft = coldRetryCount
        var attempt = 0
        while signals.isColdFormFailure, retriesLeft > 0 {
            if !alreadyWokeTree, !wokeTree {
                wake(processID)
                wokeTree = true
                retriesLeft = postWakeRetryCount
            }
            retryPause(attempt)
            signals = collect(processID)
            retriesLeft -= 1
            attempt += 1
        }
        return (signals, wokeTree)
    }

    // MARK: - Live seams (called only on the probe queue)

    /// Production implementation of signal collection — what the verdict layer proves is **the
    /// primitives the execution path actually consumes**: the element is `AXRead.focusedElement`
    /// (inheriting 50ms), the three reads are exactly the `FocusedTextReader.read` (radius 4096)
    /// the AX write path uses, and the write axis is only a settable query that changes no value.
    /// **There is no value-changing write in any form**
    /// (`20260818_auto-probe-default-deny-signals.md`). On top of that comes the element geometry
    /// (one `AXSize`) — not a value the execution path consumes, but at probe time it separates
    /// hidden inputs that the execution path and the safety net cannot see in principle
    /// (`20260818_auto-probe-default-deny-signals.md`).
    ///
    /// Layer 2 checks the same attribute-name list as the resolver **again** — what is forbidden
    /// to reuse is the family **value**, whose fallback direction is the opposite (allow), and a
    /// probe runs only a few times per app, so reusing the pass gains nothing either (leaving the
    /// resolver untouched keeps its "knows only a pid" contract).
    @Sendable
    nonisolated static func collectViaAccessibility(processID: pid_t) -> AXTrustProbeSignals {
        var signals = AXTrustProbeSignals()
        guard let element = AXRead.focusedElement(ofProcess: processID) else { return signals }
        signals.focusedElementFound = true
        var names: CFArray?
        guard AXUIElementCopyAttributeNames(element, &names) == .success,
            let attributes = names as? [String],
            attributes.contains(kAXSelectedTextRangeAttribute)
        else {
            return signals
        }
        signals.exposesSelectedTextRange = true
        // Geometry is one `AXSize` — a hidden input (Docs' 1pt contenteditable) passes all the
        // reads and the settable check after this, so this one line is all that separates that
        // class.
        if let size = AXRead.copyValue(element, kAXSizeAttribute),
            CFGetTypeID(size) == AXValueGetTypeID()
        {
            var value = CGSize.zero
            if AXValueGetValue(size as! AXValue, .cgSize, &value) {
                signals.hasVisibleExtent = AXTrustProbeSignals.extentIsVisible(value)
            }
        }
        // In an empty document the reader skips the `AXStringForRange` round trip, so this layer
        // proves only 2 of the 3 reads — an accepted residue; read-back verification and runtime
        // demotion cover the remaining axis.
        signals.readsSucceeded =
            FocusedTextReader.read(element, radius: FocusedTextReader.axWindowRadius) != nil
        signals.selectedTextRangeSettable = AXRead.isAttributeSettable(
            element, kAXSelectedTextRangeAttribute)
        return signals
    }

    /// Production implementation of the Electron tree wake. The write goes through `AXWriter` —
    /// the single-channel invariant that no caller of `AXUIElementSetAttributeValue` exists
    /// outside that type has no exception for this attribute either. The target is the **app
    /// element**, not the focused element, so `AXRead.applicationElement` carries the timeout too.
    @Sendable
    nonisolated static func wakeViaAccessibility(processID: pid_t) {
        let application = AXRead.applicationElement(ofProcess: processID)
        let status = AXWriter().write(application, manualAccessibilityAttribute, kCFBooleanTrue)
        #if DEBUG
        // The result does not affect the verdict (the re-collection decides) — it only leaves a
        // trace. An error is normal for non-Electron apps, so it is not summarized or reported
        // either.
        Logger.eventTap.debug(
            "Electron tree wake write (pid \(processID, privacy: .public), AXError \(status.rawValue, privacy: .public))"
        )
        #else
        _ = status
        #endif
    }

    private nonisolated static func layerLabel(_ layer: AXTrustProbeLayer?) -> String {
        switch layer {
        case .denyList: return "deny list"
        case .browser: return "browser class"
        case .element: return "element proof"
        case .geometry: return "element geometry"
        case .readWrite: return "read/write proof"
        case .runtime: return "runtime demotion"
        case nil: return "none"
        }
    }
}
