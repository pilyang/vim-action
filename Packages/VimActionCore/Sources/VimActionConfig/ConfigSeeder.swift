/// **Copies** the bundled defaults into the user config directory **as initial values**.
///
/// The bundled defaults are not a layer underneath the user's files — they only fill in missing files, and **an existing
/// file is left as is without looking at its contents**. So the user can delete default entries rather than merely override them.
///
/// The cost: later versions cannot update entries *inside* an existing file (newly added profile *files*
/// still arrive through per-file seeding).
///
/// Knows neither `Bundle` nor `FileManager` — the bundled content is injected as strings and writes go through a seam.
public struct ConfigSeeder: Sendable {
    /// Write seam. Tests inject an in-memory implementation so the real `~/.config` is never touched.
    public struct FileSystem: Sendable {
        public var fileExists: @Sendable (String) -> Bool
        /// Creates intermediate directories too. Already existing counts as success.
        public var createDirectory: @Sendable (String) -> Bool
        public var writeFile: @Sendable (String, String) -> Bool

        public init(
            fileExists: @escaping @Sendable (String) -> Bool,
            createDirectory: @escaping @Sendable (String) -> Bool,
            writeFile: @escaping @Sendable (String, String) -> Bool
        ) {
            self.fileExists = fileExists
            self.createDirectory = createDirectory
            self.writeFile = writeFile
        }
    }

    public enum Outcome: Hashable, Sendable {
        case written
        /// Already existed, so it was left alone — the normal path.
        case skippedExisting
        /// Creating the directory or writing failed. A seeding failure must not block app launch, so it is returned as a value.
        case failed
    }

    private let configPath: String
    private let profilesDirectory: String
    private let fileSystem: FileSystem

    public init(configPath: String, profilesDirectory: String, fileSystem: FileSystem) {
        self.configPath = configPath
        self.profilesDirectory = profilesDirectory
        self.fileSystem = fileSystem
    }

    /// Seeds the bundled content and returns the result per path. Logging is the consumer's job.
    ///
    /// - Parameters:
    ///   - config: The bundled `config.yaml` content.
    ///   - profiles: bundle-id → bundled profile YAML.
    public func seed(config: String?, profiles: [String: String]) -> [String: Outcome] {
        var outcomes: [String: Outcome] = [:]

        if let config {
            outcomes[configPath] = seedFile(at: configPath, contents: config)
        }
        for (bundleID, yaml) in profiles {
            let path = "\(profilesDirectory)/\(bundleID).yaml"
            outcomes[path] = seedFile(at: path, contents: yaml)
        }

        return outcomes
    }

    private func seedFile(at path: String, contents: String) -> Outcome {
        guard !fileSystem.fileExists(path) else { return .skippedExisting }
        guard let directory = Self.parentDirectory(of: path),
            fileSystem.createDirectory(directory)
        else { return .failed }
        return fileSystem.writeFile(path, contents) ? .written : .failed
    }

    private static func parentDirectory(of path: String) -> String? {
        guard let separator = path.lastIndex(of: "/") else { return nil }
        return String(path[path.startIndex..<separator])
    }
}
