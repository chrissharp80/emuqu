// The dashboard's hero: the score ring with its context menu, its age caption,
// and the verdict row under it.

import SwiftUI

extension DashboardV2View {
    var heroSection: some View {
        VStack(spacing: 10) {
            heroRing
                .overlay(
                    // Day-14 radial particle bloom.
                    // Twelve small dots radiate from the ring center over
                    // 800ms while fading. Color matches the verdict tint
                    // so the moment reads as "this is YOUR first verdict."
                    Day14ParticleBloom(active: day14BloomActive, tint: verdict?.color ?? AppTheme.primary)
                        .allowsHitTesting(false)
                )
            verdictRow
            heroAgeCaption
        }
    }

    /// Under the verdict when the hero's overnight is not this morning's
    /// ("yesterday", "3 days ago"): the hero keeps showing the newest
    /// overnight of any age, and this says how old it is.
    @ViewBuilder
    private var heroAgeCaption: some View {
        if ScoreAppearancePolicy.showsScore(baselineNights: baselineNights),
           let session = latestOvernightComplete, (session.recoveryScore ?? session.readinessScore) != nil,
           let age = nightAgeLabel(for: session, now: currentDate()) {
            Text(verbatim: age)
                .font(.caption)
                .foregroundStyle(AppTheme.textTertiary)
        }
    }

    @ViewBuilder
    var heroRing: some View {
        if daysCollected == 0 {
            ScoreRing(state: .noData, size: .hero, onRevealed: heroRevealed)
        } else if !ScoreAppearancePolicy.showsScore(baselineNights: baselineNights) {
            ScoreRing(
                state: .buildingBaseline(day: baselineNights, target: ScoreAppearancePolicy.provisionalBaselineNights),
                size: .hero, onRevealed: heroRevealed
            )
        } else if heroScoreUnavailable {
            ScoreRing(state: .error(message: String(localized: "Score unavailable", bundle: LanguageManager.appBundle)), size: .hero, onRevealed: heroRevealed)
        } else if let score = displayedScore, let verdict {
            scoredHeroRing(score: score, verdict: verdict)
        } else {
            ScoreRing(state: .loading, size: .hero, onRevealed: heroRevealed)
        }
    }

    private func scoredHeroRing(score: Int, verdict: ScoreVerdict) -> some View {
        ScoreRing(
            state: .default(score: score, verdict: verdict), size: .hero,
            snappy: ScoreAppearancePolicy.stage(baselineNights: baselineNights) == .full, onRevealed: heroRevealed
        )
            .onTapGesture { openMorningReport() }
            // Tapping opens the morning report; VoiceOver has to know
            // it is a button to offer it.
            .accessibilityAddTraits(.isButton)
            // Long-press hero ring → context
            // menu with Share recovery card / Re-analyze / Copy data.
            .contextMenu { heroContextMenu }
    }

    /// Tap on the morning hero opens the morning report — matches the strip
    /// rows below and the "tap the hero, push to detail" rule.
    /// The "why is readiness here" panel is reachable through the narrative
    /// card when there's a drift story.
    private func openMorningReport() {
        if let session = latestOvernightComplete {
            onViewReport(session)
        }
    }

    @ViewBuilder
    private var heroContextMenu: some View {
        shareRecoveryCardButton
        reAnalyzeButton
        copyDataButton
    }

    private var shareRecoveryCardButton: some View {
        Button {
            shareRecapCard()
        } label: {
            Label(String(localized: "Share recovery card", bundle: LanguageManager.appBundle), systemImage: "square.and.arrow.up")
        }
    }

    private var reAnalyzeButton: some View {
        Button {
            Task { await reanalyzeFromHero() }
        } label: {
            Label(String(localized: "Re-analyze", bundle: LanguageManager.appBundle), systemImage: "arrow.clockwise.circle")
        }
    }

    private var copyDataButton: some View {
        Button {
            copyHeroDataToClipboard()
        } label: {
            Label(String(localized: "Copy data", bundle: LanguageManager.appBundle), systemImage: "doc.on.doc")
        }
    }

    @ViewBuilder
    var verdictRow: some View {
        if let verdict, ScoreAppearancePolicy.showsScore(baselineNights: baselineNights) {
            HStack(spacing: 8) {
                Text(verbatim: verdict.localizedWord)
                    // Dynamic Type via @ScaledMetric.
                    .font(.system(size: verdictFontSize, weight: .semibold))
                    .foregroundStyle(verdict.textColor)
                ConfidencePip(daysCollected: baselineNights)
            }
        } else if !ScoreAppearancePolicy.showsScore(baselineNights: baselineNights) {
            VStack(spacing: 4) {
                Text(String(localized: "Building your baseline", bundle: LanguageManager.appBundle))
                    .font(.system(size: baselineFontSize, weight: .semibold))
                    .foregroundStyle(AppTheme.textSecondary)
                baselineProgressOrSampleOffer
            }
        }
    }

    /// At zero nights a "0 of 14" pip says nothing the line above does not,
    /// so that slot carries the sample-data offer instead. Taking an existing
    /// slot rather than adding a row keeps the Get started checklist clear of
    /// the fade above the floating tab bar; one row lower, its last lines sit
    /// in that fade on a 402pt screen and fail text contrast.
    @ViewBuilder
    private var baselineProgressOrSampleOffer: some View {
        if daysCollected == 0 {
            SampleDataOfferRow()
                .padding(.top, 8)
        } else {
            ConfidencePip(daysCollected: baselineNights)
        }
    }
}
