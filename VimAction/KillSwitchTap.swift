//
//  KillSwitchTap.swift
//  VimAction
//

import AppKit
import ApplicationServices
import Carbon.HIToolbox  // kVK_Escape
import CoreGraphics
import Observation
import os

/// Owner of the `CGEventTap` dedicated to the safety mechanism (the hard kill switch).
///
/// A buggy global key tap can lock the user out of the keyboard entirely, so the safety mechanism is
/// non-negotiable, and detecting it inside the main tap would let the kill switch die with the bug — so
/// it is a separate tap that **does not share a lifecycle** with the main tap's off/failed/reinstall.
/// It is cleaned up only at app termination.
///
/// The firing effect is injected (`onTrigger`) — this type does not know what gets turned off and is
/// responsible only for detecting the combo. The combo is fixed at `Ctrl-Opt-Cmd-Esc`; there is no user setting yet.
@MainActor
@Observable
final class KillSwitchTap {
    /// Where the kill tap was installed. Priorities differ, so it is shown to the user too
    /// (the Settings "Kill Switch" row) — a silently missing safety mechanism is the worst failure mode.
    enum Installation: Equatable {
        case notInstalled
        /// `kCGHIDEventTap` — highest priority. The intended install point.
        case hid
        /// `kCGSessionEventTap` fallback. Only when HID creation is refused — see the install order comment below.
        case session
        /// The tap was created but enabling did not take — the combo will not arrive.
        ///
        /// Why it does not go back to `.notInstalled`: that would reopen `startIfPermitted`'s install
        /// guard while `portBox` still holds a live port, so the permission re-grant path would create
        /// a second tap and orphan the first.
        case failed
    }

    private(set) var installation: Installation = .notInstalled

    @ObservationIgnored private nonisolated let onTrigger: @Sendable () -> Void
    @ObservationIgnored private nonisolated let portBox = TapPortBox()
    @ObservationIgnored private var terminationObserver: NSObjectProtocol?

    init(onTrigger: @escaping @Sendable () -> Void) {
        self.onTrigger = onTrigger
    }

    /// Installs the kill tap only when Accessibility is granted (the same invariant as the main tap).
    /// Called without the permission, it only holds back; `AppState` calls it again when the grant is detected.
    ///
    /// **Install order is the contract**: on the session fallback path the main tap and the kill tap go into
    /// the same location with `.headInsertEventTap`, and then **the one inserted later receives first**.
    /// Callers must call this *after* installing the main tap (`AppState.bootstrap`).
    func startIfPermitted() {
        // Unit tests (TEST_HOST = the app process) must not install a live tap — the same guard as the main tap.
        guard !isRunningUnderXCTest() else { return }
        guard installation == .notInstalled else { return }
        guard AXIsProcessTrusted() else {
            Logger.eventTap.info("Accessibility not granted — kill switch tap install held back")
            return
        }

        // Only keyDown matters — modifiers come along in keyDown's flags.
        // (`tapDisabledBy*` is delivered regardless of the mask.)
        let mask = CGEventMask(1) << CGEventType.keyDown.rawValue
        // refcon assumption: AppState holds self for the app's lifetime, and stop() invalidates it before release.
        let userInfo = Unmanaged.passUnretained(self).toOpaque()
        func create(at location: CGEventTapLocation) -> CFMachPort? {
            CGEvent.tapCreate(
                tap: location,
                place: .headInsertEventTap,
                options: .defaultTap,
                eventsOfInterest: mask,
                callback: killSwitchTapCallback,
                userInfo: userInfo
            )
        }

        let port: CFMachPort
        if let hidPort = create(at: .cghidEventTap) {
            port = hidPort
            installation = .hid
        } else if let sessionPort = create(at: .cgSessionEventTap) {
            // Defensive fallback — **not a path actually taken.** The "HID taps are root only" wording in
            // `CGEvent.h` is outdated: a non-root process granted Accessibility creates an active HID tap
            // just fine (measured on macOS 26.5). It stays because a lower-priority safety mechanism beats
            // having none at all.
            //
            // Only on this path do both taps go into the same location, making priority depend on install
            // order. The `EventTapController.onTapInstalled` hook keeps the order — every time the main tap
            // is (re)installed, the kill tap install follows **after** it. An off→on toggle keeps the port and
            // only calls tapEnable, so it causes neither reinsertion nor order reversal.
            port = sessionPort
            installation = .session
            Logger.eventTap.notice(
                "Kill switch HID tap creation failed — falling back to session tap (same location as main tap, order-dependent)")
        } else {
            Logger.eventTap.fault("Kill switch tap creation failed — safety mechanism missing")
            return
        }

        // A tap is active as soon as it is created — until the dedicated thread attaches the source it is an
        // active tap on no run loop, and if events arriving meanwhile go unserviced, the OS turns the tap back
        // off. Keep it off until attached, and enable it only after the source is attached (startRunLoopThread).
        CGEvent.tapEnable(tap: port, enable: false)
        portBox.set(port)
        startRunLoopThread(port: port)
        registerTerminationObserverIfNeeded()
        Logger.eventTap.info(
            "Kill switch tap installed (\(String(describing: self.installation), privacy: .public))")
    }

