@testable import Emuqu
import XCTest

/// Tests for the fixed-time daily fallback push.
///
/// iOS freezes a repeating `UNCalendarNotificationTrigger`'s content at
/// schedule time and replays it unchanged every morning, so a recovery score
/// baked into it is correct for at most one day and stale on every fire after
/// that. That has happened. The rule — this payload carries no number
/// — was written in a comment and asserted nowhere.
final class MorningNotificationPayloadTests: XCTestCase {
    /// The property the bug turned on: a repeating payload that names a score
    /// is wrong the next morning and every morning after.
    func testTheRepeatingFallbackPayloadCarriesNoNumber() {
        let (title, body) = MorningNotificationScheduler.buildPayload()
        for text in [title, body] {
            XCTAssertFalse(
                text.contains(where: \.isNumber),
                "the repeating push is replayed unchanged for weeks; a number in it goes stale: \(text)"
            )
        }
    }

    /// It still has to say something — an empty push is a worse bug than a
    /// stale one, and would be the obvious way to "fix" the rule above.
    func testTheRepeatingFallbackPayloadIsNotEmpty() {
        let (title, body) = MorningNotificationScheduler.buildPayload()
        XCTAssertFalse(title.trimmingCharacters(in: .whitespaces).isEmpty)
        XCTAssertFalse(body.trimmingCharacters(in: .whitespaces).isEmpty)
    }

    /// Auto is the default and the user never chose it, so it never puts the
    /// score on a Lock Screen that shows notification previews. Full readout
    /// is the explicit choice and does.
    @MainActor
    func testAutoKeepsTheScoreOffALockScreenThatShowsPreviews() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("MorningFormat-\(UUID().uuidString)", isDirectory: true)
        defer {
            do { try FileManager.default.removeItem(at: directory) } catch {
                // swallow-ok: a temporary directory the archive may never have created.
            }
        }
        let archive = SessionArchive(
            directory: directory,
            sleepScheduleProvider: { SleepSchedule(bedtimeHour: 22, bedtimeMinute: 0, sleepHours: 8.0) },
            sessionMergeModeProvider: { .off }
        )
        XCTAssertEqual(MorningNotificationScheduler.resolvedFormat(.auto, archive: archive, previewsHiddenWhileLocked: false, feelingGiven: true), .teaser)
        XCTAssertEqual(MorningNotificationScheduler.resolvedFormat(.full, archive: archive, previewsHiddenWhileLocked: false, feelingGiven: false), .full)
        XCTAssertEqual(MorningNotificationScheduler.resolvedFormat(.teaser, archive: archive, previewsHiddenWhileLocked: true, feelingGiven: true), .teaser)
    }

    /// The app asks how you feel before it shows the score, so the answer is
    /// not anchored to the number. Auto's wake push keeps the score off until
    /// that morning's feeling is given, even with 30 nights and a Lock Screen
    /// that hides previews.
    func testAutoKeepsTheScoreOffUntilTheMorningsFeelingIsGiven() {
        XCTAssertFalse(MorningNotificationScheduler.autoShowsTheScore(previewsHiddenWhileLocked: true, feelingGiven: false, nights: 60))
        XCTAssertTrue(MorningNotificationScheduler.autoShowsTheScore(previewsHiddenWhileLocked: true, feelingGiven: true, nights: 60))
        XCTAssertFalse(MorningNotificationScheduler.autoShowsTheScore(previewsHiddenWhileLocked: false, feelingGiven: true, nights: 60))
        XCTAssertFalse(MorningNotificationScheduler.autoShowsTheScore(previewsHiddenWhileLocked: true, feelingGiven: true, nights: 29))
    }

    /// Lock-screen previews truncate. The body has to survive that.
    func testTheRepeatingFallbackBodyFitsALockScreenPreview() {
        let (_, body) = MorningNotificationScheduler.buildPayload()
        XCTAssertLessThanOrEqual(body.count, 120, "would truncate on the lock screen: \(body)")
    }
}
