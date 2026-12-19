//
//  VimActionApp.swift
//  VimAction
//
//  Created by 양재필 on 7/12/26.
//

import AppKit
import SwiftUI
import VimActionConfig

@main
struct VimActionApp: App {
    @State private var appState: AppState

    /// The MenuBarExtra label's `.onAppear` depends on render timing and the Settings scene is
    /// created only when opened, so `App.init` is the deterministic hook for app-start bootstrap.
    init() {
        let state = AppState()
        state.bootstrap()
        _appState = State(initialValue: state)
    }

    var body: some Scene {
        MenuBarExtra {
            @Bindable var eventTap = appState.eventTap
            // Not-granted goes **at the very top** — without the permission, even the master toggle below is meaningless.
            // `isTrusted` is @Observable, so this block disappears the moment the grant lands (1-second polling).
            if !appState.permissionMonitor.isTrusted {
                Text("⚠ Accessibility permission required")
                Button("Grant Permission…") { appState.permissionMonitor.requestWithPrompt() }
                // The prompt appears only once per TCC state — so a second click is not a silent
                // no-op, a path that always opens sits next to it (the same pair as Permissions in the Settings window).
                Button("Open System Settings") { appState.permissionMonitor.openSystemSettings() }
                Divider()
            }
            Toggle("Enable Vim Keybindings", isOn: $eventTap.isInterceptionEnabled)
            Divider()
            // Config status is always shown — load errors at startup show up here too (the contract that
            // a log is not enough for `ConfigError`: a wholly invalid config.yaml = every off app turned on).
            // Load errors at startup do not pop up — a modal just for launching the app is intrusive,
            // and the persistent status line is sure to be seen the next time the menu opens.
            Text(
                configStatusText(
                    profileCount: appState.configStore.resolvedProfiles.count,
                    errors: appState.configStore.errors))
            Button("Reload Config") {
                guard !appState.reloadConfig() else { return }
                // Only failures get an alert — the menu closes right after the click, so the alert does
                // the job of "making it visible where you clicked" (20260802_config-files-user-owned-yaml).
                // As an LSUIElement app, without activate the alert sinks behind other windows. activate
                // overwrites the frontmost cache with this app itself, but the convenience features below
                // target `FrontmostAppGate`'s non-self cache, so the target app stays the same.
                NSApp.activate(ignoringOtherApps: true)
                let alert = NSAlert()
                alert.alertStyle = .warning
                alert.messageText = "Config reload failed"
                alert.informativeText = appState.configStore.errors
                    .map { "\(($0.file as NSString).lastPathComponent): \($0.message)" }
                    .joined(separator: "\n\n")
                    + "\n\nThe previous valid configuration is still in effect."
                alert.runModal()
            }
            Button("Open config.yaml") { appState.openConfigFile() }
            Divider()
            // Frontmost-app convenience features — every config entry point is a bundle id, and these remove
            // the friction of looking one up. They live in the menu bar because the target is "the app I was
            // just using", and the round trip to the Settings window is itself the friction this removes.
            // The scaffold only creates missing files, so it does not conflict with the no-reserialization rule.
            // The target is the non-self cache, so it holds even though opening the menu makes this app frontmost.
            if let bundleID = appState.frontmostTargetBundleID {
                Text("Frontmost: \(bundleID)")
                // That app's execution strategy verdict — since auto became the default, the minimal
                // diagnostic for "what is this app running on right now?". The verdict cache and the gate are
                // @Observable, so verdict transitions and app switches update this line even while the menu is open.
                Text(appState.strategyStatusLine(for: bundleID))
                // The main flow in real use — without it, "turn Vim off in this app" is a 7-step round
                // trip through an editor. The state still has one source, config.yaml (the checkmark is
                // derived from the loaded snapshot), and a click edits only that line of that file.
                //
                // **The off side is the checked one** — the default is on and what the user does is pick
                // apps to turn off, so the checkmark has to mean "an app I have touched" to read well when
                // scanning the list. `apps:` in config.yaml points the same way (listed app = exception).
                Toggle(
                    "Disable for This App",
                    isOn: Binding(
                        get: { appState.configStore.disabledBundleIDs.contains(bundleID) },
                        set: { appState.setAppEnabled(bundleID, enabled: !$0) })
                )
                // In an error state the store refuses writes — show that before the click.
                .disabled(!appState.configStore.errors.isEmpty)
                Button("Copy Bundle ID") { Clipboard.write(bundleID) }
                // Ask for the file's existence every time so the title matches the facts — one fileExists
                // per menu body evaluation, and that evaluation runs only on observation invalidation such as app switches.
                Button(appState.hasProfile(for: bundleID) ? "Open Profile" : "Create Profile") {
                    appState.openProfile(for: bundleID)
                }
            } else {
                Text("Frontmost: unknown")
            }
            Divider()
            SettingsLink {
                Text("Preferences…")
            }
            CheckForUpdatesView(updater: appState.updater)
            Divider()
            Button("Quit VimAction") {
                NSApp.terminate(nil)
            }
        } label: {
            MenuBarLabel(appState: appState)
        }

        Settings {
            SettingsView(appState: appState)
        }
    }
}

/// Menu bar label — icon rendering + **the only call site for opening onboarding at launch**.
///
/// `openSettings` is a SwiftUI environment action, so it works only inside a view that is actually
/// rendered (it cannot be called from `App` or `AppState`). The `MenuBarExtra` **menu content** is not
/// even created until the user opens the menu, so its hooks do not fire, but **the label is rendered at
/// launch because it has to draw the glyph** — which makes this the only usable view context.
///
/// (`NSApp.sendAction(Selector(("showSettingsWindow:")))`, used up to macOS 13, is a no-op from macOS 14
/// and is no alternative.) If this label path breaks, fall back to the pattern of a hidden 1×1 `Window`
/// scene declared **before** `Settings`, used as the host for calling `openSettings`.
private struct MenuBarLabel: View {
    let appState: AppState

    @Environment(\.openSettings) private var openSettings

    var body: some View {
        // Visually only the icon; VoiceOver gets a stable app name + the current state.
        // Every glyph renders through the NSImage path (menuBarImage) — Visual-line's custom
        // "Vl" glyph and the SF Symbols share one symbol configuration, so their sizes match.
        Label {
            Text(appState.menuBarAccessibilityLabel)
        } icon: {
            Image(nsImage: appState.menuBarImage)
        }
        .labelStyle(.iconOnly)
        .task {
            guard appState.needsOnboardingPresentation else { return }
            // It must be the **next tick** after the view joins the tree. Called in the same tick,
            // no scene is connected yet and it is a silent no-op.
            await Task.yield()
            // The flag is not cleared here — `SettingsView` reads it to pick the tab to open, and it
            // is cleared only after the window actually appears (`onAppear`). If opening fails silently,
            // the flag stays and the next launch tries again (right, since it never succeeded).
            openSettings()
        }
    }
}