    /// The kill tap's dedicated thread — runs its own `CFRunLoop`.
    ///
    /// Attached to the main run loop, callbacks would not be delivered during a main stall, destroying its
    /// reason to exist: "fires even when main is stuck". The decision to stay on the main run loop is
    /// **limited to the main tap that carries the engine**, and its grounds (the nonisolated chain cost of
    /// removing assumeIsolated, accepting a benign degrade on stalls) do not hold for this callback, which
    /// only compares `(keycode, flags)`.
    private func startRunLoopThread(port: CFMachPort) {
        // The Thread block is @Sendable and CFMachPort is not Sendable — safe on the same grounds as the
        // watchdog's strong capture (thread-safe C API, no-op after invalidate).
        nonisolated(unsafe) let port = port
        let thread = Thread { [self] in
            // Source creation can return nil — `thread.start()` does not wait for the block, so if stop()
            // invalidates the port in between, NULL comes back here. Passing it on would kill the process with
            // a null dereference inside CoreFoundation (no Swift guard: both the return type and the parameter
            // are Optional, so nil crosses straight into C).
            guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0) else {
                Logger.eventTap.notice("Kill switch run loop source creation failed — port already invalid (termination race)")
                return
            }
            CFRunLoopAddSource(CFRunLoopGetCurrent(), source, .commonModes)
            // Enable **after** attaching the source — the install path keeps the tap off until attached
            // (startIfPermitted's preemptive disable), so this is the kill tap's only enable point.
            CGEvent.tapEnable(tap: port, enable: true)
            // Do not trust that it turned on — the same verification contract as the main tap's `enableAndCheck`.
            // This is the only enable point and there is no retry, so a missed failure would leave Settings
            // claiming "Active" all session while the safety mechanism is silently missing.
            if !CGEvent.tapIsEnabled(tap: port) { reportEnableFailure(reason: "install") }
            // When stop()'s CFMachPortInvalidate invalidates the source, no source is left, so this call
            // returns and the thread ends (the lifetime contract is the same regardless of enable failure).
            CFRunLoopRun()
        }
        thread.name = "dev.pilyang.VimAction.killSwitchTap"
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    private func registerTerminationObserverIfNeeded() {
        guard terminationObserver == nil else { return }
        terminationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.stop()
            }
        }
    }

    /// Kill tap cleanup — called only at app termination (prevents a dangling tap).
    ///
    /// The run loop source is not removed: it lives on the kill thread's run loop, and invalidating the port
    /// invalidates the source, so that thread's `CFRunLoopRun` returns and the thread ends on its own.
    func stop() {
        guard let port = portBox.get() else { return }
        CGEvent.tapEnable(tap: port, enable: false)
        CFMachPortInvalidate(port)
        portBox.set(nil)
        installation = .notInstalled
        Logger.eventTap.info("Kill switch tap removed")
    }

    /// Self re-enable when the system disables the kill tap (timeout / user input).
    ///
    /// The kill tap **has no dedicated watchdog** — for two reasons.
    ///
    /// ① One reason the main tap needed a watchdog is the failure mode where "the notification itself is
    ///    lost to a stall"; this callback only compares `(keycode, flags)`, so it never ends up there.
    /// ② **The more decisive one**: the main tap's re-enable *is gated* (kill latch, toggle off). A re-enable
    ///    skipped on purpose has to be released later by polling. This function has no gate at all, so a
    ///    "held back and then forgotten" state cannot exist.
    ///
    /// What is needed instead of polling is **verification** — the `tapIsEnabled` check below does that.
    /// There is no retry timer: a repeating timer would hold the run loop forever and break the lifetime
    /// contract below (stop()'s invalidate ends the thread), and refusal is permanent in nature (port/identity),
    /// not transient, so a retry has no expected value.
    fileprivate nonisolated func reenableAfterDisable(type: CGEventType) {
        guard let port = portBox.get() else { return }
        CGEvent.tapEnable(tap: port, enable: true)
        // The same verification contract as the install path. Why it matters especially here: the
        // `tapDisabledBy*` notification comes **only once** — a disabled tap receives no events, so no second
        // notification arrives (confirmed by measurement). Missing a failed re-enable here means no chance of recovery ever.
        guard CGEvent.tapIsEnabled(tap: port) else {
            reportEnableFailure(reason: "disable notification (type=\(type.rawValue))")
            return
        }
        Logger.eventTap.notice(
            "Kill switch tap re-enabled (type=\(type.rawValue, privacy: .public))")
    }

    /// Reports an enable failure — called on the kill thread.
    ///
    /// The log is written **right here** (the record must survive even if main is frozen). The UI downgrade
    /// is a secondary channel via a main hop — Settings itself runs on main, so when the hop cannot get
    /// through it could not be seen anyway, and being `async` it does not hold up the kill thread.
    private nonisolated func reportEnableFailure(reason: String) {
        Logger.eventTap.fault(
            "Kill switch tap enable failed — safety mechanism missing (\(reason, privacy: .public))")
        DispatchQueue.main.async {
            MainActor.assumeIsolated { self.installation = .failed }
        }
    }

    /// Fires the combo — runs on the kill tap's dedicated thread (independent of main stalls).
    ///
    /// Holding the combo calls this about 10 times a second through autorepeat — which is why nothing is
    /// logged here. The kill request latch test-and-set in `triggerKillSwitch` guarantees a single firing
    /// record (one fault) and a one-time effect.
    fileprivate nonisolated func fire() {
        onTrigger()
    }

    /// Kill switch combo check — a pure function that looks only at `(keycode, flags)`, with no `CGEvent`
    /// dependency. The live tap path is unreachable in CI because the TEST_HOST port is always nil, so only
    /// the check is split out and unit-tested (the same seam pattern as `EventTapController.watchdogTick`).
    ///
    /// Only the **5 intended modifiers** are compared — state and incidental bits such as Caps Lock,
    /// numericPad and nonCoalesced are masked out. A safety mechanism that fails because Caps Lock is on is
    /// worse than a false trigger: recovering from a false trigger is one click on the menu bar toggle, but
    /// the price of not firing is a keyboard held hostage.
    nonisolated static func isKillCombo(keyCode: Int64, flags: CGEventFlags) -> Bool {
        guard keyCode == Int64(kVK_Escape) else { return false }
        let intentional: CGEventFlags = [
            .maskControl, .maskAlternate, .maskCommand, .maskShift, .maskSecondaryFn,
        ]
        return flags.intersection(intentional) == [.maskControl, .maskAlternate, .maskCommand]
    }

    /// Whether to swallow one keyDown — keeps the safety combo from leaking into the focused app.
    ///
    /// A swallowed combo **always goes to the firing path, autorepeat included** (no separate firing
    /// predicate). When Esc is pressed before the modifiers and held, the first keyDown falls short of the
    /// combo and everything after is autorepeat, so excluding autorepeat from firing would mean "hold to
    /// fire" never works (proven on a real device — 4 full combos in a row at 83 ms intervals, no firing).
    /// The kill request latch test-and-set in `triggerKillSwitch` keeps the effect and log one-time.
    nonisolated static func shouldSwallow(_ event: CGEvent) -> Bool {
        // Leave synthetic events we posted alone. Events posted to the session do not reach the HID tap now,
        // but **on the session fallback path they do come in**, and if an adapter ever synthesizes a
        // modifier+Esc combo, the app would turn itself off with its own output (the same spirit as the main
        // tap checking the marker first — a state-independent invariant).
        guard !SyntheticEventMarker.isMarked(event) else { return false }
        return isKillCombo(
            keyCode: event.getIntegerValueField(.keyboardEventKeycode), flags: event.flags)
    }

}

