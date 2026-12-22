// Stopping a workout in a test and waiting for the heart-rate recovery
// write-back it leaves running.

@testable import Emuqu
import MachO
import XCTest

extension WorkoutRecorder {
    /// `stop()`, then the heart-rate recovery write-back it leaves running.
    /// The capture started at Stop is written to the saved workout (or kept
    /// with an unsaved one) after `stop()` returns, and its archive write
    /// (the reading and its iCloud re-upload request) can land while a test
    /// removes its archive folder, which then fails to delete. The
    /// write-back's last step puts the readings on the summary
    /// (`finishedSession`), so a test waits for that before it ends.
    func stopAndWaitForHRR(requestedStop: Date? = nil) async {
        await stop(requestedStop: requestedStop)
        await waitForHRRWriteBack()
    }

    /// Waits until the summary holds the HRR readings, for at most
    /// `TestTiming.s(10)` seconds.
    func waitForHRRWriteBack() async {
        let deadline = Date().addingTimeInterval(TestTiming.s(10))
        while lifecycle.finishedSession?.workoutMetadata?.hrrSamples == nil, Date() < deadline {
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
    }
}
