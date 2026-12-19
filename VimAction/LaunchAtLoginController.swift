//
//  LaunchAtLoginController.swift
//  VimAction
//

import Foundation
import Observation
import ServiceManagement
import os

/// Launch at login — the owner of the `SMAppService.mainApp` registration.
///
/// **Stores no state.** The single source of truth for the displayed value is
/// `SMAppService.mainApp.status`, with no UserDefaults mirror: the user can turn it off in System
/// Settings > General > Login Items without any notification, so a mirror would at once allow a
/// state where "the toggle is on but the app does not actually launch". So the system is asked
/// again every time (whenever the Settings window opens — `AppState.settingsWindowDidAppear`).
///
/// Only `.enabled` is on — `.requiresApproval` (the user turned it off) and `.notFound` both mean
/// the app does not actually launch at login, so showing them as on would be a lie.
///
/// Opt-in, with no implicit registration path — registering a login item nobody asked for betrays
/// the user. The `SMAppService.loginItem(identifier:)` helper is not used: the app itself is the
/// background app, so there is nothing else to launch.
@MainActor
@Observable
final class LaunchAtLoginController {
    /// Derived from the last registration status read. A snapshot of system state, not a stored
    /// setting.
    private(set) var isEnabled = false

    /// Why the last register/unregister failed, if it did — the Behavior section of the Settings
    /// window shows it inline. Follows the repo convention that a click must never become a silent
    /// no-op (the NSAlert fallback of `setAppEnabled`), but since the window is already open on
    /// this path, it reports at the spot that was clicked instead of in a modal.
    private(set) var failureMessage: String?

    /// All three seams are injection points — tests must not change the real login items of the
    /// development machine. (`currentStatus` alone is a read with no side effects, so calling the
    /// real one from previews and tests is harmless.)
    private let currentStatus: @MainActor () -> SMAppService.Status
    private let register: @MainActor () throws -> Void
    private let unregister: @MainActor () throws -> Void

    init(
        currentStatus: @escaping @MainActor () -> SMAppService.Status = {
            SMAppService.mainApp.status
        },
        register: @escaping @MainActor () throws -> Void = { try SMAppService.mainApp.register() },
        unregister: @escaping @MainActor () throws -> Void = {
            try SMAppService.mainApp.unregister()
        }
    ) {
        self.currentStatus = currentStatus
        self.register = register
        self.unregister = unregister
    }

    /// Reads the registration status again. Called every time the Settings window opens, so it is
    /// idempotent, and a change made in System Settings in the meantime is caught up here. Also
    /// clears the last failure message — reopening the window is a fresh look.
    func refresh() {
        isEnabled = currentStatus() == .enabled
        failureMessage = nil
    }

    /// Called by the toggle. **The re-read status, not the requested value, decides the result** —
    /// on failure the toggle simply returns to where it was.
    func setEnabled(_ enabled: Bool) {
        do {
            try enabled ? register() : unregister()
            refresh()
        } catch {
            let attempt: String = enabled ? "register" : "unregister"
            Logger.launchAtLogin.error(
                "Login item \(attempt, privacy: .public) failed: \(error.localizedDescription, privacy: .public)"
            )
            refresh()
            failureMessage =
                enabled
                ? "Couldn't turn this on. Open System Settings › General › Login Items and allow VimAction there."
                : "Couldn't turn this off. Remove VimAction from System Settings › General › Login Items."
        }
    }
}
