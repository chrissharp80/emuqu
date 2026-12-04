@testable import Emuqu
import Foundation
import XCTest

/// Tests for the two pure halves of the entitlement system: the monotonic
/// merge rules in `EntitlementAnchor` and the trial arithmetic in
/// `TrialPolicy`.
///
/// Both exist to make one class of bug impossible, and neither can be
/// exercised through the UI without a real App Store receipt, a real
/// keychain and a seven-day wait — so the guarantees are pinned here
/// instead.
///
/// The guarantees under test:
///
/// 1. **A trial cannot be restarted.** Deleting and reinstalling the app
///    destroys `user_settings.json`, so the settings copy of
///    `trialStartDate` comes back nil. The anchor survives, keeping the App
///    Store's trial start and the EARLIEST device start it has ever seen —
///    so the reinstall resumes the original clock rather than granting a
///    fresh 30 days. The App Store's start, when known, is the clock.
/// 2. **A beta tester is never demoted.** `isBetaTester` ORs across tiers,
///    so a tier that has not heard of the user's beta status cannot revoke
///    it. This is what makes the grandfathering permanent.
/// 3. **Winding the clock back buys nothing.** The trial is measured
///    against the furthest point wall-clock time has ever reached, not
///    against whatever the device currently claims.
final class EntitlementAnchorTests: XCTestCase {
    // MARK: - Fixtures

    private let epoch = Date(timeIntervalSince1970: 1_700_000_000)

    private func record(
        beta: Bool = false,
        trialStart: Date? = nil,
        highWater: Date = Date(timeIntervalSince1970: 0)
    ) -> EntitlementAnchor.Record {
        EntitlementAnchor.Record(isBetaTester: beta, trialStartDate: trialStart, highWaterMark: highWater)
    }

    // MARK: - merged: nil handling

    func testMergedWithBothNilIsNil() {
        XCTAssertNil(EntitlementAnchor.merged(nil, nil))
    }

    func testMergedWithOneNilReturnsTheOther() {
        let only = record(beta: true, trialStart: epoch, highWater: epoch)
        XCTAssertEqual(EntitlementAnchor.merged(only, nil), only)
        XCTAssertEqual(EntitlementAnchor.merged(nil, only), only)
    }

    // MARK: - merged: beta status is monotonic

    func testBetaStatusSurvivesATierThatDoesNotKnowAboutIt() {
        // The exact shape of a reinstall: the keychain remembers, the
        // freshly-created UserDefaults tier does not.
        let keychain = record(beta: true)
        let defaults = record(beta: false)
        XCTAssertEqual(EntitlementAnchor.merged(defaults, keychain)?.isBetaTester, true)
        XCTAssertEqual(EntitlementAnchor.merged(keychain, defaults)?.isBetaTester, true)
    }

    func testBetaStatusStaysFalseWhenNoTierClaimsIt() {
        let merged = EntitlementAnchor.merged(record(beta: false), record(beta: false))
        XCTAssertEqual(merged?.isBetaTester, false)
    }

    /// The scenario the whole anchor exists for, stated at the merge level.
    ///
    /// A beta tester deletes the app and reinstalls, or restores onto a new
    /// phone. UserDefaults is gone; `user_settings.json` is gone. The only
    /// surviving evidence is the synchronizable keychain item, which arrives
    /// with their iCloud Keychain. The merge must still grant.
    ///
    /// The ordering half of this — making sure the launch gate consults the
    /// keychain tier before it decides — lives in
    /// `EntitlementAnchor.resolvedForGate(wallClock:)`, called from
    /// `AppLaunchTasks.loadDataAndContinue()` ahead of the gate. Reading the
    /// fast tier alone there would show this user a paywall.
    func testReinstalledBetaTesterIsStillGrandfathered() {
        let wipedFastTier = EntitlementAnchor.Record.empty
        let survivingKeychain = record(beta: true, trialStart: nil, highWater: epoch)

        let merged = EntitlementAnchor.merged(wipedFastTier, survivingKeychain)
        XCTAssertEqual(merged?.isBetaTester, true, "a reinstalled beta tester must never be asked to pay")
    }

