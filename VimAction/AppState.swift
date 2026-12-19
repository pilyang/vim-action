//
//  AppState.swift
//  VimAction
//

import AppKit
import Foundation
import Observation
import os
import Sparkle
import VimActionConfig
import VimEngine

/// Owner of the UI state the app shell observes and of the global components (permission monitor, event tap, config store).
@Observable
final class AppState {
    let permissionMonitor = AccessibilityPermissionMonitor()
    let eventTap: EventTapController
    /// The safety kill switch tap — does not share a lifecycle with the main tap. The firing effect is
    /// injected here: the kill tap does not know what gets turned off; the controller owns all off semantics.
    let killSwitch: KillSwitchTap
    /// Owner of the `~/.config/vim-action` config. init does no IO — actual seeding and loading happen
    /// only in bootstrap (behind the XCTest guard).
    let configStore: ConfigStore
    /// AppState creates the gate itself and injects it into the controller — it needs a handle to push
    /// the disable set on config load and reload (the controller does not know the config layer).
    private let frontmostAppGate: FrontmostAppGate
    /// The auto strategy probe — AppState creates and injects it for the same reason as the gate: config
    /// reload needs a handle to clear the verdict cache (`20260813_auto-verdict-pid-lifetime-and-runtime-demotion.md`).
    private let axTrustProber: AXTrustProber
    /// Shows the Dock icon only while the Settings window is open. `SettingsView.onAppear` reports the
    /// opening and the controller catches the closing itself via window notifications, so creation here,
    /// not `bootstrap`, is all the wiring there is.
    let dockIcon = DockIconController.forCurrentEnvironment()
    /// The on-screen mode indicator. All its wiring sits behind `bootstrap()`'s XCTest guard, so it does
    /// nothing in tests (with no inputs ever pushed, the display check is blocked entirely), and the overlay
    /// panel is created only on first display. It is not `private` because the Settings General tab binds
    /// its toggle.
    let modeIndicator = ModeIndicatorController()
    /// Owner of the launch-at-login toggle. It stores no state and reflects the system registration
    /// directly, so the wiring is just creation and `refresh()` in the window-open hook (nothing for bootstrap).
    let launchAtLogin = LaunchAtLoginController()
    /// Sparkle automatic updates. Created but not started (`startingUpdater: false`) — it is started only
    /// in bootstrap (behind the XCTest guard). Tests and previews must not run the update check scheduler
    /// or fetch the appcast over the network (the same as the no-IO-in-init convention).
    private let updaterController = SPUStandardUpdaterController(
        startingUpdater: false, updaterDelegate: nil, userDriverDelegate: nil)

    /// Update handle used by the menu bar and Settings UI — the entry point for manual checks and the automatic check setting.
    var updater: SPUUpdater { updaterController.updater }

    /// Display reconfiguration subscription (⑤). It shares the app's lifecycle so there is no removal path,
    /// but dropping the token would leave the notification center holding a dead observer.
    @ObservationIgnored private var screenParametersObserver: NSObjectProtocol?

    /// Whether the Settings window should be pushed up once at launch — consumed by the menu bar label
    /// (`MenuBarLabel`). `openSettings` is a SwiftUI environment action that cannot be called outside a
    /// view, so `bootstrap()` only raises the signal and a rendered view does the actual opening.
    private(set) var needsOnboardingPresentation = false

    init() {
        let gate = FrontmostAppGate.forCurrentEnvironment()
        let store = ConfigStore()
        let prober = AXTrustProber.forCurrentEnvironment()
        frontmostAppGate = gate
        configStore = store
        axTrustProber = prober
        let eventTap = EventTapController(
            frontmostAppGate: gate,
            axTrustProber: prober,
            profileProvider: { [weak store] bundleID in
                // A lookup arriving after the store is gone (= app teardown) — it means "no config layer",
                // not "no profile", so `.empty` is right, not the bundled default strategy.
                store?.resolvedProfile(for: bundleID) ?? .empty
            })
        self.eventTap = eventTap
        killSwitch = KillSwitchTap { eventTap.triggerKillSwitch() }
    }

