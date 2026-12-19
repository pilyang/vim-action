//
//  ConfigStoreTests.swift
//  VimActionTests
//

import Foundation
import Testing
import VimActionConfig
@testable import VimAction

/// In-memory file system injected by the store tests — a mirror of the package's `FixtureSupport`
/// (duplicated because test targets do not share code). No test touches the real `~/.config`:
/// the `.live` seam is never used here.
/// (Tests run on a single thread and the seam closures are `@Sendable`, so this is `@unchecked`.)
private final class InMemoryFileSystem: @unchecked Sendable {
    var files: [String: String]
    var directories: Set<String> = []
    var unwritablePaths: Set<String> = []
    /// Whether the write seam **was called** — content comparison alone cannot catch "overwrite with the same bytes".
    var writtenPaths: [String] = []

    init(files: [String: String] = [:]) {
        self.files = files
    }

    var loaderFileSystem: ConfigLoader.FileSystem {
        ConfigLoader.FileSystem(
            readFile: { [self] path in files[path] },
            listDirectory: { [self] directory in
                files.keys
                    .filter { $0.hasPrefix(directory + "/") }
                    .map { String($0.dropFirst(directory.count + 1)) }
                    .filter { !$0.contains("/") }
            }
        )
    }

    var seederFileSystem: ConfigSeeder.FileSystem {
        ConfigSeeder.FileSystem(
            fileExists: { [self] path in files[path] != nil },
            createDirectory: { [self] path in
                directories.insert(path)
                return true
            },
            writeFile: { [self] path, contents in
                writtenPaths.append(path)
                guard !unwritablePaths.contains(path) else { return false }
                files[path] = contents
                return true
            }
        )
    }
}

private let configPath = "config/config.yaml"
private let profilesDirectory = "config/profiles"

@MainActor
private func makeStore(
    _ fileSystem: InMemoryFileSystem,
    bundledConfig: String? = nil,
    bundledProfiles: [String: String] = [:]
) -> ConfigStore {
    ConfigStore(
        configPath: configPath, profilesDirectory: profilesDirectory,
        loaderFileSystem: fileSystem.loaderFileSystem,
        seederFileSystem: fileSystem.seederFileSystem,
        bundledConfig: { bundledConfig },
        bundledProfiles: { bundledProfiles })
}

@MainActor
struct ConfigStoreTests {
    @Test("Seeding creates only missing files and leaves existing ones without reading their content")
    func seedingNeverTouchesExistingFiles() {
        let fileSystem = InMemoryFileSystem(files: [configPath: "apps:\n  user.app: false\n"])
        let store = makeStore(
            fileSystem,
            bundledConfig: "apps:\n  bundled.app: false\n",
            bundledProfiles: ["notion.id": "name: Notion\n"])

        store.seedAndLoad()

        #expect(fileSystem.files[configPath] == "apps:\n  user.app: false\n", "existing config untouched")
        #expect(fileSystem.files["\(profilesDirectory)/notion.id.yaml"] == "name: Notion\n")
        #expect(store.disabledBundleIDs == ["user.app"], "loading follows the user's file")
    }

    @Test("Only false entries in the apps map become the disable set")
    func disabledBundleIDsDerivation() {
        let fileSystem = InMemoryFileSystem(files: [
            configPath: "apps:\n  off.app: false\n  on.app: true\n"
        ])
        let store = makeStore(fileSystem)

        store.seedAndLoad()

        #expect(store.disabledBundleIDs == ["off.app"])
    }

    @Test("Profiles are converted for execution and looked up by bundle id — .noProfile when absent")
    func resolvedProfileLookup() {
        let fileSystem = InMemoryFileSystem(files: [
            "\(profilesDirectory)/com.tinyspeck.slackmacgap.yaml": """
            name: Slack
            actions:
              open_line: disabled
            """
        ])
        let store = makeStore(fileSystem)

        store.seedAndLoad()

        let slack = store.resolvedProfile(for: "com.tinyspeck.slackmacgap")
        #expect(slack.name == "Slack")
        #expect(slack.actionOverrides == [.openLine: .disabled])
        // Absence is **the value that carries the bundled default strategy** — not `.empty` (the re-lookup sentinel).
        #expect(store.resolvedProfile(for: "com.apple.TextEdit") == .noProfile)
        #expect(store.resolvedProfile(for: nil) == .noProfile)
    }

