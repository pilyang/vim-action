//
//  BundledConfig.swift
//  VimAction
//

import Foundation
import os

/// Reads the default config files bundled with the app — `ConfigSeeder` does not know `Bundle`,
/// so the app takes them out as strings and passes them in. The sources are the 3 yaml files
/// under `VimAction/BundledConfig/`.
///
/// The bundled defaults are not a merge layer but **initial contents for first-launch seeding**
/// (`20260802_config-files-user-owned-yaml.md`) — runtime behavior always reads only the user's
/// files in `~/.config/vim-action/`.
nonisolated enum BundledConfig {
    /// Apps with a bundled profile — removes a risk right after install (Slack's Return = send) +
    /// serves as a real example document when writing a profile
    /// (`20260802_config-files-user-owned-yaml.md`).
    static let profileBundleIDs = ["com.tinyspeck.slackmacgap", "notion.id"]

    static func config() -> String? {
        read(resource: "config")
    }

    static func profiles() -> [String: String] {
        var profiles: [String: String] = [:]
        for bundleID in profileBundleIDs {
            if let contents = read(resource: bundleID) {
                profiles[bundleID] = contents
            }
        }
        return profiles
    }

    /// A missing resource is not a user condition but a **packaging bug** — if seeding silently
    /// drops out, the first-launch default behavior (the off list, Slack protection) disappears
    /// entirely, so it is logged as an error.
    private static func read(resource name: String) -> String? {
        guard let url = Bundle.main.url(forResource: name, withExtension: "yaml"),
            let contents = try? String(contentsOf: url, encoding: .utf8)
        else {
            Logger.config.error("Bundled default resource missing — \(name, privacy: .public).yaml (packaging bug)")
            return nil
        }
        return contents
    }
}
