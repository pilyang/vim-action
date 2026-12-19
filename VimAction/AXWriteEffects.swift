//
//  AXWriteEffects.swift
//  VimAction
//

import Foundation
import os
import VimEngine

/// **Where the consumer behaviors that `AXWriteOutcome` returns as values are carried out as real
/// effects** — the single report, the observation log and the dedicated summary buckets go out from here.
///
/// Why classification (`AXWriteOutcome.classify`) and execution are split is in that type's doc comment:
/// if classification also logged, the default-deny whitelist table could not be pinned by tests.
/// Conversely, this type does not re-judge the table — it only knows what to do per class.
///
/// **Its lifetime is one execute** (= one key input). That is the basis for two contracts:
///   ① Reports fold to at most one per instance — "at most one execution failure report per causing
///      key input". `100j` expands into 100 actions, so without folding, one root cause counts as 100
///      and crosses the burst threshold at once. Raising the threshold cannot fix it — the report count
///      is proportional to the count the user typed.
///   ② Logging is **one summary line**, not one per occurrence (the same shape as `KeyboardAdapter`'s
///      unsupported and layout buckets). For the same reason error logs must not flood either.
///
/// It lives only on the serial post queue — the `now` seam being called on that queue is the whole of
/// the failure-time capture contract (see the `apply` comment below).
nonisolated struct AXWriteEffects {
    /// Per-class tally — holds only the count and **the first action** (the summary uses nothing else,
    /// so actions are not accumulated; the same rule as the existing buckets).
    private struct Bucket {
        var count: Int
        let first: VimAction
    }

    /// How the observation log identifies the app. `.illegalArgument` frequency is **decision data for
    /// re-examining promotion to a report if non-zero samples show up again**, and without knowing which
    /// app refused, the "offset space mismatch" signal becomes a number no one can use.
    private let bundleID: String?

    /// Failure report seam — the channel to `EventTapController.reportExecutionFailure(at:)`.
    /// It is injected for the same reason as `ActionExecutor.postEvent` (tests observe the wiring
    /// synchronously); why it carries the time as an argument is explained in `apply` below.
    private let report: @Sendable (TimeInterval) -> Void

    /// Failure-time capture seam. Production uses `systemUptime` (monotonic).
    private let now: @Sendable () -> TimeInterval

    private var buckets: [AXWriteOutcome: Bucket] = [:]

    /// **Dedicated bucket for read-back verification mismatches** — that it is a separate field and not an
    /// `AXWriteOutcome` is the contract. That enum is the `AXError` 16 → 7 classification table itself, and a
    /// verification mismatch is not an `AXError` (the write was `.success`; what went wrong is the landing
    /// after it). Mixing it into the table would leave a case the exhaustive sweep cannot express.
    private var verifyMismatch: Bucket?

    /// Already reported? — the latch for contract ① above.
    private var reported = false

    init(
        bundleID: String?,
        report: @escaping @Sendable (TimeInterval) -> Void,
        now: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    ) {
        self.bundleID = bundleID
        self.report = report
        self.now = now
    }

    /// Records the result of one AX write.
    ///
    /// **The failure time is captured here — on the post queue.** The counter runs only inside the
    /// controller's MainActor isolation, so the report takes a main hop (`FailureBurstCounter` comment);
    /// counting by the hop's landing time would bunch reports that land together after a main stall into
    /// the 1-second window and **trip falsely**. Sending only the time lets the window check see when the
    /// failure actually happened (`20260813_ax-write-failure-whitelist-no-fallback-axes.md`).
    ///
    /// Nothing but `.failure` is reported — the execution half of default-deny, where reporting means only
    /// "execution was attempted and broke". Skip classes are only tallied and split out in the summary.
    ///
    /// This function **does not decide whether to run the next action** — "skip the rest of the execute on
    /// the first failure" is the driver loop's structure, so the caller (the execution driver) decides from
    /// the outcome.
    mutating func apply(_ outcome: AXWriteOutcome, action: VimAction) {
        if var bucket = buckets[outcome] {
            bucket.count += 1
            buckets[outcome] = bucket
        } else {
            buckets[outcome] = Bucket(count: 1, first: action)
        }

        guard outcome == .failure, !reported else { return }
        reported = true
        report(now())
    }

    /// Read-back verification (checking the selection landed before posting the destructive step) did not
    /// converge within the limit.
    ///
    /// **Not a report** — the write was `.success` and the destructive step has not been tried. What is left
    /// is one **persistent `.notice`** line in the dedicated bucket, under the same rule and for the same
    /// reason as the `.illegalArgument` observation log: this frequency and bundle ID are the **after-the-fact
    /// data** (`log show`) for promoting Visual both-end verification and for judging offset space problems.
    ///
    /// The execution flow (no-op + abort the rest of the execute) is not decided here — by the same rule as
    /// `apply`, it is up to the caller (the execution driver).
    mutating func noteVerifyMismatch(action: VimAction) {
        if var bucket = verifyMismatch {
            bucket.count += 1
            verifyMismatch = bucket
        } else {
            verifyMismatch = Bucket(count: 1, first: action)
        }
    }

    /// Per-class tally — the summary log cannot be asserted (os.Logger), so tests look here to check that
    /// **buckets do not mix**. If they mixed, a reviewer could not tell an app's static lack of support
    /// (a demotion signal) from transient contention.
    func count(of outcome: AXWriteOutcome) -> Int { buckets[outcome]?.count ?? 0 }

    /// Tally of the dedicated bucket above — tests look here for the same reason.
    var verifyMismatchCount: Int { verifyMismatch?.count ?? 0 }

    /// Once at the end of an execute — at most one line per class.
    func logSummary() {
        if let bucket = verifyMismatch {
            Logger.eventTap.notice(
                "AX read-back verification mismatch — no-op skip ×\(bucket.count, privacy: .public) [\(self.bundleID ?? "unknown app", privacy: .public)]: \(String(describing: bucket.first), privacy: .public)"
            )
        }
        for row in Self.summaryRows {
            guard let bucket = buckets[row.outcome] else { continue }
            #if !DEBUG
            // By convention the two skip summaries are DEBUG-build only — on the same side as the existing
            // unsupported, layout and profile buckets; only errors and the observation `.notice` must survive in release.
            if row.level == .debug { continue }
            #endif
            Logger.eventTap.log(
                level: row.level,
                "\(row.label, privacy: .public) ×\(bucket.count, privacy: .public) [\(self.bundleID ?? "unknown app", privacy: .public)]: \(String(describing: bucket.first), privacy: .public)"
            )
        }
    }

    /// Summary table — **the log level per class is the contract.** That `.success` is absent is also the
    /// contract (success leaves no log).
    ///
    /// Only `.illegalArgument` is `.default` and outside `#if DEBUG`, a departure from convention: this log
    /// is decision data read **after the fact**, not a stream left on during dogfooding, so it must persist
    /// to disk (macOS keeps `.info` only in memory and then discards it), and as `.debug` nothing would be
    /// left for the re-examination to look at.
    private static let summaryRows: [(outcome: AXWriteOutcome, level: OSLogType, label: String)] = [
        (.failure, .error, "AX write failed — reported"),
        (.illegalArgument, .default, "AX write refused (illegalArgument) — observation only"),
        (.unsupportedSkip, .debug, "AX unsupported skip"),
        (.contentionSkip, .debug, "AX contention skip"),
        (.apiDisabled, .error, "AX permission revoked (apiDisabled) — cannot write"),
        (.unexpected, .error, "AX unknown response — unreported skip"),
    ]
}