    /// The first load applies a partial snapshot even with errors — the loader treated broken files as
    /// absent, and there is no previous config to keep. The errors remain so the UI can show them.
    @Test("Whole-file error on first load — partial apply + errors exposed")
    func initialLoadAppliesPartialSnapshotDespiteErrors() {
        let fileSystem = InMemoryFileSystem(files: [
            configPath: "apps: [broken",
            "\(profilesDirectory)/notion.id.yaml": "name: Notion\n",
        ])
        let store = makeStore(fileSystem)

        store.seedAndLoad()

        #expect(store.errors.count == 1)
        #expect(store.errors.first?.file == configPath)
        #expect(store.disabledBundleIDs.isEmpty, "a broken config.yaml is treated as absent")
        #expect(store.resolvedProfile(for: "notion.id").name == "Notion", "intact files are applied")
    }

    /// The reload failure contract — **keep the last valid config** + expose the latest errors.
    /// (The rule that stops a single duplicate key in config.yaml from turning every off app back on.)
    @Test("A failed reload keeps the last valid snapshot")
    func failedReloadKeepsLastGoodSnapshot() {
        let fileSystem = InMemoryFileSystem(files: [configPath: "apps:\n  off.app: false\n"])
        let store = makeStore(fileSystem)
        store.seedAndLoad()
        #expect(store.disabledBundleIDs == ["off.app"])

        fileSystem.files[configPath] = "apps: [broken"
        let succeeded = store.reload()

        #expect(!succeeded)
        #expect(store.errors.count == 1, "errors are current so they can be shown to the user")
        #expect(store.disabledBundleIDs == ["off.app"], "last valid config kept")

        fileSystem.files[configPath] = "apps:\n  other.app: false\n"
        #expect(store.reload())
        #expect(store.errors.isEmpty)
        #expect(store.disabledBundleIDs == ["other.app"], "once fixed, the new value is applied")
    }

    @Test("Reload also picks up profile changes — a manual reload is the unit of change")
    func reloadRefreshesProfiles() {
        let fileSystem = InMemoryFileSystem(files: [
            "\(profilesDirectory)/notion.id.yaml": "scroll:\n  half_page_lines: 12\n"
        ])
        let store = makeStore(fileSystem)
        store.seedAndLoad()
        #expect(store.resolvedProfile(for: "notion.id").halfPageLines == 12)

        fileSystem.files["\(profilesDirectory)/notion.id.yaml"] = "scroll:\n  half_page_lines: 20\n"
        #expect(store.reload())

        #expect(store.resolvedProfile(for: "notion.id").halfPageLines == 20)
    }

    @Test("Per-entry warnings are exposed as values — what the app sends to logs and the UI")
    func warningsAreExposed() {
        let fileSystem = InMemoryFileSystem(files: [
            configPath: "apps:\n  some.app: maybe\n"
        ])
        let store = makeStore(fileSystem)

        store.seedAndLoad()

        #expect(!store.warnings.isEmpty)
        #expect(store.errors.isEmpty, "a per-entry warning is not a whole-file error")
    }
}

/// The write path of the 'Enable for This App' menu item. It is the only path that edits an existing file,
/// so most of the contract is **when it does not write** — not writing is asserted with `writtenPaths`, not
/// by comparing content (a regression that overwrites with the same bytes is not caught by content comparison).
@MainActor
struct AppEnableStoreTests {
    @Test("Writing an entry and reloading updates the disable set")
    func writesAndAppliesOnReload() {
        let fileSystem = InMemoryFileSystem(files: [configPath: "apps:\n  com.a: false\n"])
        let store = makeStore(fileSystem)
        store.seedAndLoad()

        #expect(store.setAppEnabled("com.b", enabled: false))

        #expect(fileSystem.files[configPath] == "apps:\n  com.a: false\n  com.b: false\n")
        #expect(store.disabledBundleIDs == ["com.a"], "writing alone does not apply it — reload is the unit of change")
        #expect(store.reload())
        #expect(store.disabledBundleIDs == ["com.a", "com.b"])
    }

