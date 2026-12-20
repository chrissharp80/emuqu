import SwiftUI

/// "Why is readiness here?" — pushed when the user taps the Dashboard hero
/// medallion. The medallion is live (drifts during the day with training and
/// fatigue dissipation); this view explains *why* it's at its current value
/// in plain physiological language.
///
/// Layout follows the Joystick playbook: small recap ring at top, one-sentence
/// observation below, then a stack of plain-language signal rows. No charts —
/// the chart story lives on the contributor chips. This is the explanation,
/// not the dashboard.
///
/// Voice: observational, never diagnostic. "Today's run pulled this down" not
/// "you overtrained." Numbers are honest and rounded the way humans talk.
struct ReadinessExplainView: View {
    let readiness: LiveReadiness
    /// Optional jump-off to the morning HRV report. The strip below the
    /// medallion is the primary entry point for the morning view; this is
    /// just a courtesy link from inside the explainer for users who arrived
    /// via the medallion and now want to see where the day started.
    var onViewMorningReport: (() -> Void)?
    /// Shows a link to Load & Trajectory under the signal rows, for a user
    /// whose training load is shown: the dashboard reaches the load screen
    /// through this page.
    var showsLoadLink = false

    /// Nil when the readiness is not a finite number (`ScoreVerdict.shownScore`).
    private var scoreInt: Int? { ScoreVerdict.shownScore(readiness.score) }
    private var verdict: ScoreVerdict { ScoreVerdict(score: readiness.score) }
    private var readinessLabel: String {
        ReadinessScoring.readinessLabel(
            for: RecoveryScoreCalculator.toTenScale(readiness.score), recoveryScore: readiness.morningRecovery, load: readiness.adviceLoad
        )
    }
    /// Through the same check as `scoreInt`: the raw morning score is passed
    /// through unclamped and may be non-finite, which shows as "—".
    private var morningInt: Int? { ScoreVerdict.shownScore(readiness.morningRecovery) }
    private var morningVerdict: ScoreVerdict { ScoreVerdict(score: readiness.morningRecovery) }

    var body: some View {
        ScrollView { stack }
        .background(AppTheme.background.ignoresSafeArea())
        .navigationTitle(Text(String(localized: "Readiness", bundle: LanguageManager.appBundle)))
        .navigationBarTitleDisplayMode(.inline)
    }

