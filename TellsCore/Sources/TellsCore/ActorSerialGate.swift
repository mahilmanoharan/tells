import Foundation

/// A FIFO reentrancy gate for Swift actors. Prevents interleaved `await` calls from
/// running concurrently on actor state, using direct lock hand-off on release.
struct ActorSerialGate {
    private var isLocked = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    /// Attempts synchronous acquisition without suspending. Returns `true` if acquired.
    mutating func tryAcquire() -> Bool {
        if !isLocked {
            isLocked = true
            return true
        }
        return false
    }

    mutating func enqueue(_ continuation: CheckedContinuation<Void, Never>) {
        waiters.append(continuation)
    }

    /// Hands the lock directly to the next waiting continuation, or unlocks if none remain.
    mutating func release() {
        if !waiters.isEmpty {
            waiters.removeFirst().resume()
        } else {
            isLocked = false
        }
    }
}
