//
//  SettingsView.swift
//  VimAction
//

import Sparkle
import SwiftUI
import VimActionConfig

/// Settings window tabs. Separates four things of different nature — what you look at often
/// (per-app config access), what you look at once (permissions), on-screen taste (the on-screen
/// indicator), and reference (version and links).
private enum SettingsTab: Hashable {
    case general, indicator, apps, about
}

/// The Settings window. Only switches tabs; each tab owns its content.
struct SettingsView: View {
    let appState: AppState

    /// Apps by default — in real use, the reason to reopen the window is almost always to check
    /// the config file status. The tab **order** puts General first, per macOS convention.
    @State private var selection: SettingsTab

    /// Only the first window opened by launch onboarding must be General — the purpose of opening
    /// that window is to show the permission block. The flag is lowered only in `onAppear`, so it
    /// is still true here.
    init(appState: AppState) {
        self.appState = appState
        _selection = State(initialValue: appState.needsOnboardingPresentation ? .general : .apps)
    }

    var body: some View {
        TabView(selection: $selection) {
            GeneralTab(appState: appState)
                .tabItem { Label("General", systemImage: "gearshape") }
                .tag(SettingsTab.general)
            IndicatorTab(appState: appState)
                .tabItem { Label("Indicator", systemImage: "text.cursor") }
                .tag(SettingsTab.indicator)
            AppsTab(appState: appState)
                .tabItem { Label("Apps", systemImage: "square.grid.2x2") }
                .tag(SettingsTab.apps)
            AboutTab(updater: appState.updater)
                .tabItem { Label("About", systemImage: "info.circle") }
                .tag(SettingsTab.about)
        }
        // Tabs differ in content height, but the window is fixed at one size — keeping things in
        // place beats resizing the window on every tab switch. Overflowing content (General with
        // Diagnostics expanded) scrolls inside the grouped Form itself. Without a height, the
        // greedy grouped Form freezes the window at an arbitrary height (measured 450pt) and long
        // tabs get cut off without scrolling.
        .frame(width: 460, height: 560)
        // Show the Dock icon only while the Settings window is open. Why `onAppear` is the only
        // reliable open signal (the window never becomes key) and why window notifications
        // handle closing is explained in `DockIconController`. The closing counterpart is not
        // `onDisappear`. The reference window for the close check is handed over separately by
        // the reader below — at `onAppear` time the window may not be `isVisible` yet, so
        // enumerating here would come back empty-handed.
        //
        // **It must be on the TabView root** — inside a single tab, the hook would not fire when
        // another tab opens by default, and the Dock icon would not appear even with the window
        // open. Calling again is harmless (handing over the window is only an assignment, and the
        // equality guard of `apply` blocks reapplying the policy).
        .background(SettingsWindowReader { appState.settingsWindowDidConnect($0) })
        .onAppear { appState.settingsWindowDidAppear() }
    }
}

/// The channel that hands over the Settings window — the moment the view attaches to a window
/// (`viewDidMoveToWindow`), it passes its own `NSWindow`. The view is inside the Settings window,
/// so the window passed is the Settings window — unlike searching `NSApp.windows` with a
/// predicate there is no guessing, and unlike `onAppear` it does not depend on window-state
/// timing. Detaching from the window (`window == nil`) does nothing — handling the close is the
/// job of `NSWindow.willCloseNotification`.
private struct SettingsWindowReader: NSViewRepresentable {
    let onConnect: (NSWindow) -> Void

    func makeNSView(context: Context) -> ReaderView {
        let view = ReaderView()
        view.onConnect = onConnect
        return view
    }

    func updateNSView(_ view: ReaderView, context: Context) {
        view.onConnect = onConnect
    }

    final class ReaderView: NSView {
        var onConnect: ((NSWindow) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { onConnect?(window) }
        }
    }
}

/// Permission status + behavior options + (collapsed) diagnostics.
private struct GeneralTab: View {
    let appState: AppState

