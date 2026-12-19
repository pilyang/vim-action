//
//  FocusedElementResolver.swift
//  VimAction
//

import AppKit
import ApplicationServices
import Foundation
import os

/// The element family the resolver reports — the adapter uses it to decide **whether to filter**.
///
/// The family does not diversify sequences: `.textField` uses **the same sequences** as `.textArea`
/// (TextArea sequences converge naturally in single-line fields, and a dedicated branch would worsen `dd`
/// in a multi-line search field into deleting everything whenever the role is misreported).
/// The family actually separates only two things: `o`/`O` for `.textField` (avoiding Return = submit) and
/// editing, Visual and command delegation for `.nonText`.
nonisolated enum ElementFamily: Sendable, CaseIterable {
    /// Multi-line text. The reference family every sequence was designed for, and the **fallback**.
    case textArea
    /// Single-line field. Editing is the same as `.textArea`; only `o`/`O` are filtered.
    case textField
    /// An element reported as definitely non-text (a Finder list, etc.).
    case nonText
    /// Right after an app switch, while the new app's first read has not landed yet.
    ///
    /// **A separate state, distinct from the fallback (`.textArea`)**: the fallback means "read it, and
    /// there is only evidence to treat it as text", while this one means "nothing is known yet". Filtering
    /// applies as for `.nonText`, at the cost of silently dropping one first edit within ~20ms after the
    /// switch (`20260801_element-family-resolution.md`).
    case unresolved
}

/// Focused element family cache — a resolver so that AX is not re-detected on every key press.
///
/// Same shape as `FrontmostAppGate`: notifications update a `@MainActor` cache, and **the tap callback
/// only reads the cache** (the light-callback invariant, `20260725_tap-main-runloop-and-callback-light.md`).
///
/// Unlike the app gate, though, updating involves **AX calls**. So reads happen on a dedicated serial queue,
/// not on main — the main thread makes no AX calls at all, a stronger guarantee than the light-callback
/// invariant. Measurements are the basis: on **first contact** with an app, reading focusedRole takes ~20ms
/// (all 6 apps), and with a 3ms cap all 6 fail with `kAXErrorCannotComplete`. Warm, it is 0.3–1.7ms. So
/// holding 3ms on main would make **the first check after every app switch a fallback**, leaving the Finder
/// risk the resolver targets in place (`20260802_ax-reads-off-main-50ms-timeout.md`).
@MainActor
final class FocusedElementResolver {
    /// Serial queue for AX reads only. It is serial not for ordering but **to avoid concurrent AX calls** —
    /// rapid app switches make reads overlap.
    private nonisolated static let readQueue = DispatchQueue(
        label: "dev.pilyang.VimAction.focusedElement", qos: .userInitiated)

    /// Creates the production resolver. Under unit tests (TEST_HOST = the app process) it **touches neither
    /// AX nor notifications** — with an isolated `NotificationCenter` and a `nil` pid no observer attaches
    /// and the cache stays at the fallback. Tests that verify classification and cache behavior call
    /// `update(family:)` directly (same rule as `FrontmostAppGate.forCurrentEnvironment()`).
    static func forCurrentEnvironment() -> FocusedElementResolver {
        isRunningUnderXCTest()
            ? FocusedElementResolver(notificationCenter: NotificationCenter(), frontmostProcessID: nil)
            : FocusedElementResolver()
    }

    /// Focused element family cache. Read by both the callback and tests.
    ///
    /// The initial value `.textArea` is a contract — filtering fires only "when definitely **reported** as
    /// non-text/TextField" (`20260801_element-family-resolution.md`).
    private(set) var family: ElementFamily = .textArea

    /// Token for discarding reads that arrive late. With rapid app switches, an earlier read can land later
    /// and **overwrite the cache with a stale family**.
    private var refreshToken = 0

    private let notificationCenter: NotificationCenter
    /// The observer is removed in the nonisolated `deinit`, so it must be readable outside isolation
    /// (same reason and same assertion as `FrontmostAppGate`: it is accessed only in init, deinit and the switch).
    private nonisolated(unsafe) var observerToken: NSObjectProtocol?
    private nonisolated(unsafe) var axObserver: AXObserver?
    /// The observed app. Read requests go out only with this pid, so it is swapped along on a switch.
    ///
    /// Reading is open because it is **the target of the dispatch path reader**: the callback carries this
    /// value in `DispatchContext`, and the post queue grabs the focused element with that pid. It pairs with
    /// the `family` from the same place, so the two can never point at different apps.
    private(set) var observedProcessID: pid_t?

    /// The focused element, app or window may have moved — the re-anchor trigger for the on-screen indicator.
    /// **Called only on main** (workspace notifications use `queue: .main`, the AX run loop source is on main).
    ///
    /// The resolver staying unaware of the indicator is the point: all it does here is announce "the
    /// geometry changed", and what to draw and how is entirely the consumer's job (wired like `onModeChange`).
    var onFocusGeometryChanged: (() -> Void)?

