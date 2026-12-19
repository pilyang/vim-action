//
//  TestEnvironment.swift
//  VimAction
//

import Foundation

/// Whether unit tests launched through TEST_HOST are running. In this app TEST_HOST is the app
/// process itself, so tests must not install a live CGEventTap or run permission polling — the
/// tap installation paths (`bootstrap`, `startIfPermitted`) use this guard to block real-machine side effects.
func isRunningUnderXCTest() -> Bool {
    let env = ProcessInfo.processInfo.environment
    return env["XCTestConfigurationFilePath"] != nil || env["XCTestSessionIdentifier"] != nil
}
