// Choosing your own window: the manual-mode toggle, the preview of a tapped
// position, the auto-vs-yours comparison banners, and applying the pick.

import SwiftUI

extension MorningReanalysisControls {
    /// "Choose your own" button
    @ViewBuilder
    var chooseYourOwnButton: some View {
        if onReanalyzeAt != nil {
            Button {
                toggleManualWindowMode()
            } label: {
                chooseYourOwnLabel
            }
            .buttonStyle(.plain)
        }
    }

    private func toggleManualWindowMode() {
        isManualWindowMode.toggle()
        if !isManualWindowMode { manualResult = nil }
    }

    private var chooseYourOwnLabel: some View {
        HStack(spacing: 4) {
            Image(systemName: "hand.draw.fill")
                .font(.caption)
            Text(isManualWindowMode ? String(localized: "Exit", bundle: LanguageManager.appBundle) : String(localized: "Choose Window", bundle: LanguageManager.appBundle))
                .font(.subheadline.bold())
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(isManualWindowMode ? AppTheme.primary : AppTheme.sectionTint)
        .foregroundColor(isManualWindowMode ? .white : AppTheme.textPrimary)
        .cornerRadius(10)
    }

    /// Comparison banner when manual result exists
    @ViewBuilder
    var manualComparisonBanner: some View {
        if isManualWindowMode, let manual = manualResult {
            manualComparisonBanner(manual: manual)
        }
    }

    /// Pick-rejection and apply-failure feedback, so a tapped position that
    /// can't produce a usable window, or an Apply that fails, doesn't fail
    /// silently. Shown alongside the comparison banner when one is up.
    @ViewBuilder
    var manualPickRejection: some View {
        if isManualWindowMode, let message = manualPickMessage {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundColor(AppTheme.softGold)
                    .font(.subheadline)
                Text(message)
                    .font(.caption)
                    .foregroundColor(AppTheme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(10)
            .background(AppTheme.softGold.opacity(0.1))
            .cornerRadius(8)
        }
    }

    /// Persistent comparison of the user's chosen window vs the window the app
    /// auto-selected, shown after a manual pick is applied. Uses the auto result
    /// + score preserved on the session at apply time (see ReanalysisService).
    /// Answers "you chose X (score N) vs auto picked Y (score M)" — including the
    /// recovery score, which the live preview banner cannot show.
    @ViewBuilder
    func persistentWindowComparisonBanner() -> some View {
        if vm.displaySession.windowUserAdjusted == true,
           let auto = vm.displaySession.autoWindowResult {
            VStack(alignment: .leading, spacing: 8) {
                persistentBannerHeader
                persistentBannerColumns(auto: auto)
            }
            .padding(10)
            .background(AppTheme.primary.opacity(0.08))
            .cornerRadius(8)
        }
    }

    private var persistentBannerHeader: some View {
        HStack(spacing: 4) {
            Image(systemName: "arrow.left.arrow.right")
                .font(.caption2)
                .foregroundColor(AppTheme.primary)
            Text(String(localized: "Your Window vs Auto", bundle: LanguageManager.appBundle))
                .font(.caption.bold())
                .foregroundColor(AppTheme.textPrimary)
        }
    }

    private func persistentBannerColumns(auto: HRVAnalysisResult) -> some View {
        let autoScore = vm.displaySession.autoWindowScore
        let yoursScore = vm.displaySession.recoveryScore
        return HStack(spacing: 0) {
            windowStatColumn(
                title: String(localized: "Auto", bundle: LanguageManager.appBundle),
                score: autoScore, rmssd: auto.timeDomain.rmssd, tint: AppTheme.primary)
            comparisonDivider(height: 56)
            windowStatColumn(
                title: String(localized: "Yours", bundle: LanguageManager.appBundle),
                score: yoursScore, rmssd: vm.displayResult.timeDomain.rmssd, tint: AppTheme.sage)
            comparisonDivider(height: 56)
            persistentScoreDiffColumn(autoScore: autoScore, yoursScore: yoursScore)
        }
    }

    @ViewBuilder
    func windowStatColumn(title: String, score: Double?, rmssd: Double, tint: Color) -> some View {
        VStack(spacing: 4) {
            Text(title)
                .font(.caption2.bold())
                .foregroundColor(AppTheme.textSecondary)
            Text(score.flatMap { ScoreVerdict.shownScore($0 * 10) }.map { String(format: "%d", locale: LanguageManager.appLocale, $0) } ?? "—")
                .font(.title3.bold().monospacedDigit())
                .foregroundColor(tint)
            Text(String(localized: "Score", bundle: LanguageManager.appBundle))
                .font(.caption2)
                .foregroundColor(AppTheme.textTertiary)
            Text(String(localized: "\(Int(rmssd.rounded())) ms RMSSD", bundle: LanguageManager.appBundle))
                .font(.caption2)
                .foregroundColor(AppTheme.textTertiary)
        }
        .frame(maxWidth: .infinity)
    }

    func manualComparisonBanner(manual: HRVAnalysisResult) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 4) {
                Image(systemName: "arrow.left.arrow.right")
                    .font(.caption2)
                    .foregroundColor(AppTheme.primary)
                Text(String(localized: "Comparing Windows", bundle: LanguageManager.appBundle))
                    .font(.caption.bold())
                    .foregroundColor(AppTheme.textPrimary)
            }
            comparisonColumns(manual: manual)
            manualWindowActions(manual)
        }
        .padding(12)
        .background(AppTheme.sage.opacity(0.08))
        .cornerRadius(10)
    }

    /// The automatic window to compare against: while the night carries a
    /// manual pick (`windowUserAdjusted`), the auto window kept from before
    /// that pick; otherwise the current result, which follows a method
    /// switch. A method switch clears `windowUserAdjusted` but leaves the old
    /// `autoWindowResult` on the session, so that field alone is stale then.
    /// The `result` the sheet opened with is neither once the night was
    /// adjusted or re-analysed.
    private var autoComparisonResult: HRVAnalysisResult {
        guard vm.displaySession.windowUserAdjusted == true,
              let kept = vm.displaySession.autoWindowResult else { return vm.displayResult }
        return kept
    }

    /// Auto | Yours | Diff, side by side.
    private func comparisonColumns(manual: HRVAnalysisResult) -> some View {
        HStack(spacing: 0) {
            rmssdColumn(titleKey: "Auto", from: autoComparisonResult, tint: AppTheme.primary)
            comparisonDivider(height: 50)
            rmssdColumn(titleKey: "Yours", from: manual, tint: AppTheme.sage)
            comparisonDivider(height: 50)
            diffColumn(manual: manual)
        }
    }

    /// Signed RMSSD delta, footnoted with how the manual window classified.
    private func diffColumn(manual: HRVAnalysisResult) -> some View {
        let delta = manual.timeDomain.rmssd - autoComparisonResult.timeDomain.rmssd
        return comparisonColumn(
            title: String(localized: "Diff", bundle: LanguageManager.appBundle),
            value: String(format: "%+.1f", locale: LanguageManager.appLocale, delta),
            color: delta >= 0 ? AppTheme.sage : AppTheme.terracotta,
            footnote: manual.windowClassification.flatMap {
                WindowSelector.RecoveryWindow.WindowClassification(rawValue: $0)?.shortLabel
            } ?? manual.displayWindowClassification
        )
    }

    /// Apply / Cancel actions. Without these, the user's chosen
    /// window lives in @State only — dropped on sheet close, recovery score
    /// never recomputed. Apply calls `onApplyManualResult`, which persists the
    /// new window via `ReanalysisService.applyManualAnalysis` (sets
    /// windowUserAdjusted = true, recomputes recoveryScore / scoreBreakdown /
    /// frozenReadiness, re-archives) and returns the updated session that
    /// drives `vm.displaySession` — so the score card on this screen refreshes
    /// immediately.
    @ViewBuilder
    private func manualWindowActions(_ manual: HRVAnalysisResult) -> some View {
        if onApplyManualResult != nil {
            manualWindowButtons(manual)
        }
    }

    private func manualWindowButtons(_ manual: HRVAnalysisResult) -> some View {
        HStack(spacing: 8) {
            Button {
                manualResult = nil
                manualPickMessage = nil
            } label: { cancelManualLabel }
                .buttonStyle(.plain)
                .disabled(vm.isReanalyzing)
            Button { applyManualWindowChoice(manual) } label: { applyManualLabel }
                .buttonStyle(.plain)
                .disabled(vm.isReanalyzing)
        }
        .padding(.top, 4)
    }

    private var cancelManualLabel: some View {
        Text(String(localized: "Cancel", bundle: LanguageManager.appBundle))
            .font(.subheadline.bold())
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .background(AppTheme.sectionTint)
            .foregroundColor(AppTheme.textPrimary)
            .cornerRadius(8)
    }

    private var applyManualLabel: some View {
        HStack(spacing: 6) {
            if vm.isReanalyzing {
                ProgressView().scaleEffect(0.7).tint(.white)
            } else {
                Image(systemName: "checkmark.circle.fill").font(.caption)
            }
            Text(String(localized: "Apply", bundle: LanguageManager.appBundle))
                .font(.subheadline.bold())
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .background(AppTheme.sage)
        .foregroundColor(.white)
        .cornerRadius(8)
    }

    /// Apply the previewed manual window: persist via ReanalysisService,
    /// then update vm.reanalyzedSession so the score / breakdown card on
    /// this screen reflects the new window without waiting for the
    /// archive-signal round-trip.
    func applyManualWindowChoice(_ manual: HRVAnalysisResult) {
        guard let onApplyManualResult else { return }
        let oldScore = vm.displaySession.recoveryScore
        let oldRMSSD = vm.displayResult.timeDomain.rmssd
        debugLog("[MorningResultsView] Apply tapped — RMSSD \(String(format: "%.1f", oldRMSSD))→\(String(format: "%.1f", manual.timeDomain.rmssd)), score \(oldScore.map { String(format: "%.2f", $0) } ?? "nil")")
        vm.isReanalyzing = true
        Task {
            let updated = await onApplyManualResult(manual)
            await MainActor.run { finishManualApply(updated) }
        }
    }

    /// Force the score to refresh by assigning `reanalyzedSession` before we
    /// touch any other state, so the new value is in place before the flags that
    /// close manual-window mode change and re-render the screen.
    @MainActor
    private func finishManualApply(_ updated: HRVSession?) {
        if let updated {
            vm.reanalyzedSession = updated
            manualResult = nil
            isManualWindowMode = false
            debugLog("[MorningResultsView] Apply DONE — new score=\(updated.recoveryScore.map { String(format: "%.2f", $0) } ?? "nil") new RMSSD=\(String(format: "%.1f", updated.analysisResult?.timeDomain.rmssd ?? 0))ms windowUserAdjusted=\(updated.windowUserAdjusted ?? false)")
        } else {
            manualPickMessage = String(localized: "Couldn't apply this window — the saved data was incomplete. Try a different position.", bundle: LanguageManager.appBundle)
            debugLog("[MorningResultsView] Apply FAILED — applyManualAnalysis returned nil")
        }
        vm.isReanalyzing = false
    }

    func handleManualReanalysis(timestampMs: Int64) {
        guard let onReanalyzeAt else { return }
        vm.isReanalyzing = true
        manualPickMessage = nil
        Task {
            let newResult = await onReanalyzeAt(timestampMs)
            await MainActor.run { finishManualPreview(newResult, timestampMs: timestampMs) }
        }
    }

    /// Surface a reason instead of failing silently. The two common
    /// rejections are:
    ///   • the position lands in a high-artifact stretch (>10% bad beats inside
    ///     the 400-beat window)
    ///   • the raw RR series isn't available on disk (some older sessions
    ///     were archived without it).
    @MainActor
    private func finishManualPreview(_ newResult: HRVAnalysisResult?, timestampMs: Int64) {
        if let newResult {
            manualResult = newResult
            manualPickMessage = nil
            debugLog("[MorningResultsView] Manual pick OK at \(timestampMs)ms — RMSSD \(String(format: "%.1f", newResult.timeDomain.rmssd))ms")
        } else {
            manualPickMessage = String(localized: "Couldn't analyze that spot — too many irregular beats nearby. Try a calmer point on the chart.", bundle: LanguageManager.appBundle)
            debugLog("[MorningResultsView] Manual pick FAILED at \(timestampMs)ms")
        }
        vm.isReanalyzing = false
    }
}