    @Test("Re-enabling replaces the value instead of deleting the line — a trailing comment survives")
    func reenablingReplacesTheValue() {
        let fileSystem = InMemoryFileSystem(files: [configPath: "apps:\n  com.a: false # 내 메모\n"])
        let store = makeStore(fileSystem)
        store.seedAndLoad()

        #expect(store.setAppEnabled("com.a", enabled: true))

        #expect(fileSystem.files[configPath] == "apps:\n  com.a: true # 내 메모\n")
        #expect(store.reload())
        #expect(store.disabledBundleIDs.isEmpty)
    }

    /// Touching the file while running on the last valid config would mix with the original the user was trying to fix.
    @Test("In a config error state the write seam is not used at all")
    func refusesWhileConfigIsInError() {
        let fileSystem = InMemoryFileSystem(files: [configPath: "apps:\n  com.a: false\n"])
        let store = makeStore(fileSystem)
        store.seedAndLoad()
        fileSystem.files[configPath] = "apps:\n  com.a: false\n  com.a: true\n"
        #expect(!store.reload())

        #expect(!store.setAppEnabled("com.b", enabled: false))

        #expect(fileSystem.writtenPaths.isEmpty, "not using the write seam is the contract")
    }

    /// `nil` from the pure function is not a failure but "safely left alone" — the caller falls back to opening the file.
    @Test("A file that cannot be edited safely does not use the write seam")
    func refusesWhenTheEditIsUnsafe() {
        // Flow style — it parses (no error) but a line cannot be inserted.
        let fileSystem = InMemoryFileSystem(files: [configPath: "apps: {}\n"])
        let store = makeStore(fileSystem)
        store.seedAndLoad()
        #expect(store.errors.isEmpty)

        #expect(!store.setAppEnabled("com.a", enabled: false))

        #expect(fileSystem.writtenPaths.isEmpty)
    }

    @Test("A missing config.yaml is not created — the write is refused")
    func refusesWhenConfigIsMissing() {
        let fileSystem = InMemoryFileSystem()
        let store = makeStore(fileSystem)
        store.seedAndLoad()

        #expect(!store.setAppEnabled("com.a", enabled: false))

        #expect(fileSystem.writtenPaths.isEmpty)
    }

    @Test("A write failure returns false — the caller's reason to fall back")
    func reportsWriteFailure() {
        let fileSystem = InMemoryFileSystem(files: [configPath: "apps:\n  com.a: false\n"])
        fileSystem.unwritablePaths = [configPath]
        let store = makeStore(fileSystem)
        store.seedAndLoad()

        #expect(!store.setAppEnabled("com.b", enabled: false))

        #expect(fileSystem.files[configPath] == "apps:\n  com.a: false\n", "the original remains")
    }
}

/// The scaffold path of the 'Create/Open Profile' menu item. It takes the seeding path, which never touches
/// an existing file, so "existing files are not touched" is the whole contract.
@MainActor
struct ProfileScaffoldStoreTests {
    private let slack = "com.tinyspeck.slackmacgap"

    @Test("Without a profile it creates a scaffold and returns its path")
    func createsScaffoldWhenMissing() {
        let fileSystem = InMemoryFileSystem()
        let store = makeStore(fileSystem)

        let path = store.prepareProfileFile(for: slack)

        // The path the seeder builds internally must not diverge from the store's path composition.
        #expect(path == store.profilePath(for: slack))
        #expect(path == "\(profilesDirectory)/\(slack).yaml")
        #expect(fileSystem.files[path ?? ""]?.hasPrefix("#") == true)
    }

    /// If the scaffold wiped a user profile, the "the UI does not write YAML" decision itself would collapse.
    @Test("With an existing profile, writeFile is never called")
    func neverWritesOverExistingProfile() {
        let path = "\(profilesDirectory)/\(slack).yaml"
        let fileSystem = InMemoryFileSystem(files: [path: "name: My Slack\n"])
        let store = makeStore(fileSystem)

        #expect(store.prepareProfileFile(for: slack) == path)

        #expect(fileSystem.writtenPaths.isEmpty, "not using the write seam is the contract")
        #expect(fileSystem.files[path] == "name: My Slack\n")
    }

    @Test("A write failure returns nil — no attempt to open a missing file")
    func failedWriteReturnsNil() {
        let fileSystem = InMemoryFileSystem()
        fileSystem.unwritablePaths = ["\(profilesDirectory)/\(slack).yaml"]
        let store = makeStore(fileSystem)

        #expect(store.prepareProfileFile(for: slack) == nil)
    }

