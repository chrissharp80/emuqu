import AVFoundation
@testable import Emuqu
import Foundation
import XCTest

/// Voice chat and dictation hand the audio session back once, through
/// `AudioSessionDeactivation`, and a failure is classified and logged rather
/// than retried.
final class AudioSessionDeactivationTests: XCTestCase {
    func testNoErrorIsDeactivated() {
        XCTAssertEqual(AudioSessionDeactivation.outcome(of: nil), .deactivated)
    }

    func testIsBusyIsDeactivatedWithRunningIO() {
        let busy = NSError(domain: NSOSStatusErrorDomain, code: AVAudioSession.ErrorCode.isBusy.rawValue)
        XCTAssertTrue(AudioSessionDeactivation.isDeactivatedWithRunningIO(busy))
        XCTAssertEqual(AudioSessionDeactivation.outcome(of: busy), .deactivatedWithRunningIO)
    }

    /// The raw value Apple documents for `isBusy` ('!act').
    func testIsBusyIsTheDocumentedCode() {
        XCTAssertEqual(AVAudioSession.ErrorCode.isBusy.rawValue, 560_030_580)
    }

    func testOtherErrorIsAFailureWithItsCode() {
        let error = NSError(domain: NSOSStatusErrorDomain, code: 42, userInfo: [NSLocalizedDescriptionKey: "stuck"])
        XCTAssertEqual(AudioSessionDeactivation.outcome(of: error), .failed(code: 42, description: "stuck"))
    }

    func testBusyCodeFromAnotherDomainIsAFailure() {
        let error = NSError(domain: "Other", code: AVAudioSession.ErrorCode.isBusy.rawValue)
        XCTAssertFalse(AudioSessionDeactivation.isDeactivatedWithRunningIO(error))
    }

    /// A failing deactivation is asked for once: no retry.
    func testFailingDeactivationIsAskedOnce() {
        var calls = 0
        AudioSessionDeactivation.deactivate(owner: "Test") { completion in
            calls += 1
            completion(NSError(domain: NSOSStatusErrorDomain, code: 42))
        }
        XCTAssertEqual(calls, 1)
    }
}