/// The score delta between the two windows, in display points (raw x10).
@MainActor
private func persistentScoreDiffColumn(autoScore: Double?, yoursScore: Double?) -> some View {
    VStack(spacing: 4) {
        Text(String(localized: "Diff", bundle: LanguageManager.appBundle))
            .font(.caption2.bold())
            .foregroundColor(AppTheme.textSecondary)
        // The difference of the two displayed scores; "—" unless both are shown.
        if let d = shownScoreDifference(autoScore: autoScore, yoursScore: yoursScore) {
            Text(String(format: "%+d", locale: LanguageManager.appLocale, d))
                .font(.title3.bold().monospacedDigit())
                .foregroundColor(d >= 0 ? AppTheme.sage : AppTheme.terracotta)
            Text(String(localized: "Score", bundle: LanguageManager.appBundle))
                .font(.caption2)
                .foregroundColor(AppTheme.textTertiary)
        } else {
            Text(verbatim: "—")
                .font(.title3.bold())
                .foregroundColor(AppTheme.textTertiary)
        }
    }
    .frame(maxWidth: .infinity)
}

/// `yoursScore − autoScore` in display points; nil unless both stored
/// scores are shown (`ScoreVerdict.shownScore`).
private func shownScoreDifference(autoScore: Double?, yoursScore: Double?) -> Int? {
    guard let a = autoScore.flatMap({ ScoreVerdict.shownScore($0 * 10) }),
          let y = yoursScore.flatMap({ ScoreVerdict.shownScore($0 * 10) }) else { return nil }
    return y - a
}