    // MARK: - merged: trial start takes the earliest

    func testMergeKeepsTheEarlierTrialStart() {
        let early = epoch
        let late = epoch.addingTimeInterval(60 * 60 * 24 * 3)
        XCTAssertEqual(EntitlementAnchor.merged(record(trialStart: late), record(trialStart: early))?.trialStartDate, early)
        XCTAssertEqual(EntitlementAnchor.merged(record(trialStart: early), record(trialStart: late))?.trialStartDate, early)
    }

    func testMergeAdoptsATrialStartFromTheTierThatHasOne() {
        let merged = EntitlementAnchor.merged(record(trialStart: nil), record(trialStart: epoch))
        XCTAssertEqual(merged?.trialStartDate, epoch)
    }

    /// The reinstall case, end to end: settings are gone (nil), the anchor
    /// remembers a trial that started twenty-five days ago. The user must get
    /// the five days they have left, not a fresh thirty.
    func testReinstallResumesTheOriginalTrialRatherThanRestartingIt() {
        let started = epoch
        let now = epoch.addingTimeInterval(60 * 60 * 24 * 25)

        let wipedSettingsTier = record(trialStart: nil, highWater: now)
        let survivingAnchor = record(trialStart: started, highWater: now)

        let merged = EntitlementAnchor.merged(wipedSettingsTier, survivingAnchor)
        XCTAssertEqual(merged?.trialStartDate, started)
        XCTAssertEqual(TrialPolicy.daysRemaining(start: merged?.trialStartDate, now: now), 5)
    }

    // MARK: - adopting: a device start can only move earlier

    /// A device start restored from synced settings never extends the one
    /// this device already keeps.
    func testALaterDeviceStartKeepsTheEarlierOne() {
        let kept = epoch
        let rebought = epoch.addingTimeInterval(60 * 60 * 24 * 20)
        let adopted = EntitlementAnchor.adopting(record(trialStart: kept), trialStart: rebought)
        XCTAssertEqual(adopted.trialStartDate, kept)
        XCTAssertEqual(adopted.highWaterMark, rebought)
    }

    func testAnEarlierStartFromTheAppStoreReplacesALaterOne() {
        let late = epoch.addingTimeInterval(60 * 60 * 24 * 2)
        XCTAssertEqual(EntitlementAnchor.adopting(record(trialStart: late), trialStart: epoch).trialStartDate, epoch)
    }

    func testAFirstTrialStartIsAdopted() {
        XCTAssertEqual(EntitlementAnchor.adopting(record(), trialStart: epoch).trialStartDate, epoch)
    }

    // MARK: - The App Store's trial start is the clock

    /// The defect this pins: a reused device kept an expired start from an
    /// earlier build, the paywall offered the trial, the purchase succeeded,
    /// and the kept start meant it granted no days. The App Store
    /// transaction's purchase date replaces the device's start.
    func testTheAppStoresTrialStartReplacesAnExpiredDeviceStart() {
        let expired = epoch
        let bought = epoch.addingTimeInterval(86_400 * 60)
        let recorded = EntitlementAnchor.recordingStoreTrialStart(record(trialStart: expired), start: bought)
        XCTAssertEqual(recorded.trialStartDate, bought)
        XCTAssertEqual(recorded.deviceTrialStartDate, expired)
        XCTAssertEqual(recorded.highWaterMark, bought)
        XCTAssertEqual(TrialPolicy.daysRemaining(start: recorded.trialStartDate, now: bought), TrialPolicy.durationDays)
    }

    /// A device start restored later from synced settings does not move the
    /// App Store's clock.
    func testADeviceStartDoesNotOverrideTheAppStoresStart() {
        let bought = epoch.addingTimeInterval(86_400 * 60)
        let recorded = EntitlementAnchor.recordingStoreTrialStart(.empty, start: bought)
        XCTAssertEqual(EntitlementAnchor.adopting(recorded, trialStart: epoch).trialStartDate, bought)
    }

