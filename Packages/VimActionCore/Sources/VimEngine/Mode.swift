/// The engine's current mode. Visual's charwise/linewise distinction is a session property,
/// so it is split into mode cases — it is not carried on individual extend actions.
public enum Mode: Hashable, Sendable {
    case insert
    case normal
    case visualChar
    case visualLine
}
