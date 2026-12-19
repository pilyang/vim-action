import Testing

@testable import VimActionConfig

private let root = "/config/vim-action"
private let configPath = "\(root)/config.yaml"
private let profilesDirectory = "\(root)/profiles"
private let slackPath = "\(profilesDirectory)/com.tinyspeck.slackmacgap.yaml"

private let bundledConfig = "apps: { com.microsoft.VSCode: false }"
private let bundledProfiles = ["com.tinyspeck.slackmacgap": "actions: { open_line: disabled }"]

private func seed(_ fileSystem: InMemoryFileSystem) -> [String: ConfigSeeder.Outcome] {
    ConfigSeeder(
        configPath: configPath,
        profilesDirectory: profilesDirectory,
        fileSystem: fileSystem.seederFileSystem
    ).seed(config: bundledConfig, profiles: bundledProfiles)
}

@Test("copies everything when no files exist")
func seedsMissingFiles() {
    let fileSystem = InMemoryFileSystem()

    let outcomes = seed(fileSystem)

    #expect(outcomes == [configPath: .written, slackPath: .written])
    #expect(fileSystem.files[configPath] == bundledConfig)
    #expect(fileSystem.files[slackPath] == bundledProfiles.values.first)
}

/// "Keep it as is if it already exists" is this layer's core contract — it never overwrites what the user edited.
@Test("an existing file is left as is without looking at its contents")
func keepsExistingFilesUntouched() {
    let userEdited = "apps: { com.microsoft.VSCode: true }  # turned it back on myself"
    let fileSystem = InMemoryFileSystem(files: [configPath: userEdited])

    let outcomes = seed(fileSystem)

    #expect(outcomes == [configPath: .skippedExisting, slackPath: .written])
    #expect(fileSystem.files[configPath] == userEdited)
}

@Test("a second seeding changes nothing")
func seedingIsIdempotent() {
    let fileSystem = InMemoryFileSystem()

    _ = seed(fileSystem)
    let outcomes = seed(fileSystem)

    #expect(outcomes == [configPath: .skippedExisting, slackPath: .skippedExisting])
}

@Test("creates parent directories before writing")
func createsParentDirectories() {
    let fileSystem = InMemoryFileSystem()

    _ = seed(fileSystem)

    #expect(fileSystem.directories == [root, profilesDirectory])
}

/// A write failure is a value, not a throw — a seeding failure must not block app launch.
@Test("a write failure reports only that file as failed")
func reportsWriteFailurePerFile() {
    let fileSystem = InMemoryFileSystem()
    fileSystem.unwritablePaths = [configPath]

    let outcomes = seed(fileSystem)

    #expect(outcomes == [configPath: .failed, slackPath: .written])
    #expect(fileSystem.files[slackPath] != nil)
}

@Test("does nothing when there is no bundled content")
func seedsNothingWithoutBundledContent() {
    let fileSystem = InMemoryFileSystem()

    let outcomes = ConfigSeeder(
        configPath: configPath,
        profilesDirectory: profilesDirectory,
        fileSystem: fileSystem.seederFileSystem
    ).seed(config: nil, profiles: [:])

    #expect(outcomes.isEmpty)
    #expect(fileSystem.files.isEmpty)
    #expect(fileSystem.directories.isEmpty)
}
