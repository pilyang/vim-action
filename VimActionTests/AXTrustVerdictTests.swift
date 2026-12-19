import CoreGraphics
import Testing
import VimActionConfig

@testable import VimAction

/// Folding the effective strategy — `(declared strategy, verdict) → the strategy execution takes`.
///
/// Walking the table exhaustively is the contract: when the vocabulary grows (strategy or verdict),
/// this forces a decision on "which side it falls on".
@Suite("Folding the effective strategy")
struct EffectiveStrategyTests {
    /// Exhaustive strategy × verdict table. The expected values are the decision itself.
    static let table: [(ProfileStrategy, AXTrustVerdict, ProfileStrategy)] = [
        // An explicit strategy ignores the verdict — the probe never overrides a user instruction.
        (.accessibility, .pending, .accessibility),
        (.accessibility, .trusted, .accessibility),
        (.accessibility, .untrusted, .accessibility),
        (.keyboard, .pending, .keyboard),
        (.keyboard, .trusted, .keyboard),
        (.keyboard, .untrusted, .keyboard),
        // Only auto lets the verdict change the value. default-deny — only trusted is AX.
        (.auto, .trusted, .accessibility),
        (.auto, .pending, .keyboard),
        (.auto, .untrusted, .keyboard),
    ]

    @Test("Folding table", arguments: table)
    func folds(declared: ProfileStrategy, verdict: AXTrustVerdict, expected: ProfileStrategy) {
        #expect(effectiveStrategy(declared, verdict: verdict) == expected)
    }

    /// The execution layer does not know `.auto` — the contract that folding is the only place that
    /// consumes it.
    @Test("A folded strategy is never auto")
    func neverReturnsAuto() {
        for declared in ProfileStrategy.allCases {
            for verdict in AXTrustVerdict.allCases {
                #expect(effectiveStrategy(declared, verdict: verdict) != .auto)
            }
        }
    }

    /// Whether the table really is exhaustive — when cases grow, this assertion breaks first.
    @Test("The table covers every strategy × verdict")
    func tableIsExhaustive() {
        #expect(Self.table.count == ProfileStrategy.allCases.count * AXTrustVerdict.allCases.count)
    }
}

/// The menu "Strategy:" line — `(declared strategy, verdict) → display text`. Same input space as
/// folding (`effectiveStrategy`), but the output splits three ways: folding turns both pending and
/// untrusted into keyboard and cannot express "probing" — why this function does not reuse folding is
/// why the table exists (the observation in architecture `auto-strategy-probe.md`).
@Suite("Menu strategy display text")
struct StrategyStatusTextTests {
    /// Exhaustive strategy × verdict table — same rule as `EffectiveStrategyTests`.
    static let table: [(ProfileStrategy, AXTrustVerdict, String)] = [
        // An explicit strategy ignores the verdict — same rule as folding.
        (.accessibility, .pending, "Strategy: AX"),
        (.accessibility, .trusted, "Strategy: AX"),
        (.accessibility, .untrusted, "Strategy: AX"),
        (.keyboard, .pending, "Strategy: Keyboard"),
        (.keyboard, .trusted, "Strategy: Keyboard"),
        (.keyboard, .untrusted, "Strategy: Keyboard"),
        // Only auto splits three ways — pending means "probing".
        (.auto, .pending, "Strategy: probing…"),
        (.auto, .trusted, "Strategy: AX"),
        (.auto, .untrusted, "Strategy: Keyboard"),
    ]

    @Test("Display table", arguments: table)
    func renders(declared: ProfileStrategy, verdict: AXTrustVerdict, expected: String) {
        #expect(strategyStatusText(declared: declared, verdict: verdict) == expected)
    }

    @Test("The table covers every strategy × verdict")
    func tableIsExhaustive() {
        #expect(Self.table.count == ProfileStrategy.allCases.count * AXTrustVerdict.allCases.count)
    }
}

/// Probe signals → verdict — the pure-function table of the default-deny layers.
///
/// **All 32 rows** of the 5 signal bits (same rule as the exhaustive `AXWriteOutcome` sweep): element
/// proof (found, exposes) splits first, then element geometry (extent), then read/write proof
/// (reads, settable); trusted only when all are true. Layer 1 (deny list, browser class) is decided
/// before any AX contact, so it is not an input to this function.
@Suite("Probe verdict layers")
struct AXTrustProbeClassificationTests {
    struct Row: Sendable, CustomTestStringConvertible {
        var signals: AXTrustProbeSignals
        var verdict: AXTrustVerdict
        var layer: AXTrustProbeLayer?

        init(
            _ found: Bool, _ exposes: Bool, _ extent: Bool, _ reads: Bool, _ settable: Bool,
            _ verdict: AXTrustVerdict, _ layer: AXTrustProbeLayer?
        ) {
            signals = AXTrustProbeSignals(
                focusedElementFound: found, exposesSelectedTextRange: exposes,
                hasVisibleExtent: extent, readsSucceeded: reads,
                selectedTextRangeSettable: settable)
            self.verdict = verdict
            self.layer = layer
        }

