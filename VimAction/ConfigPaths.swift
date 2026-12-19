//
//  ConfigPaths.swift
//  VimAction
//

import Foundation

/// Config root `~/.config/vim-action/` — not `~/Library/Application Support`, because these
/// files are managed in dotfiles and edited by hand (`20260802_config-files-user-owned-yaml.md`).
/// The app is unsandboxed (the event tap requires it), so `NSHomeDirectory()` is the real home.
nonisolated enum ConfigPaths {
    static var directory: String { NSHomeDirectory() + "/.config/vim-action" }
    static var configPath: String { directory + "/config.yaml" }
    static var profilesDirectory: String { directory + "/profiles" }
}
