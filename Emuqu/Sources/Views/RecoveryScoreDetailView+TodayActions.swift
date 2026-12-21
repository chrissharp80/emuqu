// The recovery-score detail screen's "What to do today": the advice load and
// the good-day or back-off actions it picks.

import Charts
import SwiftUI

extension RecoveryScoreDetailView {
    var whatToDoSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeading(String(localized: "What to do today", bundle: LanguageManager.appBundle))
            actionList
        }
    }

    private var actionList: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(buildActions().prefix(3)), id: \.self) { action in
                actionRow(action)
            }
        }
    }

    private func actionRow(_ action: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "arrow.forward")
                .font(.system(size: dt12, weight: .semibold))
                .foregroundStyle(AppTheme.wongOptimal)
                .padding(.top, 5)
            Text(verbatim: action)
                .font(.system(size: dt14))
                .foregroundStyle(AppTheme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// The shared advice gate's read of the load, so the actions and the
    /// message above them weigh recovery and load as Morning Results does.
    var adviceLoad: TrainingAdviceGate.Assessment {
        TrainingAdviceGate.assess(adviceGateLoad)
    }

    /// The load `adviceLoad` assesses.
    var adviceGateLoad: TrainingAdviceGate.Load? {
        .about(session, live: liveLoad)
    }

    /// Whether this score may be told to train hard, as the Dashboard decides it.
    var hardDayAllowed: Bool {
        TrainingAdviceGate.allowsHardDay(recoveryScore: compositeScore, breakdown: breakdown, load: adviceGateLoad)
    }

    func buildActions() -> [String] {
        let load = adviceLoad
        switch verdict {
        case .excellent:
            guard hardDayAllowed else { return goodDayActions(load: load) }
            return [
                String(localized: "This is a great day to push yourself — your recovery is strong.", bundle: LanguageManager.appBundle),
                String(localized: "If you've got a key session planned, today is the day for it.", bundle: LanguageManager.appBundle),
                String(localized: "Hydrate and fuel well to back up the work.", bundle: LanguageManager.appBundle)
            ]
        case .good:
            return goodDayActions(load: load)
        case .fair, .payAttention, .low, .veryLow:
            return backOffActions()
        }
    }

    /// `.good` composite (or an excellent one the load holds back), but HRV
    /// may still be under baseline — the score's own band (`hrvBand`), as
    /// `hrvExplanation` reads it for "Below your baseline", and never from a
    /// reading the score replaced with the baseline. Handing out "the green
    /// light is there" beside that explanation is a contradiction visible on
    /// one screen; so is handing it out while the load gate says to ease off,
    /// or on a Good score under the well-recovered line the gate asks of a
    /// hard day (`TrainingAdviceGate.allowsPush`).
    ///
    /// With training since the reading still settling, the advice is to let
    /// it absorb, with no lead about a session still to come.
    func goodDayActions(load: TrainingAdviceGate.Assessment) -> [String] {
        let bundle = LanguageManager.appBundle
        let sleep = String(localized: "Keep nightly sleep on schedule; don't waste a good day with a bad night.", bundle: bundle)
        let reason = load.reasonLine(bundle: bundle)
        if load.level != .easier, load.reasons.contains(.trainedSinceReading) { return [reason, sleep].compactMap { $0 } }
        let lead = load.level == .easier
            ? String(localized: "Easy aerobic work is the safe bet today.", bundle: bundle)
            : String(localized: "Normal training is on the table — listen to how the warm-up feels.", bundle: bundle)
        return [lead, goodDayCaveat ?? reason ?? greenLight, sleep].compactMap { $0 }
    }

    private var goodDayCaveat: String? {
        guard hrvBand == .below else { return nil }
        return String(localized: "HRV is under your baseline today, so keep intensity moderate and let tomorrow's reading confirm the trend.", bundle: LanguageManager.appBundle)
    }

    /// For a Good score at or over the well-recovered line.
    private var greenLight: String? {
        guard verdict == .good, TrainingAdviceGate.allowsPush(recoveryScore: compositeScore, load: adviceGateLoad) else { return nil }
        return String(localized: "If you wanted a hard session, the green light is there.", bundle: LanguageManager.appBundle)
    }

    /// Fair and below — progressively firmer advice to ease up.
    func backOffActions() -> [String] {
        switch verdict {
        case .fair:
            return [
                String(localized: "Listen to the second half of the workout, not the first.", bundle: LanguageManager.appBundle),
                String(localized: "Easy aerobic work is the safe bet today.", bundle: LanguageManager.appBundle),
                String(localized: "Get to bed earlier — sleep is the lever you can move tonight.", bundle: LanguageManager.appBundle)
            ]
        case .payAttention:
            return [
                String(localized: "Easy day or full rest — your body is asking for it.", bundle: LanguageManager.appBundle),
                String(localized: "Watch caffeine, alcohol, and stress today; they all compound.", bundle: LanguageManager.appBundle),
                String(localized: "Earlier bedtime tonight helps tomorrow's reading recover.", bundle: LanguageManager.appBundle)
            ]
        default:
            return [
                String(localized: "Take a rest day. Skip intensity.", bundle: LanguageManager.appBundle),
                String(localized: "Hydrate, eat enough, and get to bed early.", bundle: LanguageManager.appBundle),
                String(localized: "If this persists 2+ days, consider what's accumulating — load, illness, life stress.", bundle: LanguageManager.appBundle)
            ]
        }
    }
}
