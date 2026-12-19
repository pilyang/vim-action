/// A warning that one config entry was ignored.
///
/// **Returned as a value, not logged** — this package knows nothing of os.log; logging is the consumer's (the app's) job.
public struct ConfigWarning: Hashable, Sendable {
    public enum Kind: Hashable, Sendable {
        /// A key not in the schema. Unknown motion and action names land here too — `path` says which.
        /// Remaining M5 fields (`per_element`) written ahead of time also fold into this path (forward compatibility).
        case unknownKey
        /// Type mismatch, out of range, or empty sequence. The associated value is the offending original text.
        case invalidValue(String)
        /// Failed to parse a `[modifier-]key` token. The associated value is the original token (`Cmd-Down`, etc.).
        case invalidKeyStroke(String)
    }

    /// Path of the file the warning came from.
    public let file: String
    /// Entry path — `apps.com.foo`, `scroll.half_page_lines`, `motions.document_end[1]`.
    /// An empty string means the file's top level.
    public let path: String
    public let kind: Kind

    public init(file: String, path: String, kind: Kind) {
        self.file = file
        self.path = path
        self.kind = kind
    }
}

/// A whole-file parse failure. That file is **treated as absent** and this value is returned alongside.
///
/// "Keep the last valid config" is the policy of whoever receives this value (hot reload), not this layer's responsibility.
public struct ConfigError: Hashable, Sendable, Error {
    public let file: String
    /// The error description Yams gave.
    public let message: String

    public init(file: String, message: String) {
        self.file = file
        self.message = message
    }
}