    private var stack: some View {
        VStack(alignment: .leading, spacing: 18) {
            heroRecap
            headlineObservation
            signalStack
            if showsLoadLink {
                loadLink
            }
            if onViewMorningReport != nil {
                morningReportLink
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 20)
    }

    // MARK: - Hero recap

    /// The readiness, or "Score unavailable" when it is not a finite number.
    private var heroRingState: ScoreRing.DisplayState {
        guard let scoreInt else {
            return .error(message: String(localized: "Score unavailable", bundle: LanguageManager.appBundle))
        }
        return .default(score: scoreInt, verdict: verdict)
    }

    private var heroRecap: some View {
        HStack(spacing: 16) {
            ScoreRing(state: heroRingState, size: .card, metric: .readiness, spokenWord: ReadinessScoring.displayLabel(readinessLabel))
            VStack(alignment: .leading, spacing: 4) {
                // Readiness's own words, as the Training Readiness card has
                // them; the recovery ladder names the morning score below.
                Text(verbatim: ReadinessScoring.displayLabel(readinessLabel))
                    .scaledFont(size: 22, weight: .semibold)
                    .foregroundStyle(AppTheme.textPrimary)
                Text(String(localized: "Readiness right now", bundle: LanguageManager.appBundle))
                    .scaledFont(size: 14)
                    .foregroundStyle(AppTheme.textTertiary)
            }
            Spacer()
        }
    }

    // MARK: - Headline

    /// One-sentence observation, sourced from the snapshot so the same
    /// language can flow to the loop card under the medallion. The model
    /// already names the day's main event (the workout that pulled it down)
    /// when there is one; this view just renders.
    private var headlineObservation: some View {
        Text(verbatim: readiness.headline)
            .scaledFont(size: 17, weight: .semibold)
            .foregroundStyle(AppTheme.textPrimary)
            .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: - Signal stack

    @ViewBuilder
    private var morningRow: some View {
        row(
            label: String(localized: "This morning", bundle: LanguageManager.appBundle),
            value: morningInt.map { "\($0) · \(morningVerdict.localizedWord)" } ?? "—",
            tint: morningVerdict.color
        )
    }

    private var todayTrainingRow: some View {
        row(
            label: String(localized: "Today's training", bundle: LanguageManager.appBundle),
            value: todayTrainingValue,
            tint: todayTrainingTint
        )
    }

    private var acuteFatigueRow: some View {
        row(
            label: String(localized: "Acute fatigue", bundle: LanguageManager.appBundle),
            value: acuteFatigueValue,
            tint: acuteFatigueTint
        )
    }

    private var loadVsFitnessRow: some View {
        row(
            label: String(localized: "Load vs fitness", bundle: LanguageManager.appBundle),
            value: loadVsFitnessValue,
            tint: loadVsFitnessTint
        )
    }

    private var hoursSinceRow: some View {
        row(
            label: String(localized: "Hours since reading", bundle: LanguageManager.appBundle),
            value: hoursSinceValue,
            tint: AppTheme.textSecondary
        )
    }

    private var signalStack: some View {
        VStack(spacing: 0) {
            morningRow
            divider
            todayTrainingRow
            divider
            acuteFatigueRow
            divider
            loadVsFitnessRow
            divider
            hoursSinceRow
        }
        .padding(.vertical, 4)
        .background(
            RoundedRectangle(cornerRadius: 16)
                .fill(AppTheme.cardBackground)
        )
    }

    private func row(label: String, value: String, tint: Color) -> some View {
        HStack {
            Text(verbatim: label)
                .scaledFont(size: 15)
                .foregroundStyle(AppTheme.textSecondary)
            Spacer()
            Text(verbatim: value)
                .scaledFont(size: 15, weight: .semibold, monospacedDigit: true)
                .foregroundStyle(tint)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private var divider: some View {
        Rectangle()
            .fill(AppTheme.textTertiary.opacity(0.15))
            .frame(height: 0.5)
            .padding(.leading, 16)
    }

    // MARK: - Row values

    private var todayTrainingValue: String {
        if let w = readiness.todayPrimaryWorkout {
            return Self.capitalisingFirst(w.phrase)
        }
        guard let level = todayLoadLevel else { return String(localized: "None yet", bundle: LanguageManager.appBundle) }
        // Load with no single named workout (several short sessions): the
        // band, in the workout phrase's words.
        return Self.capitalisingFirst(WorkoutDescriptorCopy.load(level))
    }

    private static func capitalisingFirst(_ text: String) -> String {
        text.prefix(1).uppercased() + text.dropFirst()
    }

    /// The band of today's rounded load, which the row's word and its tint
    /// both read. Nil with no load.
    private var todayLoadLevel: TrainingLoadBands.Level? {
        let load = readiness.todayTrimp.rounded()
        return load > 0 ? TrainingLoadBands.level(of: load) : nil
    }

    /// Light training is informational; harder training pulls the readiness
    /// number, so the row is coloured accordingly.
    private var todayTrainingTint: Color {
        switch todayLoadLevel {
        case nil: AppTheme.textSecondary
        case .light?: AppTheme.textPrimary
        case .moderate?: AppTheme.wongGood
        case .heavy?: AppTheme.wongCaution
        case .veryHeavy?: AppTheme.wongAttention
        }
    }

    /// Acute fatigue is the decayed sum of recent workout TRIMP. Bucket
    /// against ATL since "high" is contextual to the user's training load.
    private var acuteFatigueValue: String {
        let af = readiness.acuteFatigueLoad
        if af < 10 { return String(localized: "Low", bundle: LanguageManager.appBundle) }
        guard let acr = readiness.acuteChronicRatio else {
            if af < 50 { return String(localized: "Moderate", bundle: LanguageManager.appBundle) }
            return String(localized: "Elevated", bundle: LanguageManager.appBundle)
        }
        switch ACWRBand(ratio: acr) {
        case .belowUsual: return String(localized: "Low — well within fitness", bundle: LanguageManager.appBundle)
        case .maintenance, .inRange: return String(localized: "Moderate", bundle: LanguageManager.appBundle)
        case .aboveUsual, .sharpIncrease: return String(localized: "High — recent load above usual", bundle: LanguageManager.appBundle)
        }
    }

    /// Same cuts as `acuteFatigueValue`.
    private var acuteFatigueTint: Color {
        if readiness.acuteFatigueLoad < 10 { return AppTheme.textPrimary }
        guard let acr = readiness.acuteChronicRatio else {
            return readiness.acuteFatigueLoad < 50 ? AppTheme.textPrimary : AppTheme.wongCaution
        }
        return Self.tint(for: ACWRBand(ratio: acr))
    }

    private static func tint(for band: ACWRBand) -> Color {
        switch band {
        case .belowUsual, .maintenance, .inRange: AppTheme.textPrimary
        case .aboveUsual: AppTheme.wongCaution
        case .sharpIncrease: AppTheme.wongAttention
        }
    }

    private var loadVsFitnessValue: String {
        guard let acr = readiness.acuteChronicRatio else { return String(localized: "Building baseline", bundle: LanguageManager.appBundle) }
        return String(format: "%.2f×", locale: LanguageManager.appLocale, acr)
    }

    private var loadVsFitnessTint: Color {
        guard let acr = readiness.acuteChronicRatio else { return AppTheme.textSecondary }
        return Self.tint(for: ACWRBand(ratio: acr))
    }

    private var hoursSinceValue: String {
        let h = readiness.hoursSinceMorning
        if h < 1 { return String(localized: "Just now", bundle: LanguageManager.appBundle) }
        if h < 24 { return String(localized: "\(Int(h.rounded())) h", bundle: LanguageManager.appBundle) }
        if h < 48 { return String(localized: "Yesterday's reading", bundle: LanguageManager.appBundle) }
        let days = Int(h / 24)
        return String(localized: "\(days) days ago", bundle: LanguageManager.appBundle)
    }

    // MARK: - Morning report link

    private var morningReportLink: some View {
        Button {
            onViewMorningReport?()
        } label: {
            linkLabel(String(localized: "View morning report", bundle: LanguageManager.appBundle))
        }
        .buttonStyle(.plain)
    }

    private var loadLink: some View {
        NavigationLink {
            LoadTrajectoryLoader()
        } label: {
            linkLabel(String(localized: "Load & Trajectory", bundle: LanguageManager.appBundle))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("readiness.loadLink")
    }

    private func linkLabel(_ title: String) -> some View {
        HStack {
            Text(verbatim: title)
                .scaledFont(size: 15, weight: .semibold)
                .foregroundStyle(AppTheme.primary)
            Spacer()
            Image(systemName: "chevron.forward")
                .scaledFont(size: 13, weight: .semibold)
                .foregroundStyle(AppTheme.primary)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .background(
            RoundedRectangle(cornerRadius: 14)
                .fill(AppTheme.primary.opacity(0.08))
        )
    }
}