    /// A reinstall keeps the App Store's start from the keychain; and after
    /// the device switched Apple IDs, the trial that Apple ID just started
    /// wins over the other's.
    func testMergeKeepsTheAppStoresStartAndPrefersTheLaterOne() {
        let first = EntitlementAnchor.recordingStoreTrialStart(.empty, start: epoch)
        let second = EntitlementAnchor.recordingStoreTrialStart(.empty, start: epoch.addingTimeInterval(86_400 * 40))
        XCTAssertEqual(EntitlementAnchor.merged(.empty, first)?.trialStartDate, epoch)
        XCTAssertEqual(EntitlementAnchor.merged(first, second)?.storeTrialStartDate, second.storeTrialStartDate)
        XCTAssertEqual(EntitlementAnchor.merged(second, first)?.storeTrialStartDate, second.storeTrialStartDate)
    }

    /// Earlier builds wrote the device's start under `trialStartDate`; this
    /// build reads it from there and writes it back under the same key.
    func testTheDeviceStartKeepsItsEncodedKey() throws {
        let start = Date(timeIntervalSinceReferenceDate: 700_000_000)
        let legacy = #"{"isBetaTester":false,"highWaterMark":0,"trialStartDate":700000000}"#
        let decoded = try JSONDecoder().decode(EntitlementAnchor.Record.self, from: Data(legacy.utf8))
        XCTAssertEqual(decoded.deviceTrialStartDate, start)
        XCTAssertNil(decoded.storeTrialStartDate)
        let encoded = try JSONSerialization.jsonObject(with: JSONEncoder().encode(decoded)) as? [String: Any]
        XCTAssertEqual(encoded?["trialStartDate"] as? Double, 700_000_000)
    }

    // MARK: - merged / advanced: high-water mark is monotonic

    func testMergeKeepsTheLaterHighWaterMark() {
        let later = epoch.addingTimeInterval(500)
        let merged = EntitlementAnchor.merged(record(highWater: epoch), record(highWater: later))
        XCTAssertEqual(merged?.highWaterMark, later)
    }

    func testAdvancedMovesTheMarkForward() {
        let later = epoch.addingTimeInterval(1_000)
        XCTAssertEqual(EntitlementAnchor.advanced(record(highWater: epoch), to: later).highWaterMark, later)
    }

    func testAdvancedRefusesToMoveTheMarkBackwards() {
        let earlier = epoch.addingTimeInterval(-1_000)
        XCTAssertEqual(EntitlementAnchor.advanced(record(highWater: epoch), to: earlier).highWaterMark, epoch)
    }

    // MARK: - effectiveNow: clock-rollback guard

    func testEffectiveNowUsesTheWallClockWhenItIsAhead() {
        let ahead = epoch.addingTimeInterval(3_600)
        XCTAssertEqual(EntitlementAnchor.effectiveNow(record(highWater: epoch), wallClock: ahead), ahead)
    }

    func testEffectiveNowIgnoresAWoundBackClock() {
        let woundBack = epoch.addingTimeInterval(-60 * 60 * 24 * 30)
        XCTAssertEqual(EntitlementAnchor.effectiveNow(record(highWater: epoch), wallClock: woundBack), epoch)
    }

    /// Setting the device clock back a month must not resurrect an expired
    /// trial. This is the whole point of the high-water mark.
    func testWindingTheClockBackDoesNotReviveAnExpiredTrial() {
        let started = epoch
        let afterExpiry = epoch.addingTimeInterval(60 * 60 * 24 * 33)
        let anchor = record(trialStart: started, highWater: afterExpiry)

        let cheatedClock = epoch.addingTimeInterval(60 * 60 * 24)
        let effective = EntitlementAnchor.effectiveNow(anchor, wallClock: cheatedClock)

        XCTAssertFalse(TrialPolicy.isActive(start: anchor.trialStartDate, now: effective))
        XCTAssertEqual(TrialPolicy.daysRemaining(start: anchor.trialStartDate, now: effective), 0)
    }

