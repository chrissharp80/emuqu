import Foundation

/// How long a finished recording waits for the recognizer's final result,
/// shared by dictation and voice chat.
enum SpeechFinalResultPolicy {
    /// The longest a stop waits for the final result after `endAudio()`. The
    /// on-device recognizer usually delivers it within a few hundred
    /// milliseconds. Unsourced: no Apple document states a delivery time, so
    /// this is a safety net beside the real signal, not a tuned value.
    static let finalResultTimeout: TimeInterval = 1.5
}

/// Hands one recognition result from the recognizer's callback to the voice
/// turn waiting for it, whichever comes first. A wait the result does not
/// reach within its bound returns nil; a result delivered after that is
/// dropped.
@MainActor
final class RecognitionResultLatch {
    private var delivered: String?
    private var waiter: CheckedContinuation<String?, Never>?
    private var isSettled = false

    /// The result. Only the first delivery counts.
    func deliver(_ text: String) {
        guard !isSettled else { return }
        isSettled = true
        guard let waiter else {
            delivered = text
            return
        }
        self.waiter = nil
        waiter.resume(returning: text)
    }

    /// The delivered result, or nil once `bound` seconds pass without one.
    func wait(bound: TimeInterval) async -> String? {
        if isSettled { return delivered }
        return await withCheckedContinuation { continuation in
            waiter = continuation
            Task { @MainActor [self] in
                await sleepQuietly(UInt64(bound * 1_000_000_000), context: "RecognitionResultLatch")
                expire()
            }
        }
    }

    private func expire() {
        guard let waiter else { return }
        self.waiter = nil
        isSettled = true
        waiter.resume(returning: nil)
    }
}
