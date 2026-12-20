import Foundation

/// What a speech-recognition error means, from its domain and code. The codes
/// are the ones Apple lists in the error table of `SFSpeechRecognitionTask.h`;
/// the public `SFSpeechErrorCode` (`SFErrors.h`) does not name them, so they
/// are matched by domain and code here, in one place.
enum RecognitionErrorKind: Hashable, Sendable {
    /// The task was cancelled (kLSRErrorDomain 301).
    case cancelled
    /// No speech was detected (kAFAssistantErrorDomain 1110).
    case noSpeech
    /// kAFAssistantErrorDomain 216: not in Apple's table. Logged, not shown.
    case unlisted216
    /// Any other error, including kAFAssistantErrorDomain 203 ("Failure
    /// occurred during speech recognition").
    case failed

    /// The domain of Apple's on-device recognizer errors.
    static let assistantDomain = "kAFAssistantErrorDomain"
    /// The domain of the recognition-task lifecycle errors.
    static let lsrDomain = "kLSRErrorDomain"
    /// "Request was canceled" (`SFSpeechRecognitionTask.h` table).
    static let cancelledCode = 301
    /// "No speech detected" (`SFSpeechRecognitionTask.h` table).
    static let noSpeechCode = 1110
    /// Reported on device, not in Apple's table.
    static let unlisted216Code = 216

    init(domain: String, code: Int) {
        switch (domain, code) {
        case (Self.lsrDomain, Self.cancelledCode): self = .cancelled
        case (Self.assistantDomain, Self.noSpeechCode): self = .noSpeech
        case (Self.assistantDomain, Self.unlisted216Code): self = .unlisted216
        default: self = .failed
        }
    }

    init(_ error: Error) {
        let nsError = error as NSError
        self.init(domain: nsError.domain, code: nsError.code)
    }

    /// Whether dictation shows this error to the user. A cancel or a silent
    /// recording is how dictation normally ends; 216 is logged instead.
    var isShownByDictation: Bool { self == .failed }
}
