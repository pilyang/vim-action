import Foundation
import Testing

/// Also enforces, with a test, the invariant that engine sources must not import macOS frameworks.
///
/// Not declaring target dependencies (build system) is the first line of defense; this test is the second.
/// Even if someone links `AppKit` into the `.target` or adds a conditional import, it is caught here.
enum EngineSourceGuard {
    /// macOS/graphics/AX frameworks that must not enter the engine.
    static let forbiddenImports = [
        "AppKit", "Cocoa", "ApplicationServices", "CoreGraphics",
        "Carbon", "SwiftUI", "UIKit", "IOKit",
    ]

    /// Finds the `Sources/VimEngine` directory relative to this test file (`#filePath`).
    static func sourcesDirectory(from testFile: String) -> URL {
        URL(fileURLWithPath: testFile)  // .../Tests/VimEngineTests/EngineInvariantTests.swift
            .deletingLastPathComponent()  // .../Tests/VimEngineTests
            .deletingLastPathComponent()  // .../Tests
            .deletingLastPathComponent()  // package root
            .appendingPathComponent("Sources/VimEngine")
    }
}

@Test
func engineSourcesHaveNoMacOSImports() throws {
    let sourcesDir = EngineSourceGuard.sourcesDirectory(from: #filePath)

    // Enumerate recursively so the invariant still holds if the sources are split into subfolders.
    let enumerator = try #require(
        FileManager.default.enumerator(at: sourcesDir, includingPropertiesForKeys: nil),
        "cannot enumerate the engine source directory: \(sourcesDir.path)"
    )
    let files = enumerator
        .compactMap { $0 as? URL }
        .filter { $0.pathExtension == "swift" }

    #expect(!files.isEmpty, "found no .swift files in the engine source directory: \(sourcesDir.path)")

    for file in files {
        let source = try String(contentsOf: file, encoding: .utf8)
        for framework in EngineSourceGuard.forbiddenImports {
            let hasImport =
                source
                .split(separator: "\n")
                .contains {
                    $0.trimmingCharacters(in: .whitespaces).hasPrefix("import \(framework)")
                }
            #expect(!hasImport, "\(file.lastPathComponent) imports a forbidden framework: \(framework)")
        }
    }
}
