//
//  AXTrustVerdict.swift
//  VimAction
//

import CoreGraphics
import VimActionConfig

/// May a `strategy: auto` app be routed to AX — the probe's verdict.
///
/// **It is default-deny**: only an app that passes every verdict layer becomes `.trusted`; an app
/// the probe has not run on yet (`.pending`) or that fails any layer (`.untrusted`) runs on keyboard.
/// Both are fully functional, so auto is "progressive enhancement", not "no-op on failure".
///
/// The collaborator that produces and caches verdicts is `AXTrustProber` (pid-keyed cache + probing on
/// a dedicated queue); the callback looks up that cache and carries it into the fold below. The only
/// edge that refutes trusted is **runtime demotion** (a sliding window of `.axUnavailable` on runs
/// that auto routed — `AXTrustProber.noteAutoAXUnavailable`).
/// The SSOT for verdict layers, lifetime and demotion rules is architecture `auto-strategy-probe.md`
/// (`20260813_auto-verdict-pid-lifetime-and-runtime-demotion.md`).
nonisolated enum AXTrustVerdict: Hashable, Sendable, CaseIterable {
    /// The probe has not given a verdict yet — no cache entry.
    case pending
    /// Passed every verdict layer.
    case trusted
    /// Failed some layer, or was demoted by runtime evidence.
    case untrusted
}

/// The auto-trust **deny list** — the static axis of probe layer 1. A code constant, not exposed in YAML.
/// (The other axis of layer 1 is the **browser class** — the set of https handler apps computed from
/// LaunchServices at app start and injected into the prober, `AXTrustProber.browsersViaLaunchServices` —
/// `20260818_auto-probe-layer1-deny-list-and-browser-class.md`.)
///
/// The listing criterion is "a lying app that the probe signals (element, read and settable proofs)
/// were **measured** to miss" — Notion's read/write primitives are all fine (15/15 round trips), but its
/// lies sit in the signals' blind spot (selection across blocks not reported, wrong visible range), so
/// the list fills a gap rather than duplicating the probe. A listed app is untrusted immediately, with no
/// AX contact and no retry, and **this applies only to the auto verdict** — an explicit
/// `strategy: accessibility` wins regardless of the list (`20260818_auto-probe-layer1-deny-list-and-browser-class.md`).
nonisolated let axTrustDenyList: Set<String> = ["notion.id"]

/// The **failing layer** of a verdict — carried in the verdict transition log, it becomes the data for
/// growing the deny list and for the gate on switching the default.
nonisolated enum AXTrustProbeLayer: Hashable, Sendable, CaseIterable {
    /// Layer 1 ⓐ — deny list. Decided without AX contact, so it is produced by the trigger decision
    /// (`AXTrustProber.probeDecision`), not as an input to `classifyAXTrustProbe`.
    case denyList
    /// Layer 1 ⓑ — browser class (apps registered as https URL handlers). Same place and same terminal
    /// as the deny list, but a separate case to keep observations apart — a pid verdict cannot capture a
    /// browser's element heterogeneity (URL bar = native and honest, web content = a different editor per
    /// site), so this stops a trusted verdict earned on the URL bar from spreading to web content
    /// (`20260818_auto-probe-layer1-deny-list-and-browser-class.md`).
    case browser
    /// Layer 2 — element proof (focused element exists + exposes `AXSelectedTextRange`).
    case element
    /// Layer 3 — element geometry proof (`AXSize` short-side threshold). A hidden input editor (canvas
    /// rendering + hidden contenteditable — Docs measured at 625×1pt) is a silent liar that passes every
    /// other signal and the runtime safety net, so only geometry tells it apart
    /// (`20260818_auto-probe-default-deny-signals.md`).
    case geometry
    /// Layer 4 — read/write capability proof (reads of 3 primitives + settable).
    case readWrite
    /// Runtime demotion — a failure produced not by the probe but by execution evidence (the sliding-window
    /// threshold of `.axUnavailable` on runs auto routed). Like the deny list, it is **terminal** for the pid
    /// lifetime — the only way back up is relaunching the app (= blank entry + re-probe), so it is not a
    /// target for re-arm or probe upgrade.
    case runtime
}

