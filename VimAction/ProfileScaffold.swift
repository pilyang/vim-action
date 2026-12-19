//
//  ProfileScaffold.swift
//  VimAction
//

/// Initial content of a new profile file — used when the menu's 'Create Profile' creates a missing file.
///
/// **It is all comments, so creating it changes no behavior**: `AppProfileParser` reads a
/// comment-only file as an empty profile (neither an error nor a warning). If even one active key
/// were in it, a single "open profile" click would change that app's behavior, so this is a contract.
///
/// It plays the same "real example document" role as the bundled `notion.id.yaml`, but differs in
/// giving a starting point under this app's correct file name. The text is in English, like the bundled config files.
nonisolated func profileScaffoldYAML(bundleID: String) -> String {
    """
    # VimAction profile for \(bundleID)
    #
    # Everything below is commented out, so this file changes nothing until you
    # edit it. Uncomment what you need, then use 'Reload Config' in the menu bar.
    #
    # All fields are optional:
    #   name             display name
    #   scroll           half_page_lines / full_page_lines (valid 1...200). When set, the value
    #                    wins over the AX-measured viewport; when absent, the app reads the
    #                    viewport and falls back to 15/30 where that read fails.
    #   motions          per-motion key sequence override, or disabled
    #   actions          open_line / paste / undo / redo: the action's own key, or disabled
    #                    (scroll takes disabled only — its keys come from the line_down/line_up motions)
    #   strategy         which execution path the app uses — auto (default: probe the app,
    #                    Accessibility editing where it proves trustworthy, key synthesis
    #                    otherwise) / accessibility / keyboard
    #   keyboard_family  key_mapping (default) / force_text — force_text bypasses element
    #                    detection and its safety filter; explicit last resort
    #                    (see docs/CONFIGURATION.md for both fields)
    #
    # Key token notation: [modifier-]key — modifiers are cmd/opt/ctrl/shift (any order),
    # keys are left/right/up/down/return/escape/tab/home/end/page_up/page_down. All lowercase.
    #
    # name: My App
    # scroll:
    #   half_page_lines: 12
    #   full_page_lines: 24
    # motions:
    #   document_start: [cmd-up]        # sequence override example
    #   line_first_non_blank: disabled  # skips every binding that uses this motion (^ and d^)
    # actions:
    #   open_line: [shift-return]       # for apps where Return sends instead of inserting a line

    """
}
