//
//  ConfigFileSystem.swift
//  VimAction
//

import Foundation
import VimActionConfig

/// Real implementations of `VimActionConfig`'s file system seams — the package does not know
/// `FileManager` (the no-Foundation invariant), so all real IO is injected from here. Tests inject
/// their own in-memory seams, so these `.live`s are used only on the production path.
nonisolated extension ConfigLoader.FileSystem {
    static let live = ConfigLoader.FileSystem(
        readFile: { try? String(contentsOfFile: $0, encoding: .utf8) },
        listDirectory: { (try? FileManager.default.contentsOfDirectory(atPath: $0)) ?? [] }
    )
}

nonisolated extension ConfigSeeder.FileSystem {
    static let live = ConfigSeeder.FileSystem(
        fileExists: { FileManager.default.fileExists(atPath: $0) },
        createDirectory: {
            (try? FileManager.default.createDirectory(
                atPath: $0, withIntermediateDirectories: true
            )) != nil
        },
        writeFile: { path, contents in
            (try? contents.write(toFile: path, atomically: true, encoding: .utf8)) != nil
        }
    )
}
