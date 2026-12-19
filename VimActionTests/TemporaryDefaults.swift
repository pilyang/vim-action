//
//  TemporaryDefaults.swift
//  VimActionTests
//

import Foundation

/// Runs isolated in a temporary UserDefaults suite. Tests run in TEST_HOST (the app process), so
/// `.standard` is the real app domain — values persisted by real use (toggle off etc.) would
/// leak in and cause failures that depend on machine state. Every test that builds a controller should use this.
@MainActor
func withTemporaryDefaults<T>(_ body: (UserDefaults) throws -> T) rethrows -> T {
    let suiteName = "VimActionTests." + UUID().uuidString
    let defaults = UserDefaults(suiteName: suiteName)!
    defer { defaults.removePersistentDomain(forName: suiteName) }
    return try body(defaults)
}
