//
//  ActionExecutor.swift
//  VimAction
//

import CoreGraphics

/// A private marker stamped on synthetic events. It is the only contract shared by the poster
/// (`ActionExecutor`) and the reader (the event tap).
///
/// **Drop the marker and the tap reinterprets its own output in an infinite loop** — the most
/// common cause of pathological loops in event-tap tools. So every post goes through
/// `ActionExecutor`, and marking happens only there (a bypass would make the invariant unauditable).
///
/// Type-level `nonisolated` — cuts this file's default isolation (`SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`)
/// not only for the functions but also for `magic`. The tap callback that reads the marker does not
/// assume main isolation, so the marker must be stampable and readable from any thread.
nonisolated enum SyntheticEventMarker {
    /// Magic value carried in `.eventSourceUserData` — ASCII "VIMA". It only has to differ from
    /// the hardware-event default of 0, so the meaning is just for readability.
    static let magic: Int64 = 0x56_49_4D_41

    static func mark(_ event: CGEvent) {
        event.setIntegerValueField(.eventSourceUserData, value: magic)
    }

    static func isMarked(_ event: CGEvent) -> Bool {
        event.getIntegerValueField(.eventSourceUserData) == magic
    }
}

/// The single channel for posting every synthetic event, and the only place that stamps the marker
/// before posting.
///
/// There is one channel **per primitive** — AX attribute writes are owned by `AXWriter` under the
/// same rule (it has no marker concept: AX writes never come back through the tap).
///
/// At M1 there are no callers — mapping `VimAction` → CGEvent sequences belongs to the Keyboard
/// adapter milestone; this only provides the posting primitive that will be its exit.
///
/// Isolation is type-level `nonisolated` + `Sendable` — posting happens on a serial queue outside
/// the tap callback (the lightweight-callback invariant), so this value crosses to the queue.
/// Declaring `Sendable` makes a non-`Sendable` stored property a compile error the moment it is added.
///
/// `CGEvent` is not `Sendable`. So the contract is **create the events in the same context as the
/// `post` caller (the serial queue)** — when the adapter builds the sequence on the queue, no
/// non-`Sendable` value crosses isolation in the first place.
nonisolated struct ActionExecutor: Sendable {
    /// Injected post function — production uses `.cgSessionEventTap` (the same tap the main tap
    /// is attached to, so synthetic events come back to the tap = why the marker is needed). Tests
    /// replace it to verify only the marker invariant without injecting real keystrokes into the machine.
    private let postEvent: @Sendable (CGEvent) -> Void

    init(postEvent: @escaping @Sendable (CGEvent) -> Void = { $0.post(tap: .cgSessionEventTap) }) {
        self.postEvent = postEvent
    }

    /// Posts the sequence in order. Each event is marked right before it is posted — no unmarked
    /// synthetic event ever exists.
    func post(_ events: [CGEvent]) {
        for event in events {
            SyntheticEventMarker.mark(event)
            postEvent(event)
        }
    }
}
