/// `config.yaml` — the **sole owner** of per-app on/off. Profiles have no `enabled` field.
public struct GlobalConfig: Hashable, Sendable {
    /// bundle-id → intervention on/off. **An app not listed here is simply absent**; deciding its default is the consumer's (the app gate's) job.
    public let apps: [String: Bool]

    public init(apps: [String: Bool] = [:]) {
        self.apps = apps
    }
}