    /// Once at app start: seed and load config → check permission → try installing the tap; if not granted, start polling for the grant.
    func bootstrap() {
        // Do not start up while unit tests launched via TEST_HOST are running —
        // tests must not install a live event tap or run permission polling,
        // and config seeding must not touch the real `~/.config`.
        if isRunningUnderXCTest() {
            // If this variable leaks into a normal launch the whole app is disabled, so leave a trace.
            Logger.eventTap.notice("XCTest environment variable detected — skipping bootstrap (tap install and permission polling disabled)")
            return
        }
        // Config comes **before** the tap install — if the tap came up with the gate's disable set empty,
        // a relaunch with TCC already granted would briefly expose disabled apps without the gate.
        configStore.seedAndLoad()
        frontmostAppGate.update(disabledBundleIDs: configStore.disabledBundleIDs)
        // Every successful main tap install is followed by the kill tap install — the order contract (the kill
        // tap head-inserts later) is kept by structure rather than call order, and this becomes the only retry
        // path if kill tap creation failed at bootstrap. Kill tap installation is idempotent.
        eventTap.onTapInstalled = { [killSwitch] in
            killSwitch.startIfPermitted()
        }
        permissionMonitor.onGranted = { [eventTap, killSwitch] in
            // The order is the contract — see the KillSwitchTap.startIfPermitted comment (on session fallback
            // the later head-inserted tap receives first, so the kill tap must come after).
            // If the main tap install succeeds, the hook above already brings up the kill tap; the call below
            // brings up at least the kill tap even when the main tap install fails (both idempotent).
            eventTap.startIfPermitted()
            killSwitch.startIfPermitted()
        }
        permissionMonitor.refresh()
        // Always called, even when not granted — the "install held back" log must be observable at launch.
        // Follows the same order contract as onGranted above.
        eventTap.startIfPermitted()
        killSwitch.startIfPermitted()
        if !permissionMonitor.isTrusted {
            permissionMonitor.startPollingUntilGranted()
        }
        // On-screen indicator — all five triggers are wired here. Whether it shows is decided by **the same
        // ladder** as the menu bar (`menuBarIndicator`), so the two displays have no room to disagree.
        //
        // ① Mode change (called in the tap callback's synchronous section — the hook only enqueues).
        eventTap.onModeChange = { [weak self] in
            guard let self else { return }
            modeIndicator.modeDidChange(indicatorInputs)
        }
        // ② Focused element change, app activation, window move and resize (the resolver reports on main).
        eventTap.onFocusGeometryChanged = { [weak self] in
            self?.reanchorIndicator()
        }
        // ⑤ Display reconfiguration — resolution change, undocking, display rearrangement. A trigger the
        // 1-second flash never had: the persistent badge survives those events, but its coordinates go stale.
        screenParametersObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil,
            queue: .main
        ) { [weak self] _ in
            // Delivered with queue: .main, so always on the main thread — the basis for assumeIsolated.
            MainActor.assumeIsolated { self?.reanchorIndicator() }
        }
        // ③ Ladder change — the re-arm loop below is the only trigger.
        trackIndicatorLadder()
        // Start update checks — a side feature unrelated to the input pipeline, so it comes after the core (config, tap).
        // Reads SUFeedURL and SUPublicEDKey from Info.plist; the scheduler runs if automatic checks were consented to.
        updaterController.startUpdater()
        needsOnboardingPresentation = shouldPresentOnboarding(
            isTrusted: permissionMonitor.isTrusted, defaults: .standard)
    }

    /// The one bundle of state the four indicator triggers push together — **the only place that reads the
    /// ladder inputs.** The controller never queries the ladder itself, so the display check stays one pure function.
    private var indicatorInputs: ModeIndicatorController.Inputs {
        .init(
            mode: eventTap.mode, indicator: menuBarIndicator,
            processID: eventTap.observedProcessID)
    }

    /// Shared entry for ② and ⑤ — the anchor may have moved.
    private func reanchorIndicator() {
        modeIndicator.anchorDidChange(indicatorInputs)
    }

    /// ③ Ladder change trigger — tap failure, master off, kill switch, per-app disabled, Secure Input and
    /// config reload have no hooks, but all their results fold into the single `menuBarIndicator`. So
    /// **observe that and re-arm whenever it changes**.
    ///
    /// **The observation block producing only a value, with no side effects, is the contract**: calling a
    /// controller method inside it would also track the controller's internal state (read-in-progress flags
    /// and so on), and the loop would wake itself up every time a read finishes.
    ///
    /// `onChange` is called **in willSet**, so state read there is the old value, and on the kill switch path
    /// it may be off main — so it only schedules a hop, and the re-arm reads the current value again.
    /// Transitions between onChange and the re-arm are untracked and lost, but each re-arm **converges to the
    /// current state**, so this is no problem (which is why `reconcile` must compare only with its own current
    /// display, not with the previous event).
    private func trackIndicatorLadder() {
        let inputs = withObservationTracking {
            indicatorInputs
        } onChange: { [weak self] in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.trackIndicatorLadder() }
            }
        }
        modeIndicator.stateDidChange(inputs)
    }

    /// The Settings window came on screen — if that was onboarding, finish it here. The check keys on the
    /// key's **existence**, not its value (`shouldPresentOnboarding`), so it must be written here.
    ///
    /// The flag is cleared **where the window actually appeared**, not where the open was requested — in
    /// between, `SettingsView` reads the flag to pick the tab to open, and if opening fails silently the flag
    /// stays and the next launch tries again. Every path that opens the Settings window calls this, so it must be idempotent.
    func settingsWindowDidAppear() {
        dockIcon.settingsWindowDidAppear()
        // The user can turn the login item off in System Settings without notice — asking again every time the
        // window opens keeps the toggle from drifting from the real state (the very reason there is no mirror).
        launchAtLogin.refresh()
        guard needsOnboardingPresentation else { return }
        needsOnboardingPresentation = false
        UserDefaults.standard.set(true, forKey: PreferenceKeys.didShowOnboarding)
    }

    /// The Settings view attached to its window — hands over the reference window for the Dock icon's
    /// close check (called by `SettingsWindowReader`).
    func settingsWindowDidConnect(_ window: NSWindow) {
        dockIcon.settingsWindowDidConnect(window)
    }

    /// Entry point for the menu's 'Reload Config' — a reload is complete only once the result reaches the gate.
    /// Returns false = a whole-file error exists (the previous valid config stays in effect) — the caller
    /// (the menu) shows it to the user. Profiles need no push — dispatch looks up `configStore` on every key
    /// (`profileProvider`).
    func reloadConfig() -> Bool {
        let succeeded = configStore.reload()
        frontmostAppGate.update(disabledBundleIDs: configStore.disabledBundleIDs)
        // Cleared whether or not the reload succeeded — even on failure (previous valid config kept) the user
        // was in the middle of changing the config, so there is no ground to keep trusting old verdicts, and
        // pending = keyboard is fully functional, so clearing is always the safe direction.
        axTrustProber.clearVerdicts()
        return succeeded
    }

    /// The app the menu convenience features target — the **non-self cache**, not the frontmost cache.
    /// Opening the menu can itself make VimAction frontmost, so `frontmostBundleID` cannot be used.
    var frontmostTargetBundleID: String? { frontmostAppGate.lastNonSelfBundleID }

    /// Whether the menu item title is 'Open Profile' or 'Create Profile'.
    func hasProfile(for bundleID: String) -> Bool { configStore.hasProfile(for: bundleID) }

    /// The menu's "Strategy:" line — folds the non-self frontmost app's (declared strategy, verdict) into
    /// display text (the observation in architecture `auto-strategy-probe.md`).
    ///
    /// The pid comes from the gate's non-self pair (`lastNonSelfProcessID`) — updated as one pair from the
    /// same notification as the `bundleID` the caller (the menu) passes, so the label and the verdict never
    /// point at different apps. The verdict cache (`AXTrustProber`) and the gate are both `@Observable`, so
    /// app switches and verdict transitions re-evaluate the menu body.
    func strategyStatusLine(for bundleID: String) -> String {
        strategyStatusText(
            declared: configStore.resolvedProfile(for: bundleID).strategy,
            verdict: axTrustProber.verdict(for: frontmostAppGate.lastNonSelfProcessID))
    }

    /// The menu's 'Open Profile' — if there is none, creates a comments-only scaffold and opens it.
    /// Both failures have a fallback: a click must not become a silent no-op.
    func openProfile(for bundleID: String) {
        guard let path = configStore.prepareProfileFile(for: bundleID) else {
            // The user has to know about a creation failure — report it the same way as a 'Reload Config' failure.
            warn(
                "Couldn't create the profile file",
                "VimAction could not write \(configStore.profilePath(for: bundleID)).\n\nCheck the folder's permissions — details are in the log (category \"config\")."
            )
            return
        }
        openFile(at: path)
    }

    /// The menu's 'Enable for This App' — edits only that app's entry in `config.yaml` and applies it at once.
    ///
    /// When it cannot write (error state, a file that cannot be edited safely, permissions), it falls back to
    /// **an alert + opening the file**. If a toggle click became a silent no-op, the user would read the app as broken.
    func setAppEnabled(_ bundleID: String, enabled: Bool) {
        // A change counts only when **both** the write and the apply succeed — if the reload fails after the
        // write, the file has changed while the checkmark has not, which is also a case where the user must see the file.
        if configStore.setAppEnabled(bundleID, enabled: enabled), reloadConfig() { return }
        warn(
            "Couldn't update config.yaml",
            "VimAction did not apply \"\(bundleID): \(enabled)\" — details are in the log (category \"config\").\n\nOpening \(ConfigPaths.configPath) so you can set it under \"apps:\" yourself, then use \"Reload Config\"."
        )
        openConfigFile()
    }

    /// 'Open config.yaml', shared by the menu and Settings.
    func openConfigFile() {
        openFile(at: ConfigPaths.configPath)
    }

    /// With no default app for .yaml, `open` fails silently — then point at it in Finder instead.
    private func openFile(at path: String) {
        if !NSWorkspace.shared.open(URL(fileURLWithPath: path)) {
            NSWorkspace.shared.selectFile(path, inFileViewerRootedAtPath: ConfigPaths.directory)
        }
    }

    /// A failure the user must see. As an LSUIElement app, without `activate` the alert sinks behind other windows.
    private func warn(_ message: String, _ detail: String) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = message
        alert.informativeText = detail
        alert.runModal()
    }

    /// The state the menu bar shows — the priority ladder is owned solely by `MenuBarIndicator.resolve`,
    /// and the three below are mere derivations of its result.
    ///
    /// Per-app disable is asked on the **non-self cache axis** — the display does not waver when an icon
    /// click makes VimAction frontmost, and it always matches the menu checkmark.
    var menuBarIndicator: MenuBarIndicator {
        .resolve(
            status: eventTap.status,
            isInterceptionEnabled: eventTap.isInterceptionEnabled,
            isTargetAppDisabled: frontmostAppGate.isTargetAppDisabled,
            mode: eventTap.mode)
    }

    /// Menu bar glyph (PRD §7.7 minimal implementation).
    var menuBarGlyph: String { menuBarIndicator.glyph }

    /// True only in Visual-line — the menu bar label tells the wise apart with the custom "Vl" glyph
    /// (the fill axis means "blocking or not", so it cannot be reused for the wise).
    var menuBarShowsVisualLineGlyph: Bool { menuBarIndicator.showsVisualLineGlyph }

    /// The final glyph image the menu bar label draws. Every state glyph renders with the same symbol
    /// configuration so the sizes match — with split render paths, SF Symbols get a size from the SwiftUI
    /// font and the custom "Vl" a fixed size, and they disagree.
    var menuBarImage: NSImage {
        menuBarShowsVisualLineGlyph
            ? .visualLineMenuBarGlyph
            : .menuBarSymbol(named: menuBarGlyph)
    }

    /// Human-readable menu bar state text, for VoiceOver and the like.
    var menuBarAccessibilityLabel: String { menuBarIndicator.accessibilityLabel }
}

