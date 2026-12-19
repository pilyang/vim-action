//
//  AccessibilityPermissionMonitor.swift
//  VimAction
//

import AppKit
import ApplicationServices
import Observation
import os

/// Observes the Accessibility TCC permission state.
///
/// TCC keys on bundle ID + code-signing identity. With an Apple Development certificate (team set),
/// the grant survives rebuilds, but an ad-hoc signed build can end up "checkbox on but not trusted"
/// after every rebuild — recover by removing and re-adding the entry in System Settings, or with
/// `tccutil reset Accessibility dev.pilyang.VimAction`.
@MainActor
@Observable
final class AccessibilityPermissionMonitor {
    private(set) var isTrusted = false

    /// Called once at the not-granted → granted transition — triggers event tap installation.
    @ObservationIgnored var onGranted: (() -> Void)?

    @ObservationIgnored private var pollTimer: Timer?

    /// Refreshes the current state only, without a prompt.
    func refresh() {
        isTrusted = AXIsProcessTrusted()
    }

    /// Requests with the system permission prompt. The dialog appears only once per TCC state,
    /// so `openSystemSettings()` must be offered alongside as the retry path.
    func requestWithPrompt() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        isTrusted = AXIsProcessTrustedWithOptions(options)
        Logger.permission.info("Accessibility permission prompt requested (isTrusted=\(self.isTrusted))")
    }

    /// Deep-links to the Accessibility privacy pane in System Settings.
    func openSystemSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") else { return }
        NSWorkspace.shared.open(url)
    }

    /// Polls every second for the moment of the grant and continues onboarding without a restart.
    /// Stops itself once granted. (Revocation is not detected — on revocation macOS disables the tap,
    /// so that belongs to a later milestone.)
    func startPollingUntilGranted() {
        guard pollTimer == nil, !isTrusted else { return }
        pollTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { _ in
            // A Timer scheduled on the main actor fires on the main run loop.
            MainActor.assumeIsolated {
                self.pollOnce()
            }
        }
    }

    private func pollOnce() {
        guard AXIsProcessTrusted() else { return }
        isTrusted = true
        stopPolling()
        Logger.permission.info("Accessibility permission granted — continuing without restart")
        onGranted?()
    }

    private func stopPolling() {
        pollTimer?.invalidate()
        pollTimer = nil
    }
}
