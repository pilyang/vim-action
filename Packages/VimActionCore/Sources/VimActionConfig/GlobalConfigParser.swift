import Yams

/// Reads the single `config.yaml` file.
///
/// Why Codable is not used: when one entry is wrong, **only that entry** must be dropped and the rest kept,
/// but Codable can only express failure of the whole file.
enum GlobalConfigParser {
    static func parse(_ yaml: String, file: String) -> ParseOutcome<GlobalConfig> {
        let collector = WarningCollector(file: file)

        let root: Node?
        switch composeRoot(yaml, file: file) {
        case .success(let node): root = node
        case .failure(let error): return .failed(error)
        }
        guard let root else { return .parsed(GlobalConfig(), []) }

        var apps: [String: Bool] = [:]
        forEachEntry(of: root, at: "", collector) { key, value, path in
            guard key == "apps" else { return false }  // M5 fields such as strategy and per_element fold into this
            forEachEntry(of: value, at: path, collector) { bundleID, value, path in
                if let enabled = boolValue(of: value, at: path, collector) {
                    apps[bundleID] = enabled
                }
                return true  // bundle-id is a free-form key, so there are no unknown keys
            }
            return true
        }

        return .parsed(GlobalConfig(apps: apps), collector.warnings)
    }
}