/// Display text for the menu's "Strategy:" line — (declared strategy, verdict) → 3 states. A pure free
/// function of the same kind as `configStatusText`, so it is table-tested.
///
/// The point is not to reuse `effectiveStrategy(_:verdict:)`: that fold turns both pending and untrusted
/// into keyboard and cannot express "probing" — auto is the only place where the display splits three
/// ways (exactly the fold rule that explicit strategies ignore the verdict).
nonisolated func strategyStatusText(
    declared: ProfileStrategy, verdict: AXTrustVerdict
) -> String {
    switch declared {
    case .accessibility:
        return "Strategy: AX"
    case .keyboard:
        return "Strategy: Keyboard"
    case .auto:
        switch verdict {
        case .pending: return "Strategy: probing…"
        case .trusted: return "Strategy: AX"
        case .untrusted: return "Strategy: Keyboard"
        }
    }
}

/// `nonisolated` — all four are pure derivations, read outside isolation by the menu bar ladder
/// (`MenuBarIndicator`) and the overlay display check.
nonisolated extension Mode {
    /// SF Symbol name shown in the menu bar item. The macOS presentation lives only in the app layer
    /// (the engine's `Mode` knows nothing of the platform). fill is the "blocks keys or not" axis — blocking
    /// modes (Normal/Visual) are filled, the pass-through mode (Insert) is not. Visual-line shows the custom
    /// "Vl" template glyph (`NSImage.visualLineMenuBarGlyph`) instead, and the value here is the fallback
    /// (`AppState.menuBarShowsVisualLineGlyph`).
    var menuBarGlyph: String {
        switch self {
        case .normal: "n.square.fill"
        case .insert: "i.square"
        case .visualChar, .visualLine: "v.square.fill"
        }
    }

    /// Human-readable mode name, for accessibility labels and the like.
    var displayName: String {
        switch self {
        case .normal: "Normal"
        case .insert: "Insert"
        case .visualChar: "Visual"
        case .visualLine: "Visual Line"
        }
    }

    /// Whether this mode keeps a persistent badge. **Every mode but Insert** — Insert is the default state,
    /// the "just type" state, so a display there is noise, and for the badge to mean "you are in a risky mode
    /// now" it must be absent in the default state (`20260914_mode-indicator-display-policy.md`).
    /// The flash appears in every mode regardless — switch feedback is complete only when `i`, `a` and
    /// `Esc` are all confirmed.
    var showsPersistentBadge: Bool { self != .insert }

    /// The label printed on the on-screen indicator pill. It differs from `displayName` because of width —
    /// the pill appears next to the element, and "Visual Line" is long enough to cover the input field.
    var overlayLabel: String {
        switch self {
        case .normal: "NORMAL"
        case .insert: "INSERT"
        case .visualChar: "VISUAL"
        case .visualLine: "V-LINE"
        }
    }
}