    // MARK: - TrialPolicy: duration

    /// Thirty days, because the headline score needs 14 nights to appear and
    /// 28 for full confidence. A trial that ends before the user has seen a
    /// score has not shown them the product.
    func testTrialIsThirtyDays() {
        XCTAssertEqual(TrialPolicy.durationDays, 30)
        XCTAssertEqual(TrialPolicy.duration, 30 * 86_400, accuracy: 0.001)
    }

    /// The trial has to outlast the baseline the Dashboard waits for.
    func testTrialOutlastsTheBaselineTheScoreNeeds() {
        XCTAssertGreaterThanOrEqual(TrialPolicy.durationDays, 28)
    }

    func testSettingsManagerReportsTheSameDurationAsThePolicy() {
        // The alias on `SettingsManager` must not drift from the policy.
        XCTAssertEqual(SettingsManager.trialDurationDays, TrialPolicy.durationDays)
    }

    // MARK: - TrialPolicy: daysRemaining

    func testDaysRemainingIsZeroWhenTheTrialNeverStarted() {
        XCTAssertEqual(TrialPolicy.daysRemaining(start: nil, now: epoch), 0)
    }

    func testDaysRemainingIsFullOnTheFirstInstant() {
        XCTAssertEqual(TrialPolicy.daysRemaining(start: epoch, now: epoch), 30)
    }

    /// Rounded UP: someone 29.2 days in still has time left today and must
    /// be told "1", never "0".
    func testDaysRemainingRoundsUpSoTheLastDayIsNotLost() {
        let nearlyOver = epoch.addingTimeInterval(60 * 60 * 24 * 29.2)
        XCTAssertEqual(TrialPolicy.daysRemaining(start: epoch, now: nearlyOver), 1)
    }

    func testDaysRemainingCountsDownAcrossTheTrial() {
        for day in 0 ..< 30 {
            let now = epoch.addingTimeInterval(Double(day) * 86_400)
            XCTAssertEqual(
                TrialPolicy.daysRemaining(start: epoch, now: now),
                30 - day,
                "day \(day) should report \(30 - day) remaining"
            )
        }
    }

    func testDaysRemainingIsZeroExactlyAtExpiry() {
        let exactly = epoch.addingTimeInterval(30 * 86_400)
        XCTAssertEqual(TrialPolicy.daysRemaining(start: epoch, now: exactly), 0)
    }

    func testDaysRemainingIsZeroLongAfterExpiry() {
        let muchLater = epoch.addingTimeInterval(60 * 60 * 24 * 400)
        XCTAssertEqual(TrialPolicy.daysRemaining(start: epoch, now: muchLater), 0)
    }

    /// A clock behind the start date clamps to "full trial" rather than
    /// producing a nonsensical negative elapsed time.
    func testDaysRemainingClampsWhenNowPrecedesTheStart() {
        let before = epoch.addingTimeInterval(-60 * 60 * 24 * 3)
        XCTAssertEqual(TrialPolicy.daysRemaining(start: epoch, now: before), 30)
    }

    // MARK: - TrialPolicy: isActive / hasExpired

    func testIsActiveThroughoutTheTrialAndFalseAtExpiry() {
        XCTAssertTrue(TrialPolicy.isActive(start: epoch, now: epoch))
        XCTAssertTrue(TrialPolicy.isActive(start: epoch, now: epoch.addingTimeInterval(29.99 * 86_400)))
        XCTAssertFalse(TrialPolicy.isActive(start: epoch, now: epoch.addingTimeInterval(30 * 86_400)))
    }

    func testIsActiveIsFalseWhenTheTrialNeverStarted() {
        XCTAssertFalse(TrialPolicy.isActive(start: nil, now: epoch))
    }

