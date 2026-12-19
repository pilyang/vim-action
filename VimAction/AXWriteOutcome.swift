//
//  AXWriteOutcome.swift
//  VimAction
//

import ApplicationServices
import Foundation

/// The result of one AX write, classified into **meaning classes by consumer action** — the raw
/// `AXError` that `AXWriter` emits is split here.
///
/// The classification is a **default-deny whitelist** (`20260813_ax-write-failure-whitelist-no-fallback-axes.md`).
/// On the pure AX path, "report" and "skip" have the same user-visible result (both a no-op), so
/// the only criterion is "does this code point to **a fault in our execution code**?", and only
/// codes proven to do so go up to the report side. There is no path for a new code to slip
/// silently into reporting.
///
/// **The functions of this type neither log nor report.** They only return "which log or report is
/// needed" as a value; acting on it is the consumer's job (the execution driver) — the same reason
/// `AXWriter` pushed classification out of the write channel applies here: if classification also
/// logged, the table below could not be pinned by tests.
///
/// The point is that the cases are coarser than `AXError` — consumers must tell apart 7 actions,
/// not 16. By the same rule as the skip split of `KeyboardAdapter` (`unsupported`/`skipped`/
/// `layoutBlocked`/`disabledByProfile`), only **things that go to different summary buckets** are
/// split.
nonisolated enum AXWriteOutcome: Sendable, CaseIterable {
    /// Written.
    case success

    /// **Failure report** — the only reporting case in the D1 span and the first real caller of
    /// `reportExecutionFailure`. Per the header, `.failure` is a "system error" unreachable in
    /// normal use, so when it happens the fault is ours. Consistent with `AXWriter` folding an
    /// `AXValueCreate` failure into `.failure` (an honest mapping of "tried to execute and it
    /// broke").
    case failure

    /// **Observation only** — not a report but a separate summary log carrying the app bundle ID.
    /// An app rejecting a write that passed the up-front bounds check (`provenWriteRange`) signals
    /// an offset-space mismatch, so this is effectively the whole safety net; but the frequency of
    /// the most realistic false positive (the app reports `characterCount` in a unit other than
    /// UTF-16 → repeated rejections in emoji or Korean documents → auto-repeat turns interception
    /// off) was unmeasured, and an automatic trip persists. The promotion review closed as "keep
    /// observing" after a measurement that could not reproduce it — if a non-zero sample shows up
    /// again, this log is the data for the review.
    case illegalArgument

    /// **Unsupported skip** — a static property of the app (an extension of "unsupported ≠
    /// failure"). It is kept apart from the contention skip because the summary bucket differs: the
    /// frequency here signals that the app should be demoted (D2 input), while the frequency there
    /// only scales with the lifetime of the target app's views and says nothing about our accuracy.
    case unsupportedSkip

    /// **Contention skip** — the element vanished in between (`.invalidUIElement`) or the app is too
    /// busy to answer (`.cannotComplete`). For the latter the header states it "may not mean
    /// failure", so it is **indistinguishable from success + a lost reply**; hence neither a report
    /// nor a keyboard fallback (running it again would delete twice).
    case contentionSkip

    /// **Not a report — permission revoked**. TCC was revoked, and recovery belongs entirely to
    /// `AccessibilityPermissionMonitor` (1-second polling). The consumer only writes an error log —
    /// counting it as a failure here would let a single revocation drag all interception into an
    /// automatic off.
    case apiDisabled

    /// **Unreported skip + error log** — known codes unreachable from a write call (the observer and
    /// notification families, etc.) and `@unknown default` land here together. Keeping both in one
    /// class extends default-deny: either way it is "a reply our table did not expect", and the
    /// consumer action (skip + error log) is the same. The key point is not letting it flow into
    /// reporting.
    case unexpected

    /// Folds the raw `AXError` returned by `AXWriter` into a meaning class — **the table is the
    /// contract**, so the exhaustive 16-case sweep of `AXWriteOutcomeTests` is this function's spec.
    ///
    /// The six unreachable codes are listed explicitly instead of being absorbed by
    /// `@unknown default` for the sake of tests — `AXError(rawValue:)` returns `nil` for unknown
    /// values, so the `@unknown default` branch cannot be reached by a test, and no one could verify
    /// a row folded into it.
    static func classify(_ error: AXError) -> AXWriteOutcome {
        switch error {
        case .success:
            return .success
        case .failure:
            return .failure
        case .illegalArgument:
            return .illegalArgument
        case .attributeUnsupported, .notImplemented, .parameterizedAttributeUnsupported, .noValue:
            return .unsupportedSkip
        case .invalidUIElement, .cannotComplete:
            return .contentionSkip
        case .apiDisabled:
            return .apiDisabled
        case .actionUnsupported, .notEnoughPrecision, .invalidUIElementObserver,
            .notificationUnsupported, .notificationAlreadyRegistered, .notificationNotRegistered:
            return .unexpected
        @unknown default:
            return .unexpected
        }
    }

    /// Bounds check on **our side** before a write — returns the range unchanged only if it passes,
    /// otherwise `nil`. Same shape and same reason as `ViewportReader.provenViewport`: verified by a
    /// table without device AX.
    ///
    /// **A failed check is a skip, not a report**. The goal is not to send a detectable bug of ours
    /// to AX, and since nothing was sent, it is not "tried to execute and it broke". If the app
    /// still rejects a range that passed, that is `.illegalArgument` (observation only), and only
    /// with this function in front does that signal read as "offset-space mismatch" rather than
    /// "our range is off".
    ///
    /// `characterCount` is **the value the app gave** (`kAXNumberOfCharactersAttribute`). If the app
    /// reports that value in a unit other than UTF-16, a range can pass here and still be rejected;
    /// closing that gap is the job of the review above, not of this function.
    ///
    /// `length ≥ 0` is not in the wording of the decision document
    /// (`0 ≤ location && upperBound ≤ characterCount`) but extends the same default-deny — taken
    /// literally, the wording lets a negative length pass (5 + (−3) = 2). The guard puts
    /// subtraction first so that `location + length` cannot trap on overflow even if a value such
    /// as `NSNotFound` slips in.
    static func provenWriteRange(_ range: NSRange, characterCount: Int) -> NSRange? {
        guard range.location >= 0, range.length >= 0,
            range.location <= characterCount,
            range.length <= characterCount - range.location
        else {
            return nil
        }
        return range
    }
}
