import Foundation

/// Main-queue state for one explicitly selected question. A temporary page re-read
/// may pause hover feedback without losing an answer already in flight.
struct AnchoredQuestionState {
    private(set) var key: String?
    private(set) var isVerifying = false
    private var deferredReady = false

    mutating func activate(_ key: String) {
        self.key = key
        isVerifying = false
        deferredReady = false
    }

    func accepts(_ key: String) -> Bool { self.key == key }

    mutating func beginVerification() {
        guard key != nil else { return }
        isVerifying = true
    }

    /// True means the ready click can be played now; otherwise it waits for verification.
    mutating func answerReady(for key: String) -> Bool {
        guard accepts(key) else { return false }
        if isVerifying {
            deferredReady = true
            return false
        }
        return true
    }

    /// Called only after a fresh scan confirms the same question and ordered options.
    mutating func finishVerification(for key: String) -> Bool {
        guard accepts(key) else { return false }
        isVerifying = false
        let notify = deferredReady
        deferredReady = false
        return notify
    }

    mutating func invalidate() {
        key = nil
        isVerifying = false
        deferredReady = false
    }
}