    /// `hasExpired` is deliberately NOT the inverse of `isActive`: a trial
    /// that never began has not expired, and the paywall copy depends on
    /// telling those two states apart.
    func testHasExpiredDistinguishesNeverStartedFromRanOut() {
        XCTAssertFalse(TrialPolicy.hasExpired(start: nil, now: epoch))
        XCTAssertFalse(TrialPolicy.hasExpired(start: epoch, now: epoch))
        XCTAssertTrue(TrialPolicy.hasExpired(start: epoch, now: epoch.addingTimeInterval(31 * 86_400)))
    }

    // MARK: - Record.empty

    func testEmptyRecordGrantsNothing() {
        let empty = EntitlementAnchor.Record.empty
        XCTAssertFalse(empty.isBetaTester)
        XCTAssertNil(empty.trialStartDate)
        XCTAssertFalse(TrialPolicy.isActive(start: empty.trialStartDate, now: Date()))
    }

    /// `.distantPast` must never win against a real clock, or the trial
    /// would be measured from the wrong end of time.
    /// A start the App Store recorded is a moment time has reached. A clock
    /// set before it must not read as a trial with every day still left.
    func testAClockBehindTheTrialStartDoesNotRestoreAFullTrial() {
        let start = epoch
        let adopted = EntitlementAnchor.advanced(.empty, to: start)
        let clockBeforeStart = start.addingTimeInterval(-86_400 * 10)
        XCTAssertEqual(EntitlementAnchor.effectiveNow(adopted, wallClock: clockBeforeStart), start)
    }

    func testEmptyRecordHighWaterMarkNeverBeatsARealClock() {
        let now = Date()
        XCTAssertEqual(EntitlementAnchor.effectiveNow(.empty, wallClock: now), now)
    }

    // MARK: - Round-trip coding

    func testRecordSurvivesAJSONRoundTrip() throws {
        let original = EntitlementAnchor.recordingStoreTrialStart(
            record(beta: true, trialStart: epoch, highWater: epoch.addingTimeInterval(99)),
            start: epoch.addingTimeInterval(50))
        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(EntitlementAnchor.Record.self, from: data)
        XCTAssertEqual(decoded, original)
    }

    // MARK: - History check

    /// The beta cohort is closed, and every tester's device already holds
    /// archived sessions. A store install that finds them at its first look
    /// belongs to a tester; the receipt is not needed.
    func testExistingHistoryAtFirstCheckGrandfathersTheUser() {
        let record = EntitlementAnchor.evaluatedHistory(.empty, hasHistory: true, wallClock: epoch)
        XCTAssertTrue(record.isBetaTester)
        XCTAssertEqual(record.storeHistoryCheckedAt, epoch)
    }

    /// A fresh install has nothing on disk; the check is remembered so the
    /// sessions this new user records during the trial never count later.
    func testAFreshInstallIsCheckedOnceAndNeverAgain() {
        let first = EntitlementAnchor.evaluatedHistory(.empty, hasHistory: false, wallClock: epoch)
        XCTAssertFalse(first.isBetaTester)
        XCTAssertEqual(first.storeHistoryCheckedAt, epoch)
        let later = EntitlementAnchor.evaluatedHistory(first, hasHistory: true, wallClock: epoch.addingTimeInterval(86_400 * 3))
        XCTAssertEqual(later, first)
    }

    /// The check timestamp merges like the trial start: the earliest wins, so
    /// a reinstall cannot get a second look at a now-populated archive.
    func testTheHistoryCheckKeepsTheEarliestTimestampOnMerge() {
        let early = EntitlementAnchor.evaluatedHistory(.empty, hasHistory: false, wallClock: epoch)
        let late = EntitlementAnchor.evaluatedHistory(.empty, hasHistory: false, wallClock: epoch.addingTimeInterval(3_600))
        XCTAssertEqual(EntitlementAnchor.merged(late, early)?.storeHistoryCheckedAt, epoch)
        XCTAssertEqual(EntitlementAnchor.merged(nil, late)?.storeHistoryCheckedAt, late.storeHistoryCheckedAt)
    }

