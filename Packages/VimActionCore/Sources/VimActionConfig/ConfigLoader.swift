/// A parsed config snapshot.
///
/// There is no merging — the user's file is the final value, and the bundled defaults are only the seeded initial content.
public struct ConfigSnapshot: Hashable, Sendable {
    public let global: GlobalConfig
    /// bundle-id → that app's profile.
    public let profiles: [String: AppProfile]

    public init(global: GlobalConfig = GlobalConfig(), profiles: [String: AppProfile] = [:]) {
        self.global = global
        self.profiles = profiles
    }
}

public struct ConfigLoadResult: Hashable, Sendable {
    public let snapshot: ConfigSnapshot
    /// Entries ignored individually. Logging is the consumer's job.
    public let warnings: [ConfigWarning]
    /// Files that failed to parse as a whole — the snapshot treats them as absent.
    public let errors: [ConfigError]
}

/// Reads the config files and builds a snapshot.
///
/// Knows neither `Bundle` nor `FileManager` — file access goes only through the injected closure seam.
public struct ConfigLoader: Sendable {
    /// Read seam. Tests inject an in-memory implementation so the real `~/.config` is never touched.
    public struct FileSystem: Sendable {
        /// The text at the path. nil when missing or unreadable (logging permission problems is the app's job).
        public var readFile: @Sendable (String) -> String?
        /// The file **names** in the directory. An empty array when the directory does not exist.
        public var listDirectory: @Sendable (String) -> [String]

        public init(
            readFile: @escaping @Sendable (String) -> String?,
            listDirectory: @escaping @Sendable (String) -> [String]
        ) {
            self.readFile = readFile
            self.listDirectory = listDirectory
        }
    }

    private let configPath: String
    private let profilesDirectory: String
    private let fileSystem: FileSystem

    public init(configPath: String, profilesDirectory: String, fileSystem: FileSystem) {
        self.configPath = configPath
        self.profilesDirectory = profilesDirectory
        self.fileSystem = fileSystem
    }

    /// Reads and parses once. Hot reload is calling this again.
    public func load() -> ConfigLoadResult {
        var warnings: [ConfigWarning] = []
        var errors: [ConfigError] = []

        var global = GlobalConfig()
        if let yaml = fileSystem.readFile(configPath) {
            let outcome = GlobalConfigParser.parse(yaml, file: configPath)
            global = outcome.value ?? GlobalConfig()
            warnings += outcome.warnings
            if let error = outcome.error { errors.append(error) }
        }

        var profiles: [String: AppProfile] = [:]
        for fileName in fileSystem.listDirectory(profilesDirectory) {
            guard let bundleID = Self.bundleID(fromFileName: fileName) else { continue }
            let path = "\(profilesDirectory)/\(fileName)"
            guard let yaml = fileSystem.readFile(path) else { continue }

            let outcome = AppProfileParser.parse(yaml, file: path)
            // A profile that fails wholesale only makes that app absent — the other apps are unaffected.
            if let profile = outcome.value { profiles[bundleID] = profile }
            warnings += outcome.warnings
            if let error = outcome.error { errors.append(error) }
        }

        return ConfigLoadResult(
            snapshot: ConfigSnapshot(global: global, profiles: profiles),
            warnings: warnings,
            errors: errors
        )
    }

    /// Profile file name → bundle-id. Entries that are not `.yaml` are not profiles (skipped silently).
    private static func bundleID(fromFileName fileName: String) -> String? {
        let suffix = ".yaml"
        guard fileName.hasSuffix(suffix), fileName.count > suffix.count else { return nil }
        return String(fileName.dropLast(suffix.count))
    }
}