    /// The bundle id is the only place where a string coming from another process becomes a file path.
    @Test("A bundle id unusable as a file name is not written — nil")
    func rejectsUnusableBundleIDs() {
        let fileSystem = InMemoryFileSystem()
        let store = makeStore(fileSystem)

        #expect(store.prepareProfileFile(for: "../../etc/passwd") == nil)
        #expect(store.prepareProfileFile(for: ".hidden") == nil)
        #expect(store.prepareProfileFile(for: "") == nil)
        #expect(fileSystem.writtenPaths.isEmpty)
    }

    /// Whether the template passes the real parser — it goes through the loader, so the parse path matches production.
    @Test("A created scaffold reads back on reload as an empty profile without errors")
    func scaffoldReloadsCleanly() {
        let fileSystem = InMemoryFileSystem()
        let store = makeStore(fileSystem)
        store.seedAndLoad()

        _ = store.prepareProfileFile(for: slack)
        #expect(store.resolvedProfile(for: slack) == .noProfile, "creating it alone does not apply it")

        #expect(store.reload())
        #expect(store.errors.isEmpty)
        #expect(store.warnings.isEmpty, "all comments, so there are no entries to ignore either")
        #expect(store.appliedSnapshot.profiles[slack] != nil)
        // An all-comment file keeps the parser defaults, so its value must equal "no file".
        #expect(store.resolvedProfile(for: slack) == .noProfile, "an empty profile, so behavior is unchanged")
    }

    @Test("hasProfile returns whether the file exists — the basis for the menu title")
    func hasProfileReflectsDisk() {
        let fileSystem = InMemoryFileSystem()
        let store = makeStore(fileSystem)
        #expect(!store.hasProfile(for: slack))

        _ = store.prepareProfileFile(for: slack)

        #expect(store.hasProfile(for: slack))
    }
}

/// The contract of the scaffold template itself.
struct ProfileScaffoldTemplateTests {
    /// If even one active key were in it, merely clicking "Open Profile" would change that app's behavior.
    @Test("Every non-empty line is a comment — creating it does not change behavior")
    func everyLineIsCommented() {
        let lines = profileScaffoldYAML(bundleID: "com.apple.TextEdit")
            .split(separator: "\n", omittingEmptySubsequences: false)
            .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }

        #expect(!lines.isEmpty)
        #expect(lines.allSatisfy { $0.hasPrefix("#") })
    }

    @Test("The body names which app the file is for")
    func namesTheTargetApp() {
        #expect(profileScaffoldYAML(bundleID: "com.apple.TextEdit").contains("com.apple.TextEdit"))
    }
}

/// Status text shared by the menu bar and Settings — a pure function, so every branch is covered.
struct ConfigStatusTextTests {
    @Test("No errors — shows the profile count (singular/plural)")
    func showsProfileCount() {
        #expect(configStatusText(profileCount: 0, errors: []) == "Config: 0 profiles")
        #expect(configStatusText(profileCount: 1, errors: []) == "Config: 1 profile")
        #expect(configStatusText(profileCount: 2, errors: []) == "Config: 2 profiles")
    }

    @Test("1 error — shows the file name in place")
    func showsSingleErrorFile() {
        let error = ConfigError(file: "/home/user/.config/vim-action/config.yaml", message: "dup")
        #expect(configStatusText(profileCount: 3, errors: [error]) == "Config error — config.yaml")
    }

    @Test("Several errors — folds into a file count")
    func showsErrorFileCount() {
        let errors = [
            ConfigError(file: "a.yaml", message: "x"), ConfigError(file: "b.yaml", message: "y"),
        ]
        #expect(configStatusText(profileCount: 0, errors: errors) == "Config errors — 2 files")
    }
}

/// Derived text of the Settings "Configuration" section.
struct ConfigSectionTextTests {
    @Test("Disabled app list — None when empty, otherwise a sorted list")
    func disabledAppsListing() {
        #expect(disabledAppsText([]) == "None")
        #expect(disabledAppsText(["b.app", "a.app"]) == "a.app\nb.app")
    }

    @Test("Profile list — shows the name alongside when there is one")
    func profileListing() {
        #expect(profilesText([:]) == "None")
        #expect(
            profilesText([
                "notion.id": AppProfile(),
                "com.tinyspeck.slackmacgap": AppProfile(name: "Slack"),
            ]) == "com.tinyspeck.slackmacgap (Slack)\nnotion.id")
    }
}
