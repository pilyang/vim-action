//
//  AXWriterTests.swift
//  VimActionTests
//

import ApplicationServices
import Foundation
import Testing

@testable import VimAction

/// One set of arguments received by the write seam. `AXUIElement` and `CFTypeRef` are not `Sendable`,
/// so they are gathered as a value type and observed through `nonisolated(unsafe)` (the tests are single-threaded synchronous calls).
private struct WriteCall {
    let element: AXUIElement
    let attribute: String
    let value: CFTypeRef
}

/// A fake that observes the write seam without real AX — the same shape as `recordingReader` in
/// `ViewportReaderTests`. **Here, replacing the seam is also a safeguard**: with the real implementation
/// attached, the tests would write a selection range into the developer's actual document.
private func recordingWriter(
    returning error: AXError = .success,
    onWrite: @escaping @Sendable (WriteCall) -> Void
) -> AXWriter {
    AXWriter { element, attribute, value in
        onWrite(WriteCall(element: element, attribute: attribute, value: value))
        return error
    }
}

/// Test element. `AXUIElementCreateApplication` is **a purely local construction, not messaging**, so
/// it is created without TCC, and the messaging that follows is intercepted by the seam, so it never
/// reaches the real AX tree (in the same spirit as the `ExecutionWiringTests` convention of a nonexistent pid).
private func testElement(pid: pid_t = 99_999) -> AXUIElement {
    AXUIElementCreateApplication(pid)
}

/// Extracts the `CFRange` back out of an `AXValue` — checks both the **type and content** of the value the convenience method built.
/// Without the type check, the assertion would pass even if a different `AXValue` (`.cgPoint` etc.) were built.
private func cfRange(from value: CFTypeRef) -> CFRange? {
    guard CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
    let axValue = value as! AXValue
    guard AXValueGetType(axValue) == .cfRange else { return nil }
    var range = CFRange()
    guard AXValueGetValue(axValue, .cfRange, &range) else { return nil }
    return range
}

/// The contract of the AX attribute write channel — **it passes arguments through untouched and returns the `AXError` untouched**.
/// This pins down that classification and swallowing do not happen inside the channel, which is the premise
/// of the pure classification function on the adapter side.
struct AXWriterTests {
    @Test("Constructing alone does not write")
    func constructionDoesNotWrite() {
        nonisolated(unsafe) var writes = 0
        let writer = recordingWriter { _ in writes += 1 }

        withExtendedLifetime(writer) {}

        #expect(writes == 0)
    }

    /// The receiving element being **the same handle** is the core of the contract — reads and writes must
    /// use the same element so that the window for writing a range into the wrong element, if focus moved in between, is closed.
    @Test("Passes the element, attribute name and value through untouched")
    func writePassesArgumentsThrough() {
        nonisolated(unsafe) var calls: [WriteCall] = []
        let writer = recordingWriter { calls.append($0) }
        let element = testElement()
        let value = 42 as CFNumber

        _ = writer.write(element, kAXValueAttribute, value)

        #expect(calls.count == 1)
        #expect(calls.first.map { CFEqual($0.element, element) } == true)
        #expect(calls.first?.attribute == kAXValueAttribute)
        #expect(calls.first.map { CFEqual($0.value, value) } == true)
    }

    @Test("The convenience method writes an AXValue of type cfRange to AXSelectedTextRange")
    func selectedTextRangeConvenienceWritesCFRange() {
        nonisolated(unsafe) var calls: [WriteCall] = []
        let writer = recordingWriter { calls.append($0) }
        let element = testElement()

        _ = writer.writeSelectedTextRange(element, NSRange(location: 17, length: 5))

        #expect(calls.count == 1)
        #expect(calls.first.map { CFEqual($0.element, element) } == true)
        #expect(calls.first?.attribute == kAXSelectedTextRangeAttribute)
        let range = calls.first.flatMap { cfRange(from: $0.value) }
        #expect(range?.location == 17)
        #expect(range?.length == 5)
    }

    /// A length of 0 is not a selection but a **caret** — every motion of the AX adapter takes this form, so the
    /// contract is that an empty range is not filtered out in the channel.
    @Test("A zero-length range (caret) goes out as is")
    func caretRangeIsWrittenAsIs() {
        nonisolated(unsafe) var calls: [WriteCall] = []
        let writer = recordingWriter { calls.append($0) }

        _ = writer.writeSelectedTextRange(testElement(), NSRange(location: 0, length: 0))

        #expect(calls.count == 1)
        let range = calls.first.flatMap { cfRange(from: $0.value) }
        #expect(range?.location == 0)
        #expect(range?.length == 0)
    }

    /// **Classification is not this type's responsibility.** A sweep pins down that no code is folded or swallowed
    /// in the channel — meaning the codes the whitelist classification (unsupported skip / contention skip / real report / observation only)
    /// must sort all arrive intact at the adapter.
    @Test("An injected AXError is returned untouched")
    func injectedErrorIsReturnedVerbatim() {
        let codes: [AXError] = [
            .success, .failure, .illegalArgument, .invalidUIElement, .cannotComplete,
            .attributeUnsupported, .actionUnsupported, .notImplemented, .apiDisabled,
        ]

        for code in codes {
            let writer = AXWriter { _, _, _ in code }
            #expect(writer.write(testElement(), kAXValueAttribute, 0 as CFNumber) == code)
            #expect(
                writer.writeSelectedTextRange(testElement(), NSRange(location: 0, length: 1))
                    == code,
                "The convenience method does not fold the code either")
        }
    }

    /// Writes happen only on the posting serial queue — the same contract as the two read seams, and for the same reason
    /// there must be no hop (a hop would break the premise that "read, compute and write run synchronously on the same queue",
    /// and the stale-read problem of the keyboard path would appear on the AX path too).
    @Test("Writes run synchronously on the calling queue — no hop")
    func writeRunsSynchronouslyOnTheCallingQueue() {
        let key = DispatchSpecificKey<String>()
        let queue = DispatchQueue(label: "dev.pilyang.VimActionTests.axWritePosting")
        queue.setSpecific(key: key, value: "posting")

        nonisolated(unsafe) var observedQueue: String?
        nonisolated(unsafe) var observedMainThread = true
        let writer = AXWriter { _, _, _ in
            observedQueue = DispatchQueue.getSpecific(key: key)
            observedMainThread = Thread.isMainThread
            return .success
        }

        let finished = DispatchSemaphore(value: 0)
        queue.async {
            _ = writer.writeSelectedTextRange(testElement(), NSRange(location: 3, length: 0))
            finished.signal()
        }
        #expect(finished.wait(timeout: .now() + 5) == .success)

        #expect(observedQueue == "posting", "The write left the calling queue")
        #expect(observedMainThread == false, "AX never enters the main thread")
    }
}
