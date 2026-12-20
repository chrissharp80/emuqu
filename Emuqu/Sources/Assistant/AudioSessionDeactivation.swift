import AVFoundation
import Foundation

/// Hands the shared audio session back after voice chat or dictation, and logs
/// what the deactivation did. A failure is logged and not retried: the next
/// `setActive(true)` reports a session that is really stuck.
enum AudioSessionDeactivation {
    /// What one deactivation did.
    enum Outcome: Equatable, Sendable {
        /// The session was deactivated, or stayed up for another claimant.
        case deactivated
        /// `AVAudioSession.ErrorCode.isBusy`: I/O was still running. The
        /// session is deactivated anyway and NO is returned
        /// (`AVAudioSession.h`, `setActive:withOptions:error:`).
        case deactivatedWithRunningIO
        /// Any other failure, with its code and description.
        case failed(code: Int, description: String)
    }

    /// Asks `deactivateIfIdle` (`BackgroundAudioManager.deactivateIfIdle`)
    /// to deactivate the session once, and logs the outcome under `owner`.
    nonisolated static func deactivate(
        owner: String,
        using deactivateIfIdle: (@escaping @Sendable (Error?) -> Void) -> Void
    ) {
        deactivateIfIdle { error in log(outcome(of: error), owner: owner) }
    }

    /// The outcome a deactivation's error stands for.
    nonisolated static func outcome(of error: Error?) -> Outcome {
        guard let error else { return .deactivated }
        let nsError = error as NSError
        if isDeactivatedWithRunningIO(nsError) { return .deactivatedWithRunningIO }
        return .failed(code: nsError.code, description: nsError.localizedDescription)
    }

    /// Whether `error` is `AVAudioSession.ErrorCode.isBusy`, which a
    /// deactivation returns when I/O was still running.
    nonisolated static func isDeactivatedWithRunningIO(_ error: NSError) -> Bool {
        error.domain == NSOSStatusErrorDomain && error.code == AVAudioSession.ErrorCode.isBusy.rawValue
    }

    nonisolated private static func log(_ outcome: Outcome, owner: String) {
        switch outcome {
        case .deactivated:
            return
        case .deactivatedWithRunningIO:
            debugLog("[\(owner)] AVAudioSession deactivated with I/O still running (isBusy)", level: .warning)
        case .failed(let code, let description):
            debugLog("[\(owner)] AVAudioSession deactivate failed: \(codeName(code)) \(description)", level: .error)
        }
    }

    /// The `AVAudioSession.ErrorCode` a raw code names, for the log.
    nonisolated private static func codeName(_ code: Int) -> String {
        AVAudioSession.ErrorCode(rawValue: code).map { "AVAudioSession.ErrorCode.\($0) (\(code))" } ?? "code \(code)"
    }
}
