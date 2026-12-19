//
//  FrontmostAppGate.swift
//  VimAction
//

import AppKit
import Foundation
import Observation
import os

/// App-level gate — when the frontmost app is on the disable list, VimAction behaves inside that
/// app as if it did not exist (original keys pass through without translation or engine; mode state is frozen).
///
/// The check sits in the tap callback **before the engine**: blocking at dispatch time would let the
/// engine swallow keys as usual with nothing executed — "dead keys". That is breaking it, not turning it off.
///
/// The callback **reads only the cache** — it does not query `NSWorkspace` per key (the lightweight-callback
/// invariant). The app activation notification updates the cache.
///
/// It is `@Observable` because the menu bar has to draw `lastNonSelfBundleID`. The hot path does not get
/// heavier: a read only adds `access(keyPath:)`, which returns immediately when there is no tracking scope
/// (the same callback already reads properties of the `@Observable` `EventTapController`), and firing runs
/// only on real transitions thanks to the equality guards in the two `update`s below.
@MainActor
@Observable
final class FrontmostAppGate {
    /// Pure check — tested independently of the cache. No bundleID (= frontmost app unknown) passes
    /// through: the gate steps in "only when it is certainly a disabled app". An app not on the list also
    /// passes — this is where the schema rule "an app missing from the `config.yaml` `apps` map is on by default" is realized.
    static func isDisabled(_ bundleID: String?, disabledBundleIDs: Set<String>) -> Bool {
        guard let bundleID else { return false }
        return disabledBundleIDs.contains(bundleID)
    }

    /// Pure derivation of the non-self cache — like `isDisabled`, table-tested without an instance.
    ///
    /// nil (frontmost unknown) and the app itself **keep the previous pair**: both mean "can't tell right
    /// now", not "the target app is gone", and clearing would make the menu lose the app just in use.
    /// The same value arriving twice gives the same result (idempotent), so a repeated notification does
    /// not throw the cache off.
    ///
    /// Updating the bundle ID and pid **as one pair** is the contract: the verdict cache (`AXTrustProber`)
    /// is keyed by pid, and the menu's "Strategy:" line looks up the verdict with this pid; updated
    /// separately, the label (bundle) and the verdict (pid) could point at different apps.
    static func nonSelfTarget(
        bundleID: String?, processID: pid_t?, selfBundleID: String?,
        previous: (bundleID: String?, processID: pid_t?)
    ) -> (bundleID: String?, processID: pid_t?) {
        guard let bundleID, bundleID != selfBundleID else { return previous }
        return (bundleID, processID)
    }

    /// Creates the production gate. Under unit tests (TEST_HOST = the app process) it **does not read**
    /// the real frontmost app — running `xcodebuild test` from Ghostty (the main terminal, so a normal
    /// workflow) would leave the gate on and flip every `handleKeyDown` test to "pass-through".
    /// Tests that verify gate behavior inject their own gate explicitly.
    ///
    /// That the production branch **reads `frontmostApplication` once** to get both seeds is also the
    /// contract — reading twice lets an app switch in between split the seed's label and pid (the non-self
    /// pair contract applies to the seeds too). This is **the only live read** for seeds — the init defaults
    /// are inert (nil), so a test that injects only some seeds does not read machine state.
    static func forCurrentEnvironment() -> FrontmostAppGate {
        guard !isRunningUnderXCTest() else {
            return FrontmostAppGate(notificationCenter: NotificationCenter())
        }
        let app = NSWorkspace.shared.frontmostApplication
        return FrontmostAppGate(
            frontmostBundleID: app?.bundleIdentifier, frontmostProcessID: app?.processIdentifier)
    }

    /// Frontmost app bundleID cache. Reading is open for test verification.
    private(set) var frontmostBundleID: String?

    /// The last app seen that is **not this app itself** — the target of the menu bar convenience features.
    /// Keeps "the app just in use" steady even when menu actions (menu clicks, the reload-failure alert's
    /// `NSApp.activate`, the Preferences window) make VimAction frontmost.
    ///
    /// The gate owns this cache rather than an `AppState` mirror — the activation notification subscription
    /// and the seeds live here, and a mirror would drift silently when callback timing and the equality
    /// early-return disagree.
    ///
    /// **Not used for the gate check** — the check stays on `frontmostBundleID`. Checking with this would
    /// misbehave by carrying the disable along to another app.
    private(set) var lastNonSelfBundleID: String?

    /// The pid **paired** with the cache above — used by the menu's verdict display (`AXTrustProber.verdict(for:)`
    /// lookup). Why the menu does not just use the resolver's `observedProcessID` is this cache's reason to
    /// exist: opening the menu makes VimAction frontmost, the resolver then observes its own pid, and the
    /// target app's verdict is wrongly shown as "checking" (confirmed by the user in session 3 — a wording
    /// addition to the menu display in the 20260813 demotion and observation decision).
    private(set) var lastNonSelfProcessID: pid_t?

    /// The set of disabled apps — sourced from the `apps` map in `config.yaml` (entries set to `false`),
    /// pushed by `AppState` via `update(disabledBundleIDs:)` on config load and reload.
    /// It is empty before the config loads — bootstrap loading the config before installing the tap
    /// is the contract that closes that window.
    private(set) var disabledBundleIDs: Set<String>

    var isFrontmostAppDisabled: Bool {
        Self.isDisabled(frontmostBundleID, disabledBundleIDs: disabledBundleIDs)
    }

