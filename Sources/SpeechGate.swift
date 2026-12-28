import Foundation

/// Holds one recording's words back until the speech model can take them.
///
/// A recording used to start listening only once the model was loaded. On most
/// days that is a second. But macOS clears away the prepared copy of the model
/// when the disk runs nearly full, and preparing it again takes a minute or
/// more, during which nothing was recorded at all: 7 of 97 recordings on one
/// Mac had lost between 87 and 184 seconds of their beginning that way (found
/// 2026-12-28). Now the sound is kept from the first second. The streams cut it
/// into utterances as they always do, and the utterances wait here, in the
/// order they were spoken.
final class SpeechGate: @unchecked Sendable {
    private enum State { case closed, open, abandoned }

    private let lock = NSLock()
    private var state = State.closed
    private var behind = true
    private var waiting: [CheckedContinuation<Bool, Never>] = []

    var isOpen: Bool { lock.withLock { state == .open } }
    var isAbandoned: Bool { lock.withLock { state == .abandoned } }
    /// Until the words that had to wait are written down. A preview of what is
    /// being said this second would only hold them up.
    var isBehind: Bool { lock.withLock { behind } }

    /// Waits for the model. True once it can take the words, false when nobody
    /// is waiting for them any more.
    func pass() async -> Bool {
        await withCheckedContinuation { continuation in
            let answer: Bool? = lock.withLock {
                switch state {
                case .open: return true
                case .abandoned: return false
                case .closed:
                    waiting.append(continuation)
                    return nil
                }
            }
            if let answer { continuation.resume(returning: answer) }
        }
    }

    /// The model is ready: everything that waited goes through.
    func open() { settle(.open) }

    /// Whatever had to wait has been written down.
    func caughtUp() { lock.withLock { behind = false } }

    /// Nobody needs the words now, or somebody else will write them down.
    /// What waits, and whatever comes after, goes no further, also when the
    /// gate had been opened.
    func abandon() { settle(.abandoned) }

    private func settle(_ next: State) {
        let released: [CheckedContinuation<Bool, Never>] = lock.withLock {
            guard state != .abandoned else { return [] }
            state = next
            defer { waiting = [] }
            return waiting
        }
        released.forEach { $0.resume(returning: next == .open) }
    }
}