    /// `frontmostProcessID` is an `@autoclosure` as in `FrontmostAppGate` — tests supply the value without an
    /// `NSWorkspace` lookup. Injecting an isolated `NotificationCenter` as well avoids the live subscription.
    init(
        notificationCenter: NotificationCenter = NSWorkspace.shared.notificationCenter,
        frontmostProcessID: @autoclosure () -> pid_t? = NSWorkspace.shared.frontmostApplication?
            .processIdentifier
    ) {
        self.notificationCenter = notificationCenter
        // **Registering before seeding is the contract** (as in the app gate): reversed, an app switch
        // notification in between would be lost and the observer would stay stuck on the stale app.
        observerToken = notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] notification in
            let app =
                notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            // Delivered with queue: .main, so always on the main thread — the basis for assumeIsolated.
            MainActor.assumeIsolated {
                self?.attach(to: app?.processIdentifier)
                // Announce unconditionally **here, not inside** `attach`: `attach` returns early when the pid
                // is the same, so the hook would not fire when returning to the same app after its window
                // moved meanwhile. Here it also covers the path where the pid becomes nil (the target app
                // quit) — the indicator then has nowhere to attach and hides itself.
                self?.onFocusGeometryChanged?()
            }
        }
        attach(to: frontmostProcessID())
    }

    deinit {
        if let observerToken { notificationCenter.removeObserver(observerToken) }
        // If released with the observer still attached, the run loop source is left holding a dead refcon.
        Self.teardown(axObserver)
    }

    // MARK: - Classification (pure)

    /// The focused element's AX report → family. **A pure function that makes no AX call**, so it is
    /// verified with tables.
    ///
    /// What separates text from non-text is not the role but **whether `AXSelectedTextRange` is exposed**,
    /// because a role whitelist broke down under measurement: Finder reports `AXGroup` even with focus in a
    /// list, and `AXGroup` is the typical ambiguous role that Chromium and Electron also put on editable areas,
    /// so it cannot be classified as non-text. Attribute exposure, on the other hand, did separate them —
    /// Finder's `AXGroup` has 13 attributes **without** `AXSelectedTextRange`, while TextEdit, Notion, Slack
    /// and the Chrome address bar all **have** it. (Querying the value is no discriminator: Finder returns
    /// `.success` too. Only the name list separates them — `20260801_element-family-resolution.md`.)
    ///
    /// The role is used only when `exposesSelectedTextRange` is true, and then all it does is separate
    /// TextArea from TextField.
    nonisolated static func family(
        role: String?, subrole: String?, exposesSelectedTextRange: Bool
    ) -> ElementFamily {
        guard exposesSelectedTextRange else { return .nonText }
        guard let role else { return .textArea }
        if role == (kAXTextFieldRole as String) { return .textField }
        // Some apps report search and password fields through the subrole rather than the role.
        if let subrole,
            subrole == (kAXSearchFieldSubrole as String)
                || subrole == (kAXSecureTextFieldSubrole as String)
        {
            return .textField
        }
        // Every unknown role is the fallback — filtering fires only on a definite report.
        return .textArea
    }

    // MARK: - Cache update

    /// The cache update point — shared by read results and tests. Real AX notification wiring cannot be built
    /// in unit tests, so it is left to real-device verification, and unit tests call this entry point directly
    /// (the same split as `FrontmostAppGate.update`).
    func update(family: ElementFamily) {
        guard family != self.family else { return }
        self.family = family
        #if DEBUG
        // Logs only transitions — focus changes happen at the user's pace, so this is not spam, and session 2's
        // "per-app real reports vs. the measurement table" comparison reads exactly this log.
        Logger.eventTap.debug("focused element family → \(String(describing: family), privacy: .public)")
        #endif
    }

    /// App switch — moves the observer to the new app and re-reads the current focus.
    private func attach(to processID: pid_t?) {
        guard processID != observedProcessID else { return }
        Self.teardown(axObserver)
        axObserver = nil
        observedProcessID = processID

        // Dropping the previous app's family immediately is the contract — holding it would kill the whole
        // editing vocabulary right after moving from Finder (`.nonText`) to an editor.
        //
        // But the gap is filled with `.unresolved`, not the fallback. Judging the first key that arrives
        // before the read lands (cold, ~20ms) as the fallback **errs in the opposite direction**: in
        // measurement, a `u` right after a TextEdit → Finder switch slipped through that window and `Cmd-Z`
        // reached Finder (about 2 times in 3). With nothing to read (pid nil) there is no read at all, so the
        // fallback is then the final verdict (`20260801_element-family-resolution.md`).
        guard let processID else {
            update(family: .textArea)
            return
        }
        update(family: .unresolved)
        axObserver = Self.makeObserver(processID: processID, resolver: self)
        refresh()
    }

    /// Re-reads the focused element and applies it to the cache. **Every AX call is on the read queue.**
    fileprivate func refresh() {
        guard let processID = observedProcessID else { return }
        refreshToken &+= 1
        let token = refreshToken
        Self.readQueue.async { [weak self] in
            let family = Self.readFamily(processID: processID)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, token == self.refreshToken else { return }
                    self.update(family: family)
                }
            }
        }
    }

    // MARK: - AX (called only on the read queue)

    /// Reads the app's current focused element and decides the family. Whichever step fails, **the fallback
    /// is `.textArea`** — filtering fires only on a definite report.
    ///
    /// Taking only a pid is the point: no `AXUIElement` crosses the queue boundary, so no non-`Sendable` value
    /// ever crosses isolation (same rule as `ActionExecutor`'s CGEvent contract). Element lookup and timeout
    /// are handled by `AXRead`, so they use the same constants as the dispatch path reader.
    private nonisolated static func readFamily(processID: pid_t) -> ElementFamily {
        guard let element = AXRead.focusedElement(ofProcess: processID) else {
            return .textArea
        }

        var names: CFArray?
        guard AXUIElementCopyAttributeNames(element, &names) == .success,
            let attributes = names as? [String]
        else {
            return .textArea
        }
        return family(
            role: copyString(element, kAXRoleAttribute),
            subrole: copyString(element, kAXSubroleAttribute),
            exposesSelectedTextRange: attributes.contains(kAXSelectedTextRangeAttribute as String))
    }

    private nonisolated static func copyString(
        _ element: AXUIElement, _ attribute: String
    ) -> String? {
        AXRead.copyValue(element, attribute) as? String
    }

    /// Installs a `kAXFocusedUIElementChanged` observer on the app and attaches it to the main run loop.
    ///
    /// The callback stays light despite running on the main run loop because it **does not read AX** — it
    /// only hands off to the read queue through `refresh()`.
    private static func makeObserver(
        processID: pid_t, resolver: FocusedElementResolver
    ) -> AXObserver? {
        var observer: AXObserver?
        guard AXObserverCreate(processID, focusedElementChanged, &observer) == .success,
            let observer
        else {
            // A silent failure would make "why isn't it filtering?" undiagnosable in session 2.
            Logger.eventTap.notice(
                "AXObserver creation failed (pid \(processID, privacy: .public)) — family stays at fallback")
            return nil
        }
        let application = AXUIElementCreateApplication(processID)
        let status = AXObserverAddNotification(
            observer, application, kAXFocusedUIElementChangedNotification as CFString,
            Unmanaged.passUnretained(resolver).toOpaque())
        guard status == .success else {
            Logger.eventTap.notice(
                "AXObserver registration failed (pid \(processID, privacy: .public), AXError \(status.rawValue, privacy: .public)) — family stays at fallback"
            )
            return nil
        }
        // Window move and resize are **for the on-screen indicator only** (the family cache is unchanged when
        // a window moves). Registered on the app element, they are delivered for every window of that app,
        // so there is no need to re-register per window. **Coming after the focused element registration and
        // continuing on failure is the contract** — key dispatch depends on the family registration, and it
        // must not be lost over a decorative badge.
        for notification in [kAXWindowMovedNotification, kAXWindowResizedNotification] {
            let windowStatus = AXObserverAddNotification(
                observer, application, notification as CFString,
                Unmanaged.passUnretained(resolver).toOpaque())
            if windowStatus != .success {
                Logger.eventTap.notice(
                    "AXObserver window notification registration failed (pid \(processID, privacy: .public), \(notification as String, privacy: .public), AXError \(windowStatus.rawValue, privacy: .public)) — indicator cannot follow window moves"
                )
            }
        }
        CFRunLoopAddSource(
            CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
        return observer
    }

    private nonisolated static func teardown(_ observer: AXObserver?) {
        guard let observer else { return }
        CFRunLoopRemoveSource(
            CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
    }
}

/// `AXObserver` C callback — receives the signal that the focused element or window changed.
///
/// Ignoring the passed `element` and re-reading by pid is intended: no non-`Sendable` value has to be
/// passed to the queue, and a warm re-lookup measures under 1ms, so one round trip costs less than the
/// alternative. `nonisolated` is required — the project's default isolation is MainActor, so left alone this
/// function would be bound to MainActor, and an isolated function cannot be converted to a C function
/// pointer (same reason as `eventTapCallback`).
///
/// **It branches on the notification name**: window move and resize change only geometry, so only the
/// indicator hook is called and the family is not re-read — adding an AX round trip to the resolver's read
/// queue on every window drag would delay the focus family cache that queue feeds. **The default for an
/// unknown name being "both" is the contract**: whoever adds a notification later will not silently lose
/// family updates.
private nonisolated func focusedElementChanged(
    _ observer: AXObserver, _ element: AXUIElement, _ notification: CFString,
    _ refcon: UnsafeMutableRawPointer?
) {
    guard let refcon else { return }
    let resolver = Unmanaged<FocusedElementResolver>.fromOpaque(refcon).takeUnretainedValue()
    let name = notification as String
    let isWindowGeometry =
        name == (kAXWindowMovedNotification as String)
        || name == (kAXWindowResizedNotification as String)
    // The run loop source is attached to main, so this is always the main thread — the basis for
    // assumeIsolated (same pattern as `eventTapCallback`).
    MainActor.assumeIsolated {
        if !isWindowGeometry { resolver.refresh() }
        resolver.onFocusGeometryChanged?()
    }
}