/// The signals the probe gathered in one collection — **Bool only.**
///
/// Not carrying the window read's (`AXStringForRange`) text here is the contract: the verdict
/// transition log is a `.notice` that survives and persists in release, and with Bool-only signals the
/// path for window text to leak into the log is closed at the type level.
///
/// **Not taking layer 2's signals from the resolver's family value is also the contract** — the family's
/// failure fallback is `.textArea` (the permissive direction), so reusing it would pass apps that expose
/// no element. The same check is redone in the default-deny direction (`20260818_auto-probe-default-deny-signals.md`).
nonisolated struct AXTrustProbeSignals: Hashable, Sendable {
    /// Whether `AXRead.focusedElement` returned an element.
    var focusedElementFound = false
    /// Whether the attribute **name list** contains `AXSelectedTextRange` (a value lookup is no
    /// discriminator — Finder returns `.success` too; same measured basis as the resolver classification).
    var exposesSelectedTextRange = false
    /// Whether the short side of the element's `AXSize` is at least `hiddenInputExtentThreshold` — the only
    /// signal that separates hidden input elements (Docs' 1pt-high contenteditable). `false` when the size
    /// cannot be read (default-deny — unknown and impossible are on the same side). The check is the pure
    /// function `extentIsVisible(_:)`.
    var hasVisibleExtent = false
    /// Whether the reads the execution path will actually consume (`selectedRange` value +
    /// `characterCount` + `StringForRange` window) all succeeded **in one round trip**.
    var readsSucceeded = false
    /// `AXUIElementIsAttributeSettable(AXSelectedTextRange)` — the write axis that changes no value.
    /// Separates read-only but selectable views (Mail body, PDF, consoles) without mutation.
    var selectedTextRangeSettable = false

    /// Whether layer 2 fails — the basis for the failing-layer label (`.element`).
    var failsElementAttestation: Bool {
        !focusedElementFound || !exposesSelectedTextRange
    }

    /// An element whose short side is below this value (pt) is treated as a hidden input. Normal text
    /// elements are at least 16pt even for one line (VS Code Monaco measured at 800×23), and decoys are
    /// 1–2pt (Docs measured at 625×1), so the margin is wide (`20260818_auto-probe-default-deny-signals.md`).
    static let hiddenInputExtentThreshold: CGFloat = 4

    /// `AXSize` → geometry signal. A pure function, so it is table-tested.
    static func extentIsVisible(_ size: CGSize) -> Bool {
        min(size.width, size.height) >= hiddenInputExtentThreshold
    }

    /// Whether this is a cold-form failure — the trigger for the bounded retry and the Electron tree wake
    /// (`AXManualAccessibility`). No element, not exposed and read failure can be transient on a sleeping
    /// tree or during a cold warm-up (PR-A measured: 2–3 retries. Chromium auto-disable also shows up in a
    /// half-cold form, "element visible but only reads cold" — measured in dogfooding,
    /// `20260814_probe-electron-tree-wake.md`), but **settable=false alone and a geometry failure are
    /// definitive answers** and are not retried — a sleeping tree does not show its element as 1pt.
    var isColdFormFailure: Bool {
        failsElementAttestation || !readsSucceeded
    }
}

/// Collected signals → verdict — a **default-deny pure function**. Everything must pass for trusted,
/// and the failing layer is material for the verdict transition log.
///
/// A value-changing write round trip is not among the signals — real application checks need a value
/// change, which turns caret movement, destroying an active selection, IME interference and typing races
/// into probe risks. The remaining axis, settable=true not guaranteeing application, is covered at runtime
/// (read-back verification + session 3's demotion) (`20260818_auto-probe-default-deny-signals.md`). The
/// hidden input that even runtime cannot see (write accepted, read-back matches, screen unchanged) is
/// separated by the geometry signal right after element proof (`20260818_auto-probe-default-deny-signals.md`).
nonisolated func classifyAXTrustProbe(
    _ signals: AXTrustProbeSignals
) -> (verdict: AXTrustVerdict, failedLayer: AXTrustProbeLayer?) {
    if signals.failsElementAttestation { return (.untrusted, .element) }
    if !signals.hasVisibleExtent { return (.untrusted, .geometry) }
    if !signals.readsSucceeded || !signals.selectedTextRangeSettable {
        return (.untrusted, .readWrite)
    }
    return (.trusted, nil)
}

/// Folds the declared strategy and the verdict into the **effective strategy** — the only strategy value
/// the execution layer sees.
///
/// The point is not to let `.auto` flow down to the execution layer: if it did, every place that looks at
/// the strategy would have to look up the verdict again, and if the lookup times differed, routing could
/// change within one burst. The fold happens once per callback snapshot, and `DispatchContext` carries the result.
///
/// **An explicit strategy ignores the verdict** — `accessibility` is the user saying "use AX for this app",
/// not something the probe may overturn (the deny list also applies only to the auto verdict), and the same
/// goes for `keyboard`. The only input whose value the verdict changes is `auto`.
nonisolated func effectiveStrategy(
    _ declared: ProfileStrategy, verdict: AXTrustVerdict
) -> ProfileStrategy {
    switch declared {
    case .accessibility, .keyboard:
        return declared
    case .auto:
        switch verdict {
        case .trusted: return .accessibility
        case .pending, .untrusted: return .keyboard
        }
    }
}