    /// For the menu bar glyph — the **display axis** is the non-self cache (the check axis is
    /// `isFrontmostAppDisabled` above). The two axes differ because they answer different questions: the
    /// gate asks "may this key be swallowed now?" (must be the real frontmost), the display asks "which
    /// app was the user just using?".
    ///
    /// Clicking the menu bar icon makes VimAction itself frontmost — tying the display to the check axis
    /// would make the indicator vanish the moment it is clicked, reading as "clicking changed the state",
    /// and would disagree with the 'Disable for This App' checkmark right below in the menu (same non-self cache).
    var isTargetAppDisabled: Bool {
        Self.isDisabled(lastNonSelfBundleID, disabledBundleIDs: disabledBundleIDs)
    }

    /// The observer is removed in `deinit` (nonisolated), so both stored properties must be readable
    /// outside isolation. `NotificationCenter` is `Sendable`, so `let` suffices; the token is
    /// `var` + non-`Sendable` and needs `nonisolated(unsafe)` — this asserts that it is accessed only in
    /// init and deinit, with no contention between them.
    private let notificationCenter: NotificationCenter
    /// `@ObservationIgnored` is required — if the macro wraps the accessors, access from the
    /// `nonisolated` `deinit` breaks. It is not a value to observe anyway.
    @ObservationIgnored private nonisolated(unsafe) var observerToken: NSObjectProtocol?

    /// This app's own bundle id — used only for the non-self cache check. It is injected for tests:
    /// under XCTest, TEST_HOST is the app process, so `Bundle.main` is the real app id, and without
    /// injection the "self" case would depend on machine state.
    private let selfBundleID: String?

    /// Seed defaults are **inert (nil)** — the only live `NSWorkspace` read is the production branch of
    /// `forCurrentEnvironment()`. With live defaults, a test injecting only some seeds would read the real
    /// frontmost app and end up with a mismatched pair, "synthetic bundle + machine pid" (a trap that actually happened).
    init(
        notificationCenter: NotificationCenter = NSWorkspace.shared.notificationCenter,
        frontmostBundleID: String? = nil,
        frontmostProcessID: pid_t? = nil,
        disabledBundleIDs: Set<String> = [],
        selfBundleID: String? = Bundle.main.bundleIdentifier
    ) {
        self.notificationCenter = notificationCenter
        self.disabledBundleIDs = disabledBundleIDs
        self.selfBundleID = selfBundleID
        observerToken = notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] notification in
            let app =
                notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            // Delivered with queue: .main, so always on the main thread — the basis for assumeIsolated
            // (the same pattern as EventTapController's willTerminate observer).
            MainActor.assumeIsolated {
                self?.update(bundleID: app?.bundleIdentifier, processID: app?.processIdentifier)
            }
        }
        // Why a seed is needed: this app is an LSUIElement, so launching it does not change the frontmost app.
        // If the app is launched or TCC re-granted while a disabled app is frontmost (common in local development),
        // no notification arrives until the next app switch, and a nil seed would leave the gate open meanwhile.
        self.frontmostBundleID = frontmostBundleID
        let target = Self.nonSelfTarget(
            bundleID: frontmostBundleID, processID: frontmostProcessID, selfBundleID: selfBundleID,
            previous: (nil, nil))
        lastNonSelfBundleID = target.bundleID
        lastNonSelfProcessID = target.processID
    }

    deinit {
        if let observerToken { notificationCenter.removeObserver(observerToken) }
    }

    /// Cache update point — shared by the observer callback and tests. The notification wiring itself (the
    /// `NSRunningApplication` payload) cannot be built in tests and is left to real-device checks; unit tests
    /// call this entry point directly (the same split as `EventTapController.watchdogTick`).
    func update(bundleID: String?, processID: pid_t? = nil) {
        // The non-self pair is updated **before** the dedupe guard — a relaunch of the same bundle ID (new pid)
        // is no change by `frontmostBundleID` and hits the guard; if the pair update were filtered with it, the
        // menu's verdict lookup would be left on a dead pid. A true repeat notification (same bundle, same pid)
        // derives idempotently, so the equality check below skips the assignment (@Observable fires only on real transitions).
        let target = Self.nonSelfTarget(
            bundleID: bundleID, processID: processID, selfBundleID: selfBundleID,
            previous: (lastNonSelfBundleID, lastNonSelfProcessID))
        if target.bundleID != lastNonSelfBundleID || target.processID != lastNonSelfProcessID {
            lastNonSelfBundleID = target.bundleID
            lastNonSelfProcessID = target.processID
        }
        guard bundleID != frontmostBundleID else { return }
        frontmostBundleID = bundleID
        // A gate transition is a user-visible behavior change — without a log it is indistinguishable from
        // "interception isn't working". One per app switch is not spam, but only transitions are logged.
        #if DEBUG
        Logger.eventTap.debug(
            "Frontmost app → \(bundleID ?? "(none)", privacy: .public) (gate \(self.isFrontmostAppDisabled ? "on" : "off", privacy: .public))"
        )
        #endif
    }

    /// Disable set update point — called by config load and reload. It is a transition where only the gate
    /// flips while the frontmost app stays, so it logs for the same reason as `update(bundleID:)`
    /// (separating "Reload didn't take" from "the gate isn't working").
    func update(disabledBundleIDs: Set<String>) {
        guard disabledBundleIDs != self.disabledBundleIDs else { return }
        let wasDisabled = isFrontmostAppDisabled
        self.disabledBundleIDs = disabledBundleIDs
        #if DEBUG
        if wasDisabled != isFrontmostAppDisabled {
            Logger.eventTap.debug(
                "Disable list updated — current app gate \(self.isFrontmostAppDisabled ? "on" : "off", privacy: .public)"
            )
        }
        #endif
    }
}
