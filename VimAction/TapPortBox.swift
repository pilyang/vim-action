//
//  TapPortBox.swift
//  VimAction
//

import CoreGraphics
import os

/// A locked box for handing a `CFMachPort` (event tap port) reference between threads.
///
/// The lock guards only the **atomic swap of the port reference** — `CGEvent.tapEnable`/`tapIsEnabled`
/// are thread-safe C APIs, and a late call after `CFMachPortInvalidate` is a harmless no-op
/// (the same premise as the strong capture in `EventTapController.startWatchdog`).
///
/// It is used in two places: the kill tap's own port (installed by main, read by the kill thread's
/// callback) and the main tap's port (installed by main, read by the kill thread on firing to disable
/// it at once). Both are owned by main isolation but read from a dedicated thread, so isolation
/// cannot hand them over safely and a lock is needed.
///
/// `CFMachPort` is not `Sendable`, so `withLock` (which requires a `Sendable` return value) cannot be
/// used; `withLockUnchecked` is used instead — its safety rests on the "thread-safe C API" premise above.
nonisolated final class TapPortBox: @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock()
    private var port: CFMachPort?

    func get() -> CFMachPort? {
        lock.withLockUnchecked { port }
    }

    func set(_ newPort: CFMachPort?) {
        lock.withLockUnchecked { port = newPort }
    }
}
