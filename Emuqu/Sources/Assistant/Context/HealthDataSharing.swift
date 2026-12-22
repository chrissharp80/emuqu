import Foundation

/// How much of the user's data one provider may be given.
///
/// Guideline 5.1.2(vi) bars HealthKit data from use-based data mining,
/// including by third parties, and 5.1.3(i) names HealthKit and Motion &
/// Fitness. A vendor whose terms let it train on what it receives
/// (`ProviderDataUse.mayTrainModels`) is such a third party, so it gets
/// nothing read from Apple Health or Core Motion: no readings, and no text
/// quoting them. It still gets what Emuqu measured itself (strap beats, HRV,
/// GPS) and what Emuqu computed from it (recovery score, load, readiness):
/// the line `CloudSessionPayload` draws for iCloud (5.1.3(ii)).
///
/// Every input a provider-bound request is built from is shaped through this
/// value at the point it is read (`HealthDataShaping`, `FactArchive`,
/// `FactServices`, `AssistantContextSource.currentContext(sharing:)`).
enum HealthDataSharing: Sendable, Hashable {
    /// Everything, Apple Health included: Apple on-device and a hosted
    /// provider that does not train on what it receives.
    case allData
    /// Nothing read from Apple Health or the iPhone's motion sensor.
    case withoutAppleHealth

    /// What `provider` may be given under its vendor's terms.
    static func forProvider(_ provider: ProviderID) -> HealthDataSharing {
        switch provider.dataUse {
        case .notUsedForTraining: .allData
        case .mayTrainModels: .withoutAppleHealth
        }
    }

    var withholdsAppleHealth: Bool {
        self == .withoutAppleHealth
    }

    /// The mark a reply written with this much data in front of the model
    /// carries (`ChatTurn.sensitivity`): a reply written with Apple Health
    /// data never reaches a provider that may train on it. Nil when the reply
    /// was written without it.
    var replyMark: TurnSensitivity? {
        switch self {
        case .allData: .appleHealth
        case .withoutAppleHealth: nil
        }
    }

    /// The age and Comeback status a night's text is written with: those it
    /// was scored with (frozen on its breakdown, else the settings as of that
    /// night, `ScoringConfiguration(for:settings:)`), never today's, so a past
    /// night's findings cannot contradict its score. Under
    /// `.withoutAppleHealth` the age is read on the night from `settings`,
    /// which are that provider's (`HealthDataShaping.settings`), never the
    /// frozen one, which can come from a birthday Apple Health filled in.
    func nightSettings(of session: HRVSession, settings: UserSettings) -> RecoveryScoreCalculator.NightScoringSettings {
        let scored = RecoveryScoreCalculator.ScoringConfiguration(for: session, settings: settings).night
        guard withholdsAppleHealth else { return scored }
        let night = session.endDate ?? session.startDate
        let dated = RecoveryScoreCalculator.ScoringConfiguration(from: settings, night: night).night
        return RecoveryScoreCalculator.NightScoringSettings(isComebackModeActive: scored.isComebackModeActive, userAge: dated.userAge)
    }

    /// Whether text carrying `mark` (`ChatTurn.sensitivity`) may be given to
    /// every provider with this sharing, whichever one asks: under `.allData`
    /// unmarked text and text marked `.appleHealth`, never
    /// `.ambientLocation`, which Apple alone may see; under
    /// `.withoutAppleHealth` unmarked text only.
    func mayRead(_ mark: TurnSensitivity?) -> Bool {
        TurnSensitivity.strictest(mark, replyMark) == replyMark
    }
}
