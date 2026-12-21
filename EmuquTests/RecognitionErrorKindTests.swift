@testable import Emuqu
import Foundation
import XCTest

/// `RecognitionErrorKind` matches Apple's table by domain AND code, so a code
/// from another domain is not mistaken for a benign one.
final class RecognitionErrorKindTests: XCTestCase {
    func testAssistant203IsAFailure() {
        XCTAssertEqual(RecognitionErrorKind(domain: "kAFAssistantErrorDomain", code: 203), .failed)
    }

    func testCancelledCodeFromAnotherDomainIsAFailure() {
        XCTAssertEqual(RecognitionErrorKind(domain: "OtherDomain", code: 301), .failed)
    }

    func testLSR301IsCancelled() {
        XCTAssertEqual(RecognitionErrorKind(domain: "kLSRErrorDomain", code: 301), .cancelled)
    }

    func testAssistant1110IsNoSpeech() {
        XCTAssertEqual(RecognitionErrorKind(domain: "kAFAssistantErrorDomain", code: 1110), .noSpeech)
    }

    func testAssistant216IsUnlistedAndNotShown() {
        let kind = RecognitionErrorKind(domain: "kAFAssistantErrorDomain", code: 216)
        XCTAssertEqual(kind, .unlisted216)
        XCTAssertFalse(kind.isShownByDictation)
    }

    func testOnlyFailuresAreShownByDictation() {
        XCTAssertTrue(RecognitionErrorKind.failed.isShownByDictation)
        XCTAssertFalse(RecognitionErrorKind.cancelled.isShownByDictation)
        XCTAssertFalse(RecognitionErrorKind.noSpeech.isShownByDictation)
    }

    /// Dictation surfaces a 203 (it was filtered as "no speech" by code alone).
    @MainActor
    func testDictationSurfacesAssistant203() {
        let manager = SpeechInputManager(audioSession: .shared, deactivateIfIdle: { $0(nil) })
        let error = NSError(domain: "kAFAssistantErrorDomain", code: 203, userInfo: [NSLocalizedDescriptionKey: "Failure"])
        manager.handleRecognition(text: nil, isFinal: false, error: error)
        XCTAssertEqual(manager.lastError, "Failure")
    }

    @MainActor
    func testDictationKeepsCancelQuiet() {
        let manager = SpeechInputManager(audioSession: .shared, deactivateIfIdle: { $0(nil) })
        let error = NSError(domain: "kLSRErrorDomain", code: 301)
        manager.handleRecognition(text: "hello", isFinal: false, error: error)
        XCTAssertNil(manager.lastError)
        XCTAssertEqual(manager.transcript, "hello")
    }

    func testVoiceRestartsOnlyTypedRestartableErrors() {
        XCTAssertTrue(VoiceTurnPolicy.shouldRestartRecognition(errorDomain: "kAFAssistantErrorDomain", errorCode: 1110, state: .listening))
        XCTAssertFalse(VoiceTurnPolicy.shouldRestartRecognition(errorDomain: "OtherDomain", errorCode: 1110, state: .listening))
    }
}
