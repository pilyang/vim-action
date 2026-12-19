//
//  Logging.swift
//  VimAction
//

import os

/// `nonisolated` is required — the project's default isolation is MainActor, so left alone these
/// constants would be bound to MainActor, and every log from a nonisolated path such as the tap
/// callback or the kill tap's dedicated thread would raise an isolation warning. `Logger` is
/// Sendable and is meant to be used from any context.
nonisolated extension Logger {
    /// Subsystem of every VimAction log.
    /// Check with: `log stream --predicate 'subsystem == "dev.pilyang.VimAction"' --level debug`
    /// (`.debug`/`.info` are not kept on disk, so view them with stream or Console.app's debug
    /// display.)
    /// `xcodebuild test` launches the app as the test host and logs to the same subsystem — when
    /// reading dogfooding logs, separate out the dogfooding instance by `processIdentifier`.
    private static let subsystem = "dev.pilyang.VimAction"

    /// Event tap lifecycle and received events.
    static let eventTap = Logger(subsystem: subsystem, category: "eventTap")

    /// TCC permission state transitions.
    static let permission = Logger(subsystem: subsystem, category: "permission")

    /// Config seeding, loading and reloading, and warnings/errors. `VimActionConfig` only returns
    /// warnings and errors as values, so the responsibility for logging them lies entirely with
    /// the app (`ConfigStore`).
    static let config = Logger(subsystem: subsystem, category: "config")

    /// Launch at login (`SMAppService`) register/unregister failures.
    static let launchAtLogin = Logger(subsystem: subsystem, category: "launchAtLogin")
}
