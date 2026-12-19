//
//  FocusedElementResolverTests.swift
//  VimActionTests
//

import Foundation
import Testing
@testable import VimAction

/// Injects an isolated `NotificationCenter` + a `nil` pid to avoid both the live `NSWorkspace` subscription and AX
/// calls — if the real frontmost app (= the terminal that ran the tests) leaked into the verdict, failures would depend
/// on machine state, and AX observers cannot be created in unit tests (the same rule as `FrontmostAppGateTests`).
@MainActor
private func makeResolver() -> FocusedElementResolver {
    FocusedElementResolver(notificationCenter: NotificationCenter(), frontmostProcessID: nil)
}

/// One row of the measured classification table — **this table is the contract**. Values come from the 2026-08-01 real-machine survey
/// (`20260801_element-family-resolution.md`).
struct ClassificationFixture: Sendable, CustomTestStringConvertible {
    var app: String
    var role: String?
    var subrole: String?
    var exposesSelectedTextRange: Bool
    var expected: ElementFamily

    init(
        _ app: String, _ role: String?, _ subrole: String?, _ exposesSelectedTextRange: Bool,
        _ expected: ElementFamily
    ) {
        self.app = app
        self.role = role
        self.subrole = subrole
        self.exposesSelectedTextRange = exposesSelectedTextRange
        self.expected = expected
    }

    var testDescription: String { app }
}

/// The six measured apps. Finder is the point of this table — by role alone it is `AXGroup`, indistinguishable from the
/// editing areas of Chromium and Electron, but attribute exposure separates them cleanly.
private let surveyedFixtures: [ClassificationFixture] = [
    .init("TextEdit document body", "AXTextArea", nil, true, .textArea),
    .init("Notion block body", "AXTextArea", "AXApplicationGroup", true, .textArea),
    .init("Slack composer", "AXTextArea", nil, true, .textArea),
    .init("Chrome address bar", "AXTextField", nil, true, .textField),
    .init("Finder list", "AXGroup", nil, false, .nonText),
    // VS Code does not report the focused element itself (AXError=-25212) — the resolver falls back at the AX step,
    // so this function is never reached, but a separate test below pins down what the fallback value is.
]

/// Rows not measured but defined by the contract — the boundary of "filter out only on a certain report".
private let boundaryFixtures: [ClassificationFixture] = [
    .init("unknown role + text range present", "AXSomeFutureRole", nil, true, .textArea),
    .init("no role + text range present", nil, nil, true, .textArea),
    .init("search field subrole", "AXTextArea", "AXSearchField", true, .textField),
    .init("password field subrole", "AXTextArea", "AXSecureTextField", true, .textField),
    // Without an exposed range it is non-text whatever the role — ambiguous roles are no exception.
    .init("unknown role + no text range", "AXSomeFutureRole", nil, false, .nonText),
    .init("no role + no text range", nil, nil, false, .nonText),
]

@MainActor
struct FocusedElementResolverTests {
    @Test("Measured classification table golden", arguments: surveyedFixtures)
    func classifiesSurveyedApps(_ fixture: ClassificationFixture) {
        let actual = FocusedElementResolver.family(
            role: fixture.role, subrole: fixture.subrole,
            exposesSelectedTextRange: fixture.exposesSelectedTextRange)
        #expect(actual == fixture.expected, "\(fixture.app)")
    }

    @Test("Boundary rule — filter out only on a certain report", arguments: boundaryFixtures)
    func classifiesBoundaryCases(_ fixture: ClassificationFixture) {
        let actual = FocusedElementResolver.family(
            role: fixture.role, subrole: fixture.subrole,
            exposesSelectedTextRange: fixture.exposesSelectedTextRange)
        #expect(actual == fixture.expected, "\(fixture.app)")
    }

    /// The contract that what separates text from non-text is **not** the role but attribute exposure.
    ///
    /// Finder reports `AXGroup` even with focus on a list, and Chromium and Electron put that role on
    /// editable areas too. A role whitelist would either have failed to filter out Finder
    /// (with `AXGroup` as text) or killed every web app (with it as non-text).
    @Test("The same role is split by whether the text range is exposed")
    func selectedTextRangeIsTheDiscriminator() {
        let asText = FocusedElementResolver.family(
            role: "AXGroup", subrole: nil, exposesSelectedTextRange: true)
        let asNonText = FocusedElementResolver.family(
            role: "AXGroup", subrole: nil, exposesSelectedTextRange: false)
        #expect(asText == .textArea)
        #expect(asNonText == .nonText)
    }

    /// What the resolver reports in an app AX can say nothing about (VS Code, measured).
    /// The initial value is the fallback, and if it became `.nonText` the Vim layer would die entirely in apps with poor AX.
    ///
    /// **With no app to read (pid nil) it is the fallback, not unresolved** — there is no read that could land,
    /// so leaving it unresolved would kill editing forever.
    @Test("When AX cannot be read the fallback is textArea")
    func fallbackIsTextArea() {
        #expect(makeResolver().family == .textArea)
    }

    /// With an app to read, the family is **unresolved until the first read lands**. Filling this slot with the fallback
    /// would let the first key in the ~20ms window right after an app switch pass through by the previous app's rules — measured: right after
    /// TextEdit→Finder, `u` reached Finder as `Cmd-Z`
    /// (`20260801_element-family-resolution.md`).
    ///
    /// Observing synchronously right after construction is the point: reads go out to a dedicated queue, so at this
    /// moment they have not landed yet, and the value after landing is for real-machine verification.
    @Test("The family before the read lands is unresolved")
    func familyIsUnresolvedUntilFirstReadLands() {
        let resolver = FocusedElementResolver(
            notificationCenter: NotificationCenter(), frontmostProcessID: getpid())
        #expect(resolver.family == .unresolved)
    }

    @Test("update switches the family in both directions")
    func updateFlipsFamilyBothWays() {
        let resolver = makeResolver()

        resolver.update(family: .nonText)
        #expect(resolver.family == .nonText)

        resolver.update(family: .textField)
        #expect(resolver.family == .textField)

        resolver.update(family: .textArea)
        #expect(resolver.family == .textArea)
    }
}
