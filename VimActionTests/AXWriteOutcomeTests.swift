//
//  AXWriteOutcomeTests.swift
//  VimActionTests
//

import ApplicationServices
import Foundation
import Testing

@testable import VimAction

// MARK: - Classification table

/// One row of the `AXError` classification table. **This table is the contract** — when the classification
/// changes, this changes first. `AXError` is not `CustomStringConvertible` (raw is an integer like `-25204`),
/// so the name is written by hand.
struct AXWriteOutcomeFixture: Sendable, CustomTestStringConvertible {
    var name: String
    var error: AXError
    var expected: AXWriteOutcome

    var testDescription: String { name }
}

/// **All 16 `AXError` cases.** Per the SDK's `AXError.h` — `kAXErrorSuccess` (0) + `-25200` to `-25214`.
/// Exhaustiveness is the point of this table: keeping new codes from silently flowing into "report" is why
/// the default-deny whitelist exists, so a code missing from the table breaks that guarantee.
private let axWriteOutcomeFixtures: [AXWriteOutcomeFixture] = [
    .init(name: "success", error: .success, expected: .success),

    // The only report case. Per the header a "system error", unreachable in normal use.
    .init(name: "failure", error: .failure, expected: .failure),

    // Observation only — a rejection after passing the pre-write bounds check signals an offset-space mismatch.
    .init(name: "illegalArgument", error: .illegalArgument, expected: .illegalArgument),

    // Unsupported skip — a static property of the app ("unsupported ≠ failure").
    .init(name: "attributeUnsupported", error: .attributeUnsupported, expected: .unsupportedSkip),
    .init(name: "notImplemented", error: .notImplemented, expected: .unsupportedSkip),
    .init(
        name: "parameterizedAttributeUnsupported", error: .parameterizedAttributeUnsupported,
        expected: .unsupportedSkip),
    .init(name: "noValue", error: .noValue, expected: .unsupportedSkip),

    // Contention skip — `.cannotComplete` cannot be told from "success + lost reply", so it is not raised as a report.
    .init(name: "invalidUIElement", error: .invalidUIElement, expected: .contentionSkip),
    .init(name: "cannotComplete", error: .cannotComplete, expected: .contentionSkip),

    // Permission revoked — recovery is owned solely by `AccessibilityPermissionMonitor` (1-second polling).
    .init(name: "apiDisabled", error: .apiDisabled, expected: .apiDisabled),

    // Known codes unreachable from write calls — unreported skip + error log (same class as unknown codes).
    .init(name: "actionUnsupported", error: .actionUnsupported, expected: .unexpected),
    .init(name: "notEnoughPrecision", error: .notEnoughPrecision, expected: .unexpected),
    .init(
        name: "invalidUIElementObserver", error: .invalidUIElementObserver, expected: .unexpected),
    .init(name: "notificationUnsupported", error: .notificationUnsupported, expected: .unexpected),
    .init(
        name: "notificationAlreadyRegistered", error: .notificationAlreadyRegistered,
        expected: .unexpected),
    .init(
        name: "notificationNotRegistered", error: .notificationNotRegistered, expected: .unexpected),
]

/// The contract of classifying AX write results — pins the **default-deny whitelist**
/// (`20260813_ax-write-failure-whitelist-no-fallback-axes.md`) with an exhaustive sweep.
/// `AXWriterTests` pins "codes arrive without being folded along the channel", and this closes which
/// consumer behavior each arriving code goes to.
struct AXWriteOutcomeClassificationTests {
    /// The price of a hand-maintained table is paid here — `AXError` is not `CaseIterable`, so a
    /// `Set(T.allCases)` comparison (the `MotionKeyMapperTests` convention) is not available.
    @Test("The table covers the 16 AXError cases without duplicates")
    func tableCoversEveryKnownErrorCode() {
        #expect(axWriteOutcomeFixtures.count == 16)
        #expect(Set(axWriteOutcomeFixtures.map(\.error)).count == 16, "duplicate row")
    }

