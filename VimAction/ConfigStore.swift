//
//  ConfigStore.swift
//  VimAction
//

import Foundation
import Observation
import os
import VimActionConfig

/// The app-side owner of the `~/.config/vim-action/` config — performs seeding, loading and
/// reloading, and holds the result in the form the execution path consumes (`ResolvedProfile` and
/// the disable set).
///
/// `VimActionConfig` knows nothing of Bundle, FileManager or os.log — this is where the real IO
/// seams are injected and **the single point that sends warnings and errors to os.log**. Without
/// it, a user's typo would be silently ignored. A log is not enough for a `ConfigError` (a whole
/// file invalid), so the UI (the menu status line, Settings, the reload alert) reads it directly.
///
/// init does no IO — `AppState` is also created under XCTest and #Preview. The only IO is
/// `seedAndLoad()` (bootstrap, behind the XCTest guard) and `reload()` (menu trigger).
@MainActor
@Observable
final class ConfigStore {
    private let seeder: ConfigSeeder
    private let loader: ConfigLoader
    /// The app-side source for building profile paths. **It must be an injected value** —
    /// referencing `ConfigPaths` directly would make unit tests create files in the real
    /// `~/.config/vim-action/profiles`.
    private let profilesDirectory: String
    /// The path from which `setAppEnabled` reads the text to edit — injected for the same reason.
    private let configPath: String
    /// For the existence check before creating a scaffold + the write seam of `setAppEnabled`.
    private let seederFileSystem: ConfigSeeder.FileSystem
    /// The seam through which `setAppEnabled` reads the original before editing — it sees the
    /// file through the same eyes as the loader.
    private let loaderFileSystem: ConfigLoader.FileSystem
    private let bundledConfig: () -> String?
    private let bundledProfiles: () -> [String: String]

    /// The last **applied** snapshot — if a reload fails, the previous valid config stays.
    private(set) var appliedSnapshot = ConfigSnapshot()
    /// The form the execution path consumes — converted once on load (see `ResolvedProfile`).
    private(set) var resolvedProfiles: [String: ResolvedProfile] = [:]
    /// Warnings and errors of the last load — always current, whether or not it was applied (the
    /// values the UI shows).
    private(set) var warnings: [ConfigWarning] = []
    private(set) var errors: [ConfigError] = []

    private var hasAppliedOnce = false

    init(
        configPath: String = ConfigPaths.configPath,
        profilesDirectory: String = ConfigPaths.profilesDirectory,
        loaderFileSystem: ConfigLoader.FileSystem = .live,
        seederFileSystem: ConfigSeeder.FileSystem = .live,
        bundledConfig: @escaping () -> String? = BundledConfig.config,
        bundledProfiles: @escaping () -> [String: String] = BundledConfig.profiles
    ) {
        seeder = ConfigSeeder(
            configPath: configPath, profilesDirectory: profilesDirectory,
            fileSystem: seederFileSystem
        )
        loader = ConfigLoader(
            configPath: configPath, profilesDirectory: profilesDirectory,
            fileSystem: loaderFileSystem
        )
        self.profilesDirectory = profilesDirectory
        self.configPath = configPath
        self.seederFileSystem = seederFileSystem
        self.loaderFileSystem = loaderFileSystem
        self.bundledConfig = bundledConfig
        self.bundledProfiles = bundledProfiles
    }

    /// Apps set to `false` in the `config.yaml` `apps` map — pushed to `FrontmostAppGate`.
    /// An app missing from the map is simply absent (on by default); the decision policy belongs
    /// to the gate.
    var disabledBundleIDs: Set<String> {
        Set(appliedSnapshot.global.apps.filter { !$0.value }.keys)
    }

    /// Profile lookup at key-input time — only a dictionary read (the lightweight-callback
    /// invariant).
    ///
    /// Absence is `.noProfile`, not `.empty` — an app without a profile must run on the **bundled
    /// default strategy**, and `.empty` is a sentinel that says nothing about that axis
    /// (`ResolvedProfile`).
    func resolvedProfile(for bundleID: String?) -> ResolvedProfile {
        guard let bundleID else { return .noProfile }
        return resolvedProfiles[bundleID] ?? .noProfile
    }

    /// The app's profile file path. It must have the same format as the path `ConfigSeeder` builds
    /// internally, and `ConfigStoreTests` guards that agreement.
    func profilePath(for bundleID: String) -> String {
        "\(profilesDirectory)/\(bundleID).yaml"
    }

    /// Whether the menu item title is 'Open' or 'Create' — asked through the same seam as writes.
    func hasProfile(for bundleID: String) -> Bool {
        seederFileSystem.fileExists(profilePath(for: bundleID))
    }

    /// Entry point of the menu's 'open profile'. Returns the file's path if it exists; otherwise
    /// creates a comment-only scaffold and then returns the path.
    ///
    /// Writing takes **the same path** as seeding (`ConfigSeeder.seed`) — the seeder returns
    /// `.skippedExisting` without looking at the content when `fileExists`, so the "never modify an
    /// existing file" invariant is not reimplemented here. No reload after creation: everything is
    /// commented out, so there is nothing to apply, and "edit, then Reload Config" is the existing
    /// contract.
    ///
    /// - Returns: The path to open. nil on a write failure or for a bundle id unusable as a file
    ///   name.
    func prepareProfileFile(for bundleID: String) -> String? {
        // The bundle id is the only point where a string from another process becomes a file path.
        guard !bundleID.isEmpty, !bundleID.contains("/"), !bundleID.hasPrefix(".") else {
            Logger.config.error("bundle id unusable as a profile file name — \(bundleID, privacy: .public)")
            return nil
        }
        let path = profilePath(for: bundleID)
        let outcomes = seeder.seed(
            config: nil, profiles: [bundleID: profileScaffoldYAML(bundleID: bundleID)])
        switch outcomes[path] {
        case .written:
            Logger.config.notice("profile scaffold created — \(path, privacy: .public)")
        case .failed, nil:
            Logger.config.error("profile scaffold creation failed — \(path, privacy: .public)")
            return nil
        case .skippedExisting:
            break  // Normal — open the existing file as is
        }
        return path
    }