/// C function pointer callback — runs on the `CFRunLoop` of the kill tap's dedicated thread.
/// Unlike the main tap callback it does not use `MainActor.assumeIsolated`: this is not the main run loop,
/// so that assumption is false, and not depending on main isolation is this tap's reason to exist.
private nonisolated func killSwitchTapCallback(
    proxy: CGEventTapProxy,
    type: CGEventType,
    event: CGEvent,
    refcon: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    guard let refcon else { return Unmanaged.passUnretained(event) }
    let tap = Unmanaged<KillSwitchTap>.fromOpaque(refcon).takeUnretainedValue()

    switch type {
    case .tapDisabledByTimeout, .tapDisabledByUserInput:
        // Not a key event but an out-of-band control notification — the system ignores the return value.
        tap.reenableAfterDisable(type: type)
        return nil
    case .keyDown:
        #if DEBUG
        // Diagnostic checking whether keyDown at the HID point carries modifier bits (Esc only).
        // It separates the causes when the combo does not fire: this line present without modifier bits
        // means an HID flags problem; no line at all means the tap is not receiving events.
        if event.getIntegerValueField(.keyboardEventKeycode) == Int64(kVK_Escape) {
            Logger.eventTap.debug(
                "Kill switch diagnostic — Esc keyDown flags=\(event.flags.rawValue, privacy: .public)")
        }
        #endif
        guard KillSwitchTap.shouldSwallow(event) else { return Unmanaged.passUnretained(event) }
        // A swallowed combo always goes to the firing path, autorepeat included — the kill request latch
        // test-and-set in triggerKillSwitch keeps repeated firing one-time (see the shouldSwallow comment).
        tap.fire()
        // Swallow the combo — keeps the safety combo from leaking into the focused app.
        return nil
    default:
        return Unmanaged.passUnretained(event)
    }
}
