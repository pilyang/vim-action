import Testing
import VimEngine

@testable import VimActionConfig

private let configPath = "/config/vim-action/config.yaml"
private let profilesDirectory = "/config/vim-action/profiles"

private func load(_ fileSystem: InMemoryFileSystem) -> ConfigLoadResult {
    ConfigLoader(
        configPath: configPath,
        profilesDirectory: profilesDirectory,
        fileSystem: fileSystem.loaderFileSystem
    ).load()
}

private let slackProfilePath = "\(profilesDirectory)/com.tinyspeck.slackmacgap.yaml"
private let notionProfilePath = "\(profilesDirectory)/notion.id.yaml"

@Test("reads config.yaml and profiles together")
func loadsConfigAndProfiles() {
    let result = load(
        InMemoryFileSystem(files: [
            configPath: "apps: { com.a: false }",
            slackProfilePath: "actions: { open_line: disabled }",
            notionProfilePath: "motions: { document_start: disabled }",
        ])
    )

    #expect(result.snapshot.global.apps == ["com.a": false])
    #expect(result.snapshot.profiles.keys.sorted() == ["com.tinyspeck.slackmacgap", "notion.id"])
    #expect(result.snapshot.profiles["com.tinyspeck.slackmacgap"]?.actions == [.openLine: .disabled])
    #expect(result.snapshot.profiles["notion.id"]?.motionOverride(for: .documentStart) == .disabled)
    #expect(result.warnings.isEmpty)
    #expect(result.errors.isEmpty)
}

@Test("no files at all gives an empty snapshot")
func loadsNothingWhenFilesAreAbsent() {
    let result = load(InMemoryFileSystem())

    #expect(result.snapshot == ConfigSnapshot())
    #expect(result.warnings.isEmpty)
    #expect(result.errors.isEmpty)
}

@Test("profiles are read even when only config.yaml is missing")
func loadsProfilesWithoutConfig() {
    let result = load(InMemoryFileSystem(files: [slackProfilePath: "name: Slack"]))

    #expect(result.snapshot.global.apps.isEmpty)
    #expect(result.snapshot.profiles["com.tinyspeck.slackmacgap"]?.name == "Slack")
}

@Test("bundle-id is the file name minus .yaml, with case preserved")
func derivesBundleIDFromFileName() {
    let result = load(InMemoryFileSystem(files: ["\(profilesDirectory)/com.Foo.Bar.yaml": "name: Foo"]))

    #expect(result.snapshot.profiles.keys.sorted() == ["com.Foo.Bar"])
}

@Test("non-.yaml entries in the profile directory are skipped silently")
func skipsNonYAMLEntries() {
    let result = load(
        InMemoryFileSystem(files: [
            "\(profilesDirectory)/README.md": "# Notes",
            "\(profilesDirectory)/notes.txt": "memo",
            "\(profilesDirectory)/com.a.yml": "name: wrong extension",
            slackProfilePath: "name: Slack",
        ])
    )

    #expect(result.snapshot.profiles.keys.sorted() == ["com.tinyspeck.slackmacgap"])
    #expect(result.warnings.isEmpty)
    #expect(result.errors.isEmpty)
}

/// The loader side of the invariant that a config error never kills the whole Vim layer.
@Test("one broken profile does not kill the rest")
func brokenProfileDoesNotKillOthers() {
    let result = load(
        InMemoryFileSystem(files: [
            configPath: "apps: { com.a: true }",
            slackProfilePath: "motions:\n  - x\n bad: :",
            notionProfilePath: "name: Notion",
        ])
    )

    #expect(result.snapshot.global.apps == ["com.a": true])
    #expect(result.snapshot.profiles.keys.sorted() == ["notion.id"])
    #expect(result.errors.map(\.file) == [slackProfilePath])
}

@Test("a broken config.yaml is treated as absent — profiles survive")
func brokenConfigIsTreatedAsAbsent() {
    let result = load(
        InMemoryFileSystem(files: [
            configPath: "apps:\n  - x\n bad: :",
            slackProfilePath: "name: Slack",
        ])
    )

    #expect(result.snapshot.global.apps.isEmpty)
    #expect(result.snapshot.profiles["com.tinyspeck.slackmacgap"]?.name == "Slack")
    #expect(result.errors.map(\.file) == [configPath])
}

@Test("warnings carry the path of the file the entry came from")
func warningsCarryTheirFilePath() {
    let result = load(
        InMemoryFileSystem(files: [
            configPath: "strategy: auto",
            slackProfilePath: "motions: { document_end: [Cmd-Up] }",
        ])
    )

    #expect(
        Set(result.warnings) == [
            ConfigWarning(file: configPath, path: "strategy", kind: .unknownKey),
            ConfigWarning(
                file: slackProfilePath,
                path: "motions.document_end[0]",
                kind: .invalidKeyStroke("Cmd-Up")
            ),
        ]
    )
}