        var testDescription: String {
            let bits = [
                signals.focusedElementFound, signals.exposesSelectedTextRange,
                signals.hasVisibleExtent, signals.readsSucceeded,
                signals.selectedTextRangeSettable,
            ].map { $0 ? "T" : "F" }.joined()
            return "\(bits) → \(verdict)"
        }
    }

    /// The layer order spelled out in code — instead of writing 32 rows by hand, **the same rule is
    /// written twice in different shapes** (here a per-layer enumeration, in the verdict function
    /// sequential guards) so each checks the other.
    static let table: [Row] = {
        var rows: [Row] = []
        for found in [false, true] {
            for exposes in [false, true] {
                for extent in [false, true] {
                    for reads in [false, true] {
                        for settable in [false, true] {
                            let expected: (AXTrustVerdict, AXTrustProbeLayer?)
                            if !found || !exposes {
                                // No element, or `AXSelectedTextRange` not exposed — layer 2
                                // regardless of the other signals.
                                expected = (.untrusted, .element)
                            } else if !extent {
                                // The element is proven but the input is hidden (short side <
                                // threshold) — layer 3.
                                expected = (.untrusted, .geometry)
                            } else if !reads || !settable {
                                // Read/write proof fails — layer 4.
                                expected = (.untrusted, .readWrite)
                            } else {
                                // Everything passes — the only trusted.
                                expected = (.trusted, nil)
                            }
                            rows.append(
                                Row(found, exposes, extent, reads, settable, expected.0, expected.1))
                        }
                    }
                }
            }
        }
        return rows
    }()

    @Test("Verdict table", arguments: table)
    func classifies(row: Row) {
        let result = classifyAXTrustProbe(row.signals)
        #expect(result.verdict == row.verdict)
        #expect(result.failedLayer == row.layer)
    }

    @Test("The table covers all 5 signal bits")
    func tableIsExhaustive() {
        #expect(Self.table.count == 32)
        #expect(Set(Self.table.map(\.signals)).count == 32)
        #expect(Self.table.filter { $0.verdict == .trusted }.count == 1, "trusted has only one shape")
    }

    /// Two measured points sit on either side of the threshold: Docs' hidden contenteditable 625×1
    /// (lying), VS Code Monaco 800×23 (honest). The threshold is on the short side, so 1 pt of height
    /// trips it however wide it is.
    @Test(
        "Geometry check — short-side threshold",
        arguments: [
            (CGSize(width: 625, height: 1), false),
            (CGSize(width: 800, height: 23), true),
            (CGSize(width: 0, height: 0), false),
            (CGSize(width: 1, height: 1), false),
            (CGSize(width: 3.9, height: 300), false),
            (CGSize(width: 4, height: 4), true),
            (CGSize(width: 300, height: 16), true),
        ])
    func extentThreshold(size: CGSize, visible: Bool) {
        #expect(AXTrustProbeSignals.extentIsVisible(size) == visible)
    }

    /// Which failures the bounded retry targets — **settable=false alone is a definitive answer, so
    /// no retry.** No element, not exposed, or a failed read can be a transient state of a sleeping
    /// tree or a cold warm-up, so they are retried.
    @Test("Cold-form failure predicate")
    func coldFormFailure() {
        #expect(
            AXTrustProbeSignals(
                focusedElementFound: false, exposesSelectedTextRange: false,
                hasVisibleExtent: false, readsSucceeded: false, selectedTextRangeSettable: false
            ).isColdFormFailure, "no element is cold-form")
        #expect(
            AXTrustProbeSignals(
                focusedElementFound: true, exposesSelectedTextRange: false,
                hasVisibleExtent: true, readsSucceeded: false, selectedTextRangeSettable: false
            ).isColdFormFailure, "an unexposed attribute is cold-form too")
        #expect(
            AXTrustProbeSignals(
                focusedElementFound: true, exposesSelectedTextRange: true,
                hasVisibleExtent: true, readsSucceeded: false, selectedTextRangeSettable: true
            ).isColdFormFailure, "a failed read is cold-form too")
        #expect(
            !AXTrustProbeSignals(
                focusedElementFound: true, exposesSelectedTextRange: true,
                hasVisibleExtent: true, readsSucceeded: true, selectedTextRangeSettable: false
            ).isColdFormFailure, "settable=false alone is a definitive answer — no retry")
        #expect(
            !AXTrustProbeSignals(
                focusedElementFound: true, exposesSelectedTextRange: true,
                hasVisibleExtent: false, readsSucceeded: true, selectedTextRangeSettable: true
            ).isColdFormFailure, "a hidden input (failing geometry) alone is a definitive answer too — a sleeping tree does not show up as 1 pt")
        #expect(
            !AXTrustProbeSignals(
                focusedElementFound: true, exposesSelectedTextRange: true,
                hasVisibleExtent: true, readsSucceeded: true, selectedTextRangeSettable: true
            ).isColdFormFailure, "everything passing is not a failure")
    }
}
