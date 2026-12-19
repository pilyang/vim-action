/// An abstract action produced by the engine. It expresses only "what to do";
/// "how to execute it" (an AX call or key synthesis) is the strategy adapter's job.
public enum VimAction: Hashable, Sendable {
    case move(Motion)
    case edit(Operator, TextRange)
    /// Starts a Visual selection session — always a new session: any leftover session state is
    /// discarded and the anchor resets to the current caret. If `linewise` (entered with V), the whole
    /// current line is selected immediately. The anchor and the actual range are adapter state.
    case beginSelection(linewise: Bool)
    /// v↔V switch while a session is active — keeps the anchor and only swaps and re-applies the wise.
    /// With no active session, it is treated as a new session like `beginSelection` (defensive rule).
    case switchSelectionWise(linewise: Bool)
    /// A motion in Visual — extends the selection rather than moving. The count is repeated output,
    /// same as `.move`. Line rounding in a linewise session is an execution rule of the adapter, which knows the wise.
    case extendSelection(Motion)
    /// Leaves Visual — clears (collapses) the on-screen selection.
    case clearSelection
    /// Opens a new line — `o` (below) / `O` (above). The engine transitions to Insert on completion
    /// (the same transition + output pattern as change). A leading count is ignored — Vim's `3o`
    /// "repeat the typed text" cannot be expressed without remembering the Insert session (same principle as 3i).
    case openLine(above: Bool)
    /// Paste — `p` (after) / `P` (before). The count is one edit unit, not repeated output
    /// (`3p` = three copies at once, the `3x` rule). Deciding charwise/linewise for the clipboard
    /// content is the job of the adapter, which knows the clipboard — v1 uses the system clipboard, no registers.
    case paste(before: Bool, count: Int)
    /// Undo — `u`. Delegated to the app's native undo. The count is repeated output,
    /// same as `.move` (`3u` = undo ×3 — a discrete repeated action).
    case undo
    /// Redo — `Ctrl-r`. The mirror of `undo`, delegated to the app's native redo.
    /// The count is repeated output, same as `undo`.
    case redo
    /// Viewport scroll — `Ctrl-d`/`Ctrl-u` (half), `Ctrl-f`/`Ctrl-b` (full).
    /// The means of execution (key synthesis vs AX) and whether the cursor moves along are the adapter's job.
    /// The count is repeated output, same as `.move` (a discrete repeated action — Vim's
    /// "count = set the scroll line count" cannot be expressed, so it is accepted as repetition).
    case scroll(ScrollExtent, forward: Bool)

    /// Scroll unit — the direction is carried by the `forward` parameter, not by the case
    /// (the Bool direction convention of `openLine(above:)`/`paste(before:)`).
    public enum ScrollExtent: Hashable, Sendable {
        case halfPage
        case fullPage
    }

    /// The kind of edit operator. The range it applies to is carried alongside by `TextRange`.
    public enum Operator: Hashable, Sendable {
        case delete
        /// Deletes the range and starts input — the engine transitions to Insert on completion.
        case change
        case yank
    }

    /// The range an operator applies to.
    public enum TextRange: Hashable, Sendable {
        /// From the cursor to the point reached by applying the motion count times — one edit unit (`d3w`
        /// is not move repeated 3 times but a range that deletes 3 words at once).
        case motion(Motion, count: Int)
        /// The text object under the cursor — `diw`/`daw`.
        case textObject(TextObject)
        /// count lines starting at the current line — `dd`, `2dd`.
        case line(count: Int)
        /// A linewise motion range — `dj` (current + next line), `dG` (from current to the last line).
        /// Interpreting how many lines in total is the adapter's job. Absolute motions (G/gg) only ever
        /// come with count 1 — with a count attached, the engine treats it as invalid.
        case linewiseMotion(Motion, count: Int)
        /// The current selection — Visual's `y d x c`. The actual range comes from the selection
        /// state the adapter maintains.
        case selection
    }

    /// A text object. The actual meaning of its boundaries (what a word is, how much surrounding whitespace,
    /// inside/including quotes, nested brackets) is decided by the adapter; the engine emits only the kind and scope.
    public enum TextObject: Hashable, Sendable {
        case word(Scope)
        /// Quote objects — `ci"`/`da'`/``yi` ``.
        case quote(Quote, Scope)
        /// Bracket pair objects — `ci(`/`da[`/`yiB`. Completing with either the opening or closing key gives the same kind.
        case pair(Pair, Scope)

        public enum Quote: Hashable, Sendable {
            case double
            case single
            case backtick
        }

        public enum Pair: Hashable, Sendable {
            case paren
            case bracket
            case brace
            case angle
        }

        /// `i` (inner: the object body only) / `a` (around: including surrounding whitespace).
        public enum Scope: Hashable, Sendable {
            case inner
            case around
        }
    }
}

/// The kind of cursor movement. The actual meaning of word and line boundaries (where a word ends, etc.)
/// is decided by the adapter; the engine emits only abstract cases.
public enum Motion: Hashable, Sendable, CaseIterable {
    case charLeft
    case charRight
    case lineUp
    case lineDown
    case wordForward
    case wordBackward
    case wordEndForward
    case lineStart
    case lineFirstNonBlank
    case lineEnd
    case documentStart
    case documentEnd
    /// `a` only. In Vim, `l` (charRight) stops on the last character of the line, but append has to
    /// go past the last character, so it is a separate case the adapter can tell apart.
    case charRightForAppend
    /// `A` only. `$` (lineEnd) lands on the last character, `A` after it — same reason as above.
    case lineEndForAppend
}