    var body: some View {
        @Bindable var eventTap = appState.eventTap
        Form {
            // At the very top when not trusted — in that state this must be resolved before
            // anything else. Once trusted it is a one-line confirmation and moves below Behavior.
            if !appState.permissionMonitor.isTrusted { permissionSection }
            Section("Behavior") {
                // A toggle reflecting the system registration status, not a stored setting, so it
                // is not `@Bindable` — a write is a register/unregister attempt, and the displayed
                // value is decided by the status re-read afterwards (on failure the toggle simply
                // springs back here).
                Toggle(
                    "Launch at login",
                    isOn: Binding(
                        get: { appState.launchAtLogin.isEnabled },
                        set: { appState.launchAtLogin.setEnabled($0) }))
                if let message = appState.launchAtLogin.failureMessage {
                    Text(message)
                        .font(.footnote)
                        .foregroundStyle(.red)
                } else {
                    Text("VimAction starts in the background when you log in — menu bar only, no window.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                // The controller property (didSet) handles both the value and the engine update —
                // the same model as the interception toggle.
                Toggle("Exit Normal mode on ⌘/⌥ shortcuts", isOn: $eventTap.isNormalModeEscapeEnabled)
                Text(
                    "After a Command or Option shortcut (Spotlight, Raycast, …), VimAction returns to Insert mode so your next typing isn't blocked. When off, those shortcuts still pass through to the app — you just stay in Normal mode."
                )
                .font(.footnote)
                .foregroundStyle(.secondary)
            }
            Section("Updates") {
                UpdaterSettingsToggle(updater: appState.updater)
                Text("VimAction periodically checks GitHub for new versions and always asks before installing.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            if appState.permissionMonitor.isTrusted { permissionSection }
            Section {
                // No reason to look at this in normal operation; it is needed only when something
                // seems wrong.
                DisclosureGroup("Diagnostics") {
                    LabeledContent(
                        "Event Tap",
                        value: eventTapStatusText(
                            status: eventTap.status,
                            interceptionEnabled: eventTap.isInterceptionEnabled))
                    LabeledContent(
                        "Kill Switch",
                        value: killSwitchStatusText(
                            installation: appState.killSwitch.installation,
                            isTrusted: appState.permissionMonitor.isTrusted))
                    Text(
                        "Press ⌃⌥⌘⎋ (Control-Option-Command-Escape) to turn interception off — it works even if VimAction stops responding. Turn it back on from the menu bar."
                    )
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
    }
}

private extension GeneralTab {
    /// The same section is used in two places, before and after trust — only the position differs;
    /// the content is one.
    @ViewBuilder var permissionSection: some View {
        Section("Permissions") {
            LabeledContent("Accessibility") {
                if appState.permissionMonitor.isTrusted {
                    Label("Granted", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                } else {
                    Text("Required")
                        .foregroundStyle(.secondary)
                }
            }
            if !appState.permissionMonitor.isTrusted {
                Button("Request Permission…") {
                    appState.permissionMonitor.requestWithPrompt()
                }
                Button("Open System Settings") {
                    appState.permissionMonitor.openSystemSettings()
                }
                Text("Once granted, VimAction detects it automatically and activates without relaunching.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

/// On-screen mode indicator — on/off, when it shows, and the form of the persistent display. It is
/// a different kind of thing from system behavior (login and escape in General), hence a separate
/// tab; more appearance options go in this tab.
private struct IndicatorTab: View {
    let appState: AppState

    var body: some View {
        @Bindable var modeIndicator = appState.modeIndicator
        Form {
            Section {
                // The controller property (didSet) handles the value, persistence and display — the
                // view only binds.
                Toggle("Show on-screen mode indicator", isOn: $modeIndicator.isEnabled)
                Text("A label flashes near the caret (or the focused field) whenever the mode changes.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                // Persistent display on/off — the same ownership model as the toggle (controller
                // property didSet). An opt-out for users who find the persistent display noisy; on
                // by default. Disabled when the indicator is off, since there is nothing to choose.
                Picker("Show", selection: $modeIndicator.isPersistentEnabled) {
                    Text("Only when the mode changes").tag(false)
                    Text("Also while in Normal or Visual mode").tag(true)
                }
                .disabled(!modeIndicator.isEnabled)
                // The form of the persistent display — same ownership model. Display text lives in
                // the view like the tab's other items. Disabled when there is no persistent display
                // (indicator off, or flash only), since there is no form to choose.
                Picker("Indicator style", selection: $modeIndicator.style) {
                    Text("Badge near the focused field").tag(ModeIndicatorPresentationStyle.badge)
                    Text("Focused window border").tag(ModeIndicatorPresentationStyle.windowBorder)
                    Text("Screen border").tag(ModeIndicatorPresentationStyle.screenBorder)
                }
                .disabled(!modeIndicator.isEnabled || !modeIndicator.isPersistentEnabled)
                Text(
                    "While you're in Normal or Visual mode, a small badge stays next to the field — or a colored frame surrounds the focused window or the whole screen, with the mode label in its top-right corner."
                )
                .font(.footnote)
                .foregroundStyle(.secondary)
            }
            // Colors are a separate Section — above is "what shows and when", here is "in which
            // color", a different axis. When the indicator is off there is no reason to pick any of
            // the three, so the whole section is disabled.
            Section("Colors") {
                ColorPicker("Normal", selection: colorBinding(\.normalColor), supportsOpacity: true)
                ColorPicker("Insert", selection: colorBinding(\.insertColor), supportsOpacity: true)
                ColorPicker("Visual", selection: colorBinding(\.visualColor), supportsOpacity: true)
                // Back to unset — the controller removes the keys and draws with the accent color
                // again. Nothing to do if all three are already unset.
                Button("Reset to system accent") {
                    modeIndicator.normalColor = nil
                    modeIndicator.insertColor = nil
                    modeIndicator.visualColor = nil
                }
                .disabled(
                    modeIndicator.normalColor == nil && modeIndicator.insertColor == nil
                        && modeIndicator.visualColor == nil)
                Text(
                    "VISUAL and V-LINE share the Visual color. Insert mode has no persistent indicator, so its color only shows in the flash when you switch modes. The mode label stays fully opaque, so it still reads on a translucent background."
                )
                .font(.footnote)
                .foregroundStyle(.secondary)
            }
            .disabled(!modeIndicator.isEnabled)
        }
        .formStyle(.grouped)
    }

    /// The effective color the Picker shows when unset — **the sRGB interpretation of the accent
    /// color at that moment**.
    private var accentColor: NSColor {
        NSColor.controlAccentColor.usingColorSpace(.sRGB) ?? .controlAccentColor
    }

    /// The `ColorPicker` binding. get returns the effective color (user color ?? accent color); set
    /// assigns to the controller property — persistence and display both belong to the controller,
    /// and the view only carries the value.
    ///
    /// **Not assigning a value equal to the effective color is the contract**: the color panel sends
    /// the current color back through set just by opening, and accepting it would freeze unset
    /// (= the dynamic accent color) into a **snapshot** of the accent color, so changing the accent
    /// color would no longer be followed and only the Reset button would light up. The comparison
    /// uses hex strings — `NSColor` equality wobbles with color-space instances even for the same
    /// color. Deliberately picking exactly the accent color while unset keeps it unset, but that is
    /// not observable since the appearance is the same.
    private func colorBinding(
        _ keyPath: ReferenceWritableKeyPath<ModeIndicatorController, NSColor?>
    ) -> Binding<Color> {
        let controller = appState.modeIndicator
        return Binding(
            get: { Color(nsColor: controller[keyPath: keyPath] ?? accentColor) },
            set: { picked in
                let new = NSColor(picked)
                let effective = controller[keyPath: keyPath] ?? accentColor
                guard ModeIndicatorColor.hex(from: new) != ModeIndicatorColor.hex(from: effective)
                else { return }
                controller[keyPath: keyPath] = new
            })
    }
}

/// Config file status — **read-only.** The file owns config editing. The only thing the UI writes is
/// the per-app toggle in the menu bar, and even that is a line edit of that app's line, not a
/// re-serialization (20260809_settings-storage-boundary-and-ui-writes).
private struct AppsTab: View {
    let appState: AppState

    var body: some View {
        Form {
            Section("Configuration") {
                LabeledContent(
                    "Status",
                    value: configStatusText(
                        profileCount: appState.configStore.resolvedProfiles.count,
                        errors: appState.configStore.errors))
                ForEach(appState.configStore.errors, id: \.self) { error in
                    Text("\((error.file as NSString).lastPathComponent) — \(error.message)")
                        .font(.footnote)
                        .foregroundStyle(.red)
                }
                if !appState.configStore.warnings.isEmpty {
                    Text(
                        "\(appState.configStore.warnings.count) invalid entries ignored — details in log (category \"config\")."
                    )
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                }
                LabeledContent("Disabled Apps") {
                    ScrollingValueList(
                        text: disabledAppsText(appState.configStore.disabledBundleIDs))
                }
                LabeledContent("Profiles") {
                    ScrollingValueList(
                        text: profilesText(appState.configStore.appliedSnapshot.profiles))
                }
                Button("Open config.yaml") { appState.openConfigFile() }
                Button("Open Config Folder") {
                    NSWorkspace.shared.selectFile(
                        nil, inFileViewerRootedAtPath: ConfigPaths.directory)
                }
                Text("Edit the files directly, then use \"Reload Config\" in the menu bar to apply.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

/// Version + update check + external links.
private struct AboutTab: View {
    let updater: SPUUpdater

    /// The actual version in the bundle Info.plist (`CFBundleShortVersionString` = MARKETING_VERSION).
    /// Prevents hard-coded drift.
    private var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "—"
    }

    var body: some View {
        Form {
            Section("VimAction") {
                LabeledContent("Version", value: appVersion)
                CheckForUpdatesView(updater: updater)
            }
            Section("Links") {
                Link("GitHub Repository", destination: AboutLinks.repository)
                Link("Report an Issue", destination: AboutLinks.issues)
                Link("Keybindings Reference", destination: AboutLinks.keybindings)
            }
        }
        .formStyle(.grouped)
    }
}

/// Literal URL constants — created only here, so always valid (the same grounds as
/// `NSImage.menuBarSymbol`).
private enum AboutLinks {
    static let repository = URL(string: "https://github.com/pilyang/vim-action")!
    static let issues = URL(string: "https://github.com/pilyang/vim-action/issues")!
    static let keybindings = URL(
        string: "https://github.com/pilyang/vim-action/blob/main/docs/KEYBINDINGS.md")!
}

/// Derives the "Event Tap" row text from (install status, interception toggle). `.running` only
/// means the tap is installed and healthy, regardless of interception, so when interception is off
/// it must show "Disabled" to match the real state (the same precedence as
/// `MenuBarIndicator.resolve`). A pure function taking the status as an argument, so unit tests
/// can cover every branch.
///
/// **Per-app disabled does not come in here** — this row speaks of the global state of tap
/// installation and health; per-app off is shown by the off-app list in the Apps tab and the menu
/// bar glyph.
func eventTapStatusText(status: EventTapController.Status, interceptionEnabled: Bool) -> String {
    switch status {
    // .secureInput is also "Disabled" when the toggle is off — the state the user turned off takes
    // precedence over the OS's temporary suppression display (the same precedence as
    // `MenuBarIndicator.resolve`).
    case .running, .secureInput:
        interceptionEnabled ? status.displayName : "Disabled"
    default: status.displayName
    }
}

/// Bounds a value row that grows vertically with its item count (the disabled-app list, the
/// profile list) to the height of its first few lines and scrolls the rest. Unbounded, a single
/// row pushes the whole section away.
///
/// Both reasons for taking the height from **a hidden template of the first lines** are
/// measurements: inside a grouped Form row, `.frame(maxHeight:)` on a `ScrollView` is not clamped
/// and the whole list shows; and hard-coding a pt constant miscounts lines because the line height
/// of a SwiftUI `Text` (16pt) differs from the NSFont metric of the same font (19pt). The first N
/// lines rendered in the same font are the exact ruler by SwiftUI's own measure.
private struct ScrollingValueList: View {
    let text: String

    private static let maxVisibleRows = 5

    var body: some View {
        Text(template)
            .hidden()
            .overlay {
                ScrollView {
                    Text(text).frame(maxWidth: .infinity, alignment: .trailing)
                }
                .scrollBounceBehavior(.basedOnSize)
            }
            .foregroundStyle(.secondary)
    }

    /// The actual first N lines — with fewer lines it takes only that much (no blank space left).
    private var template: String {
        text.split(separator: "\n", omittingEmptySubsequences: false)
            .prefix(Self.maxVisibleRows)
            .joined(separator: "\n")
    }
}

/// "Disabled Apps" row text — a pure function, so unit tests cover every branch (the same pattern
/// as `eventTapStatusText`).
func disabledAppsText(_ bundleIDs: Set<String>) -> String {
    bundleIDs.isEmpty ? "None" : bundleIDs.sorted().joined(separator: "\n")
}

/// "Profiles" row text — shows the profile display name next to the bundle id.
func profilesText(_ profiles: [String: AppProfile]) -> String {
    guard !profiles.isEmpty else { return "None" }
    return profiles.sorted { $0.key < $1.key }
        .map { id, profile in profile.name.map { "\(id) (\($0))" } ?? id }
        .joined(separator: "\n")
}

/// "Kill Switch" row text — shows at which point the safety tap is installed. A safety device
/// silently missing is the most dangerous failure mode, so it must be visible without reading
/// logs. `Session (fallback)` means HID creation was refused and its priority may be lower. Not
/// installed is split into waiting for permission and an actual failure — the same derivation
/// pattern as `eventTapStatusText`.
func killSwitchStatusText(installation: KillSwitchTap.Installation, isTrusted: Bool) -> String {
    switch installation {
    case .hid: "Active (HID)"
    case .session: "Active (Session fallback)"
    case .failed: "Failed (tap inactive)"
    case .notInstalled: isTrusted ? "Unavailable" : "Waiting for Permission"
    }
}

/// The tap status text shown in the Settings window — macOS wording stays in the app layer only.
private extension EventTapController.Status {
    var displayName: String {
        switch self {
        case .waitingForPermission: "Waiting for Permission"
        case .running: "Running"
        case .failed: "Failed"
        case .stopped: "Stopped"
        case .secureInput: "Secure Input"
        }
    }
}

#Preview {
    // Previews do not call bootstrap() — avoids the side effects of tap installation and polling.
    SettingsView(appState: AppState())
}
