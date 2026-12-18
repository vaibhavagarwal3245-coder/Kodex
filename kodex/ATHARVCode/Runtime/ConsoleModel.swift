import Foundation
import SwiftUI

/// Output panel model. `append` is thread-safe and may be called from any thread;
/// UI updates are coalesced (about 25 per second) so heavy output cannot freeze SwiftUI.
final class ConsoleModel: ObservableObject {
    @Published private(set) var text: String
    @Published private(set) var revision: Int = 0

    private let lock = NSLock()
    private var pending = ""
    private var flushScheduled = false
    private var capture = ""
    private let maxCharacters = 200_000
    private let maxCaptureCharacters = 2_000_000

    init(initial: String = "Kodex • Workspace ready\n") {
        text = initial
    }

    /// Thread-safe.
    func append(_ chunk: String) {
        guard !chunk.isEmpty else { return }
        lock.lock()
        pending += chunk
        if capture.count < maxCaptureCharacters { capture += chunk }
        let needsSchedule = !flushScheduled
        flushScheduled = true
        lock.unlock()
        if needsSchedule {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) { [weak self] in
                self?.flush()
            }
        }
    }

    /// Main thread only.
    func flush() {
        lock.lock()
        let chunk = pending
        pending = ""
        flushScheduled = false
        lock.unlock()
        guard !chunk.isEmpty else { return }
        var combined = text + chunk
        if combined.count > maxCharacters {
            combined = "… (earlier output trimmed)\n" + String(combined.suffix(maxCharacters))
        }
        text = combined
        revision += 1
    }

    /// Main thread only.
    func clear(message: String) {
        lock.lock()
        pending = ""
        flushScheduled = false
        lock.unlock()
        text = message
        revision += 1
    }

    /// Non-consuming view of the captured output (used by the self-test to wait for a marker).
    func captureSnapshot() -> String {
        lock.lock()
        defer { lock.unlock() }
        return capture
    }

    /// Returns everything appended since the last call (used by the self-test).
    func takeCapture() -> String {
        lock.lock()
        defer { lock.unlock() }
        let value = capture
        capture = ""
        return value
    }
}

/// Decodes a byte stream into text without splitting multi-byte UTF-8 characters.
struct UTF8StreamDecoder {
    private var carry: [UInt8] = []

    mutating func decode(_ bytes: [UInt8]) -> String {
        carry.append(contentsOf: bytes)
        var cut = carry.count
        var index = carry.count - 1
        var steps = 0
        while index >= 0 && steps < 4 {
            let byte = carry[index]
            if byte & 0xC0 == 0x80 {          // continuation byte: keep walking back
                index -= 1
                steps += 1
                continue
            }
            let needed: Int = byte >= 0xF0 ? 4 : (byte >= 0xE0 ? 3 : (byte >= 0xC0 ? 2 : 1))
            if needed > carry.count - index { cut = index }
            break
        }
        let head = Array(carry[0..<cut])
        carry = Array(carry[cut...])
        return String(decoding: head, as: UTF8.self)
    }

    mutating func flush() -> String {
        let value = String(decoding: carry, as: UTF8.self)
        carry = []
        return value
    }
}
