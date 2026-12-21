@testable import Emuqu
import SwiftUI
import XCTest

/// Snapshot coverage for every state of the app's primary readouts.
///
/// `ScoreRing` is the first thing a user looks at each morning, and it has five
/// distinct states. Three of them — no data, building baseline, error — are
/// only reached when something is missing or wrong, which makes them the least
/// likely to be checked by hand and the most damaging to render badly: a user
/// who opens the app to an unreadable score has no idea whether the app or
/// their body is the problem.
///
/// Every verdict tier is pinned too, because the tier drives the colour and a
/// mis-mapped tier would tell someone they are recovered when they are not.
///
/// The privacy policy and Help & Learn are render-checked (`assertRenders`), not pixel-compared: their
/// navigation chrome (large titles, sheet bars, the tab bar) settles at
/// different offsets from run to run, so a reference would fail on timing
/// alone. The check still builds and draws each whole screen.
@MainActor
final class StateSnapshotTests: XCTestCase {
    private func hosted(_ view: some View) -> some View {
        view
            .environment(SnapshotFixtures.collector())
            .environment(AppDependencies.current.app.settingsManager)
    }

    // MARK: - Score ring states

    func testScoreRingDefaultRenders() {
        assertSnapshot(
            of: hosted(ScoreRing(state: .default(score: 78, verdict: .good), size: .hero)),
            named: "ring-default"
        )
    }

    func testScoreRingLoadingRenders() {
        assertSnapshot(of: hosted(ScoreRing(state: .loading, size: .hero)), named: "ring-loading")
    }

    func testScoreRingBuildingBaselineRenders() {
        assertSnapshot(
            of: hosted(ScoreRing(state: .buildingBaseline(day: 4, target: 14), size: .hero)),
            named: "ring-building-baseline"
        )
    }

    func testScoreRingNoDataRenders() {
        assertSnapshot(of: hosted(ScoreRing(state: .noData, size: .hero)), named: "ring-no-data")
    }

    func testScoreRingErrorRenders() {
        assertSnapshot(
            of: hosted(ScoreRing(state: .error(message: "Couldn't read sleep"), size: .hero)),
            named: "ring-error"
        )
    }

    // MARK: - Every verdict tier
    //
    // The tier drives the ring's colour and the word beside it. A mis-mapped
    // tier tells someone they are recovered when they are not, so each is
    // pinned separately, on the quick reading card (`verdictRing`). Tiers
    // share colours, so the ring alone would not tell two of them apart.

    // Written out one per tier rather than looped: a loop builds the snapshot
    // name by interpolation, and `check_snapshot_references.sh` reads the call
    // sites statically. Teaching that gate to evaluate interpolation would make
    // it weaker; naming each case makes both the test and the gate exact.
    func testVerdictExcellentRenders() {
        assertSnapshot(
            of: hosted(verdictRing(.excellent)),
            named: "ring-verdict-excellent"
        )
    }

    func testVerdictGoodRenders() {
        assertSnapshot(
            of: hosted(verdictRing(.good)),
            named: "ring-verdict-good"
        )
    }

    func testVerdictFairRenders() {
        assertSnapshot(
            of: hosted(verdictRing(.fair)),
            named: "ring-verdict-fair"
        )
    }

    func testVerdictPayAttentionRenders() {
        assertSnapshot(
            of: hosted(verdictRing(.payAttention)),
            named: "ring-verdict-pay-attention"
        )
    }

    func testVerdictLowRenders() {
        assertSnapshot(
            of: hosted(verdictRing(.low)),
            named: "ring-verdict-low"
        )
    }

    func testVerdictVeryLowRenders() {
        assertSnapshot(
            of: hosted(verdictRing(.veryLow)),
            named: "ring-verdict-very-low"
        )
    }

    /// The quick reading card at a score in `verdict`'s band.
    private func verdictRing(_ verdict: ScoreVerdict) -> some View {
        let score: Double = switch verdict {
        case .excellent: 9.5
        case .good: 8.0
        case .fair: 6.5
        case .payAttention: 5.0
        case .low: 3.5
        case .veryLow: 2.0
        }
        var session = SnapshotFixtures.overnightSession()
        session.recoveryScore = score
        return QuickResultsCard(
            session: session, result: SnapshotFixtures.analysisResult(), baselineNights: 30, adviceLoad: nil,
            onViewReport: {}, onDone: {}
        )
    }

    // MARK: - Sizes

    func testScoreRingInlineSizeRenders() {
        assertSnapshot(
            of: hosted(ScoreRing(state: .default(score: 61, verdict: .fair), size: .inline)),
            named: "ring-inline"
        )
    }

    // MARK: - Feeling prompts
    //
    // Shown once per reading; the "already answered" variant is a different
    // layout that only appears on a revisit.

    func testMorningFeelingPromptRenders() {
        assertSnapshot(
            of: hosted(
                MorningFeelingPrompt(onSelect: { _, _ in }, onSkip: {}, existing: nil, existingTags: [])
            ),
            named: "prompt-morning-feeling"
        )
    }

    func testWorkoutFeelingPromptRenders() {
        assertSnapshot(
            of: hosted(
                WorkoutFeelingPrompt(onSelect: { _, _ in }, onSkip: {}, existing: 3, existingNote: "Heavy legs")
            ),
            named: "prompt-workout-feeling"
        )
    }

    // MARK: - Static content screens

    func testPrivacyPolicyRenders() {
        assertRenders(of: NavigationStack { PrivacyPolicyView() }, named: "screen-privacy-policy")
    }

    /// The category list follows the user's age (`HelpContent.categories(forAge:)`),
    /// so the snapshot runs on fresh-install settings, not the host's.
    func testHelpCenterRenders() {
        useDefaultSettings()
        assertRenders(of: hosted(NavigationStack { HelpCenterView() }), named: "screen-help-center")
    }
}
