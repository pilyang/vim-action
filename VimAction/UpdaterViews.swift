//
//  UpdaterViews.swift
//  VimAction
//

import Combine
import Sparkle
import SwiftUI

/// Sparkle's official SwiftUI integration pattern — subscribes to `canCheckForUpdates` (KVO) and
/// disables the button while a check is in progress. Sparkle publishes its state through KVO, not
/// Observation, so a Combine bridge is needed (the only reason to depart from the app's
/// @Observable convention).
final class CheckForUpdatesViewModel: ObservableObject {
    @Published var canCheckForUpdates = false

    init(updater: SPUUpdater) {
        updater.publisher(for: \.canCheckForUpdates)
            .assign(to: &$canCheckForUpdates)
    }
}

/// The "Check for Updates…" button — shared by the menu bar menu and the Settings About tab. All UI
/// after the click (the found dialog, download progress, install, relaunch) is Sparkle's standard UI.
struct CheckForUpdatesView: View {
    @ObservedObject private var viewModel: CheckForUpdatesViewModel
    private let updater: SPUUpdater

    init(updater: SPUUpdater) {
        self.updater = updater
        viewModel = CheckForUpdatesViewModel(updater: updater)
    }

    var body: some View {
        Button("Check for Updates…", action: updater.checkForUpdates)
            .disabled(!viewModel.canCheckForUpdates)
    }
}

/// Automatic update check toggle — the @State + onChange pattern of Sparkle's official example.
/// Sparkle owns the persistence of the value (UserDefaults `SUEnableAutomaticChecks`); this only
/// reads and writes it. Even if the user has not yet answered Sparkle's first consent prompt (on
/// the second launch), turning this toggle on records consent by itself and the prompt no longer
/// appears.
///
/// Not forcing automatic checks on by default is a choice, not an omission — it avoids background
/// network requests without consent, and Sparkle's standard prompt asks for consent with no extra
/// code.
struct UpdaterSettingsToggle: View {
    private let updater: SPUUpdater
    @State private var automaticallyChecksForUpdates: Bool

    init(updater: SPUUpdater) {
        self.updater = updater
        automaticallyChecksForUpdates = updater.automaticallyChecksForUpdates
    }

    var body: some View {
        Toggle("Automatically check for updates", isOn: $automaticallyChecksForUpdates)
            .onChange(of: automaticallyChecksForUpdates) { _, newValue in
                updater.automaticallyChecksForUpdates = newValue
            }
    }
}