    /// TestFlight builds wrote the one-time look under `historyCheckedAt`,
    /// and locked it for any tester whose phone was still empty then. That key
    /// must not count: the store build looks again, finds the months of
    /// sessions recorded since, and grandfathers the tester.
    func testALookTakenByATestFlightBuildDoesNotLockTheStoreBuildOut() throws {
        let legacy = #"{"isBetaTester":false,"highWaterMark":0,"historyCheckedAt":0}"#
        let decoded = try JSONDecoder().decode(EntitlementAnchor.Record.self, from: Data(legacy.utf8))
        XCTAssertNil(decoded.storeHistoryCheckedAt)
        let evaluated = EntitlementAnchor.evaluatedHistory(decoded, hasHistory: true, wallClock: epoch)
        XCTAssertTrue(evaluated.isBetaTester)
    }

    // MARK: - A wrong clock on another device

    private let day: TimeInterval = 86_400

    /// Another device whose clock was set weeks ahead raised the synced mark;
    /// here it counts at most `EntitlementConstants.maxHighWaterLead` past this install's own
    /// time, so the trial is not ended on every device.
    func testAnotherDevicesClockSetAheadCostsAtMostADay() {
        let bounded = EntitlementAnchor.boundedHighWaterMark(own: epoch, merged: epoch.addingTimeInterval(40 * day), proven: nil)
        XCTAssertEqual(bounded, epoch.addingTimeInterval(EntitlementConstants.maxHighWaterLead))
        let start = epoch.addingTimeInterval(-10 * day)
        XCTAssertEqual(TrialPolicy.daysRemaining(start: start, now: bounded), 19)
    }

    /// This install's own furthest time still holds when its clock is wound
    /// back, and a mark the App Store vouches for is kept in full.
    func testOwnAndProvenTimesStillHoldAgainstAClockWoundBack() {
        // (own, merged) with no proof, then a mark the App Store vouches for
        // after this install's clock was wound back, then an honest device a
        // little ahead.
        XCTAssertEqual(EntitlementAnchor.boundedHighWaterMark(own: epoch, merged: epoch.addingTimeInterval(-day), proven: nil), epoch)
        XCTAssertEqual(
            EntitlementAnchor.boundedHighWaterMark(own: epoch.addingTimeInterval(-40 * day), merged: epoch, proven: epoch.addingTimeInterval(-3600)), epoch
        )
        XCTAssertEqual(EntitlementAnchor.boundedHighWaterMark(own: epoch, merged: epoch.addingTimeInterval(3600), proven: nil), epoch.addingTimeInterval(3600))
    }

    /// A trial start is a moment time has reached: a phone whose clock is set
    /// before the trial began still reads the trial from its start.
    func testResolvingKeepsTheMarkAtATrialStartAheadOfTheClock() {
        let start = epoch.addingTimeInterval(5 * day)
        var merged = record(trialStart: start, highWater: start)
        merged.ownHighWaterMark = epoch
        let resolved = EntitlementAnchor.resolved(merged, own: epoch)
        XCTAssertEqual(resolved.highWaterMark, start)
        XCTAssertNil(resolved.ownHighWaterMark, "an install's own mark is not carried into the merged record")
    }

    /// The App Store's signed time merges as the later, and the new fields
    /// survive a round trip.
    func testTheAppStoresSignedTimeMergesAsTheLater() throws {
        var lhs = record(highWater: epoch)
        lhs.trustedTime = epoch
        var rhs = record(highWater: epoch)
        rhs.trustedTime = epoch.addingTimeInterval(day)
        rhs.ownHighWaterMark = epoch
        XCTAssertEqual(EntitlementAnchor.merged(lhs, rhs)?.trustedTime, epoch.addingTimeInterval(day))
        let decoded = try JSONDecoder().decode(EntitlementAnchor.Record.self, from: JSONEncoder().encode(rhs))
        XCTAssertEqual(decoded, rhs)
    }
}
