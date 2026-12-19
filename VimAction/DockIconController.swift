//
//  DockIconController.swift
//  VimAction
//

import AppKit
import Foundation

/// Dock icon visibility policy — normally the app stays in the background as `LSUIElement`
/// (`.accessory`), and only while the Settings window is open is it raised to `.regular` to show
/// the Dock icon. Closing the window reverts it. `LSUIElement = YES` only means "`.accessory` at
/// launch", so switching at runtime is possible.
///
/// `.regular` brings the Dock icon and **the top app menu as one set** — there is no API that turns
/// on only the icon. The app menu appearing and the app joining the ⌘Tab list while the Settings
/// window is open is an accepted cost.
///
/// The open and close signals are **asymmetric because of measurement**. For opening, SwiftUI's
/// `onAppear` is the only reliable signal: choosing 'Preferences…' from the menu bar does not
/// activate the app, so the Settings window only becomes visible without becoming key (normal for
/// an `.accessory` app), and so `NSWindow.didBecomeKeyNotification` **never arrives**. Closing,
/// in contrast, uses `willClose` — `onDisappear` can also fire on a re-render, which could remove
/// the Dock icon while the Settings window is still open. That `onAppear` arrives on every reopen
/// was confirmed on a real device. Bringing the window forward when the Dock icon is clicked is
/// default AppKit behavior, so no `applicationShouldHandleReopen` delegate is needed (confirmed on
/// a real device).
///
/// Whether a closing window is the Settings window is decided by **identity with the window the
/// Settings view handed over itself** — not by a predicate such as "a titled non-panel is the
/// Settings window". Sparkle shows 'Checking for updates…' (`SUStatusController`) and the update
/// alert (`SUUpdateAlert`) as plain titled `NSWindow`s, so with a predicate the icon would go away
/// when one of those closes while the Settings window is open — and since `onAppear` is the only
/// re-promotion signal, it would not come back as long as the Settings window stays open. Nor is
/// the window found by searching `NSApp.windows` with a predicate — a capture relying on window
/// state at `onAppear` time (`isVisible` and the like) came back empty-handed in dogfooding, and
/// empty-handed means no demotion ever.
@MainActor
final class DockIconController {
    /// Creates the production controller. Under unit tests (TEST_HOST = the app process) and
    /// SwiftUI previews it neither subscribes to live window notifications nor flips the policy —
    /// one window made by a test must not turn the whole app `.regular`, and when the preview canvas
    /// renders `SettingsView`, `onAppear` fires and the Xcode preview agent shows up in the Dock
    /// (same reason and same shape as `FrontmostAppGate.forCurrentEnvironment`).
    static func forCurrentEnvironment() -> DockIconController {
        let isInert =
            isRunningUnderXCTest()
            || ProcessInfo.processInfo.environment["XCODE_RUNNING_FOR_PREVIEWS"] == "1"
        return isInert
            ? DockIconController(
                setPolicy: { _ in }, activate: {},
                notificationCenter: NotificationCenter())
            : DockIconController()
    }

    /// The policy currently applied. The initial `.accessory` matches the launch state of
    /// `LSUIElement = YES`. Readable for test verification.
    private(set) var policy: NSApplication.ActivationPolicy = .accessory

    private let setPolicy: @MainActor (NSApplication.ActivationPolicy) -> Void
    private let activate: @MainActor () -> Void

    /// The Settings window handed over by the Settings view — the reference for the close check.
    /// `weak` so a closed window is not retained; if it never arrives and is `nil`, **no demotion
    /// happens**: keeping the icon is the fail-safe side (the icon vanishing while the Settings
    /// window is open is worse than the opposite, and a predicate fallback would bring back the
    /// Sparkle window bug). Whether it ever fails to arrive shows up at once in dogfooding — the
    /// icon stays after the Settings window is closed.
    private weak var settingsWindow: NSWindow?
    /// The observer is removed in `deinit` (nonisolated), so these must be readable outside
    /// isolation. `NotificationCenter` is `Sendable`, so `let` suffices; the token is `var` and
    /// non-`Sendable`, so it needs `nonisolated(unsafe)` — it is accessed only in init and deinit,
    /// with no contention between them (same grounds as `FrontmostAppGate`).
    private let notificationCenter: NotificationCenter
    private nonisolated(unsafe) var observerToken: NSObjectProtocol?

    /// Applying the policy and activating are injection points — tests do not touch the live
    /// `NSApp`.
    init(
        setPolicy: @escaping @MainActor (NSApplication.ActivationPolicy) -> Void = {
            NSApp.setActivationPolicy($0)
        },
        activate: @escaping @MainActor () -> Void = { NSApp.activate(ignoringOtherApps: true) },
        notificationCenter: NotificationCenter = .default
    ) {
        self.setPolicy = setPolicy
        self.activate = activate
        self.notificationCenter = notificationCenter
        observerToken = notificationCenter.addObserver(
            forName: NSWindow.willCloseNotification, object: nil, queue: .main
        ) { [weak self] notification in
            guard let window = notification.object as? NSWindow else { return }
            // Delivered on queue: .main, so always the main thread (the repo's standard observer
            // pattern).
            MainActor.assumeIsolated {
                guard let self, window === self.settingsWindow else { return }
                self.apply(.accessory)
            }
        }
    }

    deinit {
        if let observerToken { notificationCenter.removeObserver(observerToken) }
    }

    /// The Settings window came on screen — called by `SettingsView.onAppear`. Promotion only.
    /// The reference window for the close check arrives separately through
    /// `settingsWindowDidConnect(_:)` — at `onAppear` time there is no reliable way to identify the
    /// window (see the type comment).
    func settingsWindowDidAppear() {
        apply(.regular)
    }

    /// The Settings view attached to its `NSWindow` — called by `SettingsWindowReader`
    /// (`viewDidMoveToWindow`). The window passed in is the Settings window (true by definition,
    /// since the view is inside it) — no guessing and no timing dependency. If the `Settings` scene
    /// creates a new `NSWindow` on reopen, the new view hierarchy calls again, so it follows; a
    /// repeated call with the same window only repeats the assignment, so it is idempotent.
    func settingsWindowDidConnect(_ window: NSWindow) {
        settingsWindow = window
    }

    private func apply(_ newPolicy: NSApplication.ActivationPolicy) {
        guard newPolicy != policy else { return }
        policy = newPolicy
        setPolicy(newPolicy)
        // Promotion must come with activate: a Settings window opened from the menu bar appears
        // without the app being activated, so raising only the policy leaves the window buried
        // behind other apps with just a Dock icon added (the same reason the reload-failure alert
        // calls `activate`). Demotion does not get it — focus should move on to the next app. The
        // self-pollution of the frontmost cache is harmless: the app really did become frontmost,
        // so the `NSWorkspace` notification puts in the same value anyway.
        if newPolicy == .regular { activate() }
    }
}
