//
//  FailureBurstCounter.swift
//  VimAction
//

import Foundation

/// Execution failure burst detector — trips when the number of reports inside a sliding window
/// reaches the threshold. A trip turns interception off automatically (it puts a time limit on the
/// worst failure mode, a bug locking the user out of the keyboard).
///
/// A pure type with injected time — for the same reason as `watchdogTick`: only with the check
/// split out can the window boundaries be unit-tested without waiting on a real clock. It holds
/// state, so it is used only within a single isolation (the controller's MainActor).
struct FailureBurstCounter {
    /// Window length (seconds) and threshold count — "5 within 1 second" is the default. Kept as
    /// constants to leave room for tuning from real-use data.
    ///
    /// The threshold counts causing key inputs (`AXWriteEffects` folds the reports). Two things
    /// remain unverified: auto-repeat keyDowns are not filtered, so holding a key down (default
    /// repeat settings) reaches 5 in 1 second; and an automatic trip is also a soft off, so it
    /// persists as off across restarts. Both get re-evaluated once real failure data accumulates.
    static let defaultWindow: TimeInterval = 1
    static let defaultThreshold = 5

    private let window: TimeInterval
    private let threshold: Int
    /// Times of the reports still inside the window — ascending (reports arrive with monotonically
    /// increasing times).
    private var reports: [TimeInterval] = []

    init(window: TimeInterval = defaultWindow, threshold: Int = defaultThreshold) {
        self.window = window
        self.threshold = threshold
    }

    /// Reports one failure. When the count inside the window reaches the threshold, returns `true`
    /// (trip) and empties the window — otherwise every report after a trip would trip again on the
    /// same history.
    mutating func record(at now: TimeInterval) -> Bool {
        reports.removeAll { now - $0 >= window }
        reports.append(now)
        guard reports.count >= threshold else { return false }
        reports.removeAll()
        return true
    }
}