    /// Entry point of the menu's 'Enable for This App' — changes only that app's entry in
    /// `config.yaml` by a line edit. It does not apply the change: one change is complete only when
    /// the caller follows up with a reload.
    ///
    /// Writing **does not go through the seeder**. `ConfigSeeder` is the "never modify an existing
    /// file" path, the exact opposite purpose — this is the only path that modifies an existing
    /// file, and it defends in three layers instead: it does not write in an error state, the pure
    /// function returns `nil` when the edit is ambiguous, and every failure goes up to the caller
    /// as `false`, which falls back to opening the file.
    ///
    /// - Returns: Whether the file actually changed. On `false` the file is untouched.
    func setAppEnabled(_ bundleID: String, enabled: Bool) -> Bool {
        // Touching the file while running on the previous valid config would mix our edit into
        // the original the user was trying to fix. Letting them open and fix it is the right call.
        guard errors.isEmpty else {
            Logger.config.notice("config error state — app on/off write refused (\(bundleID, privacy: .public))")
            return false
        }
        guard let yaml = loaderFileSystem.readFile(configPath) else {
            Logger.config.error("cannot read config.yaml, app on/off write aborted — \(self.configPath, privacy: .public)")
            return false
        }
        guard let edited = settingAppEnabled(in: yaml, bundleID: bundleID, enabled: enabled) else {
            // nil is not a failure but "safely left untouched" — an ambiguous file such as one with
            // duplicate keys.
            Logger.config.notice("config.yaml cannot be edited safely — \(bundleID, privacy: .public)")
            return false
        }
        guard seederFileSystem.writeFile(configPath, edited) else {
            Logger.config.error("config.yaml write failed — \(self.configPath, privacy: .public)")
            return false
        }
        Logger.config.notice(
            "app on/off written — \(bundleID, privacy: .public) = \(enabled, privacy: .public)")
        return true
    }

    /// Once at bootstrap: seed the bundled default files (missing files only — existing files stay
    /// as they are, content unread), then the first load.
    func seedAndLoad() {
        let outcomes = seeder.seed(config: bundledConfig(), profiles: bundledProfiles())
        for (path, outcome) in outcomes.sorted(by: { $0.key < $1.key }) {
            switch outcome {
            case .written:
                Logger.config.notice("default config seeded — \(path, privacy: .public)")
            case .failed:
                Logger.config.error("default config seeding failed — \(path, privacy: .public)")
            case .skippedExisting:
                break  // Normal — respect the user's ownership of the file
            }
        }
        load()
    }

    /// Trigger of the menu's 'Reload Config'. Returns whether there were no whole-file errors — on
    /// failure the previous valid config stays, and the caller (the menu) shows the error to the
    /// user.
    @discardableResult
    func reload() -> Bool { load() }

    @discardableResult
    private func load() -> Bool {
        let result = loader.load()
        warnings = result.warnings
        errors = result.errors
        for warning in result.warnings {
            Logger.config.notice(
                "config entry ignored — \(warning.file, privacy: .public) \(warning.path, privacy: .public): \(self.describe(warning.kind), privacy: .public)"
            )
        }
        for error in result.errors {
            Logger.config.error(
                "config file invalid — \(error.file, privacy: .public): \(error.message, privacy: .public)"
            )
        }
        // On errors, keep the previous valid snapshot. But **the first load applies even a partial
        // snapshot** — the loader has already treated broken files as absent, and there is no
        // previous config to keep.
        if result.errors.isEmpty || !hasAppliedOnce {
            apply(result.snapshot)
        }
        return result.errors.isEmpty
    }

    private func apply(_ snapshot: ConfigSnapshot) {
        appliedSnapshot = snapshot
        resolvedProfiles = snapshot.profiles.mapValues(ResolvedProfile.init)
        hasAppliedOnce = true
        Logger.config.info(
            "config applied — off \(self.disabledBundleIDs.count) apps, \(snapshot.profiles.count) profiles"
        )
    }

    private func describe(_ kind: ConfigWarning.Kind) -> String {
        switch kind {
        case .unknownKey: return "unknown key"
        case .invalidValue(let raw): return "invalid value '\(raw)'"
        case .invalidKeyStroke(let token): return "invalid key token '\(token)'"
        }
    }
}

/// The one-line config status shared by the menu bar status line and Settings. A pure function —
/// unit tests cover every branch (the same pattern as the status text functions of
/// `SettingsView`).
nonisolated func configStatusText(profileCount: Int, errors: [ConfigError]) -> String {
    switch errors.count {
    case 0:
        return profileCount == 1 ? "Config: 1 profile" : "Config: \(profileCount) profiles"
    case 1:
        return "Config error — \((errors[0].file as NSString).lastPathComponent)"
    default:
        return "Config errors — \(errors.count) files"
    }
}