    /// Exhaustiveness in the other direction — no meaning class is declared but reached by no code.
    /// (If one were, the consumer would be carrying a dead branch.)
    @Test("Every meaning class is reached from the table")
    func everyOutcomeClassIsReachable() {
        #expect(Set(axWriteOutcomeFixtures.map(\.expected)) == Set(AXWriteOutcome.allCases))
    }

    /// **Pins the width of the whitelist directly.** In the D1 range `.failure` is the only report, and if
    /// another row moves into reporting it is caught here — quiet widening of reporting is exactly what this decision prevents.
    @Test("Exactly one code is classified as a failure report")
    func exactlyOneCodeIsReported() {
        let reported = axWriteOutcomeFixtures.filter { $0.expected == .failure }
        #expect(reported.count == 1)
        #expect(reported.first?.error == .failure)
    }

    @Test("Folds according to the classification table", arguments: axWriteOutcomeFixtures)
    func classifyFollowsTheTable(_ fixture: AXWriteOutcomeFixture) {
        #expect(AXWriteOutcome.classify(fixture.error) == fixture.expected, "\(fixture.name)")
    }
}

// MARK: - Pre-write bounds check

/// The contract of our own bounds check before a write — **never send a detectable bug of ours to AX**.
/// What is caught here is a skip, not a report (no write is even attempted), and only an app rejection after
/// passing becomes an `.illegalArgument` observation. A table check of the same form as `ViewportProvenTests`.
struct AXWriteProvenRangeTests {
    @Test("A range or caret that fits in the document passes unchanged")
    func rangesInsideTheDocumentPass() {
        // A caret in an empty document — the contract is that length 0 is not filtered out (every motion has this form).
        #expect(
            AXWriteOutcome.provenWriteRange(NSRange(location: 0, length: 0), characterCount: 0)
                == NSRange(location: 0, length: 0))
        // upperBound == characterCount (passes at the boundary)
        #expect(
            AXWriteOutcome.provenWriteRange(NSRange(location: 3, length: 2), characterCount: 5)
                == NSRange(location: 3, length: 2))
        // Caret at the end of the document — "after" the last character is a valid caret position.
        #expect(
            AXWriteOutcome.provenWriteRange(NSRange(location: 5, length: 0), characterCount: 5)
                == NSRange(location: 5, length: 0))
    }

    @Test("A range that overflows the document is rejected")
    func rangesPastTheDocumentAreRejected() {
        // upperBound == characterCount + 1 (off by one at the boundary)
        #expect(
            AXWriteOutcome.provenWriteRange(NSRange(location: 3, length: 3), characterCount: 5)
                == nil)
        // Caret past the end
        #expect(
            AXWriteOutcome.provenWriteRange(NSRange(location: 6, length: 0), characterCount: 5)
                == nil)
    }

    /// The wording of the decision document (`0 ≤ location && upperBound ≤ characterCount`) alone lets a negative
    /// length through (5 + (−3) = 2 ≤ 10). This pins that it is blocked as an extension of the same default-deny,
    /// and that the subtraction-first guard also closes overflow traps on values like `NSNotFound`.
    @Test("Nonsensical input is rejected without trapping")
    func nonsensicalInputsAreRejectedWithoutTrapping() {
        #expect(
            AXWriteOutcome.provenWriteRange(NSRange(location: -1, length: 0), characterCount: 5)
                == nil, "negative location")
        #expect(
            AXWriteOutcome.provenWriteRange(NSRange(location: 5, length: -3), characterCount: 10)
                == nil, "negative length")
        #expect(
            AXWriteOutcome.provenWriteRange(
                NSRange(location: NSNotFound, length: 0), characterCount: 5) == nil,
            "NSNotFound — location + length must not overflow")
        #expect(
            AXWriteOutcome.provenWriteRange(NSRange(location: 0, length: 1), characterCount: -1)
                == nil, "the app reported a negative characterCount")
    }
}