/// One side of the comparison: RMSSD headline plus the window's mean HR.
@MainActor
private func rmssdColumn(titleKey: String.LocalizationValue, from source: HRVAnalysisResult, tint: Color) -> some View {
    comparisonColumn(
        title: String(localized: titleKey, bundle: LanguageManager.appBundle),
        value: String(format: "%.1f", locale: LanguageManager.appLocale, source.timeDomain.rmssd),
        color: tint,
        footnote: source.windowMeanHR.map { String(localized: "\(Int($0.rounded())) bpm", bundle: LanguageManager.appBundle) }
    )
}

/// One column: a label, the RMSSD figure, the "RMSSD" unit, and an
/// optional footnote (mean HR, or the window's classification).
@MainActor
private func comparisonColumn(
    title: String,
    value: String,
    color: Color,
    footnote: String?
) -> some View {
    VStack(spacing: 4) {
        Text(title)
            .font(.caption2.bold())
            .foregroundColor(AppTheme.textSecondary)
        Text(value)
            .font(.title3.bold().monospacedDigit())
            .foregroundColor(color)
        Text(String(localized: "RMSSD", bundle: LanguageManager.appBundle))
            .font(.caption2)
            .foregroundColor(AppTheme.textTertiary)
        if let footnote {
            Text(footnote).font(.caption2).foregroundColor(AppTheme.textTertiary)
        }
    }
    .frame(maxWidth: .infinity)
}

/// The thin rule between comparison columns.
@MainActor
private func comparisonDivider(height: CGFloat) -> some View {
    Rectangle()
        .fill(AppTheme.textTertiary.opacity(0.3))
        .frame(width: 1, height: height)
}