extension NSImage {
    /// The shared symbol configuration for menu bar glyphs — pinned in one place so every state glyph
    /// renders at the same size.
    private static let menuBarSymbolConfiguration = NSImage.SymbolConfiguration(
        pointSize: 15, weight: .regular
    )

    /// Renders an SF Symbol with the shared menu bar configuration. Names come only from constants in
    /// this file, so they are always valid.
    static func menuBarSymbol(named name: String) -> NSImage {
        let symbol = NSImage(systemSymbolName: name, accessibilityDescription: nil)!
        return symbol.withSymbolConfiguration(menuBarSymbolConfiguration) ?? symbol
    }

    /// Menu bar glyph for Visual-line only — SF Symbols' letter squares hold a single letter (there is no
    /// vl.square), so this draws a custom template image with "Vl" cut out of a filled square.
    /// It is drawn on the real `square.fill` symbol (shared configuration), so its size, corners and
    /// proportions match the other mode glyphs, and as an isTemplate image the system applies the light/dark appearance.
    static let visualLineMenuBarGlyph: NSImage = {
        let base = menuBarSymbol(named: "square.fill")
        let image = NSImage(size: base.size, flipped: false) { rect in
            base.draw(in: rect)
            // 0.62 and -0.4 match the cutout metrics of the SF letter symbols — confirmed by pixel scan to
            // match v.square.fill's letter bbox (height 7.5pt, y 4.5).
            let text = NSAttributedString(
                string: "Vl",
                attributes: [
                    .font: NSFont.systemFont(ofSize: rect.height * 0.62, weight: .bold),
                    .foregroundColor: NSColor.black,
                ]
            )
            let textSize = text.size()
            NSGraphicsContext.current?.cgContext.setBlendMode(.destinationOut)
            text.draw(
                at: NSPoint(x: rect.midX - textSize.width / 2, y: rect.midY - textSize.height / 2 - 0.4)
            )
            return true
        }
        image.isTemplate = true
        return image
    }()
}
