// The settings a scoring pass takes from its caller, built at the boundary rather than
// read from global state.

import CryptoKit
import Foundation

extension RecoveryScoreCalculator {
    /// Settings the calculator needs from the caller. Built at the boundary
    /// (View / ViewModel / RRCollector) from SettingsManager — never accessed here.
    struct ScoringConfiguration {
        let enableTrainingLoadIntegration: Bool
        let isOnTrainingBreak: Bool
        let enableSleepIntegration: Bool
        let penalizeMissingSleep: Bool
        let userAge: Int?
        /// When true, the recovery score uses the
        /// Comeback weighting (HRV 80% / Sleep 20% / Vitals 0%) instead of
        /// the standard 60/25/15. Vitals are still computed and surfaced
        /// for the breakdown — they just don't contribute weight, because
        /// a returning user's RR/RHR/temp can stay noisy for weeks after
        /// illness or injury and shouldn't penalise the score.
        let isComebackModeActive: Bool
        /// The settings `userAge` and `isComebackModeActive` were read from,
        /// kept so the scorer reads them again on the night being scored
        /// (`onNight`). Nil when the values were given explicitly or frozen
        /// from a breakdown: those stand as given.
        private let datedSettings: DatedSettings?

        /// Build from the current user settings — single source of truth so every
        /// call site doesn't have to repeat the field mapping. Age and
        /// Comeback mode are read as of today here; the scorer reads them
        /// again on the night it scores (`onNight`).
        init(from settings: UserSettings) {
            self.init(from: settings, night: Date())
        }

        /// The user's settings with age and Comeback mode as of `night`.
        init(from settings: UserSettings, night: Date) {
            let dated = DatedSettings(birthday: settings.birthday, comebackModeStartDate: settings.comebackModeStartDate)
            self.init(
                enableTrainingLoadIntegration: settings.enableTrainingLoadIntegration,
                isOnTrainingBreak: settings.isOnTrainingBreak,
                enableSleepIntegration: settings.enableSleepIntegration,
                penalizeMissingSleep: settings.penalizeMissingSleep,
                night: dated.night(night), datedSettings: dated
            )
        }

        /// The configuration for re-scoring `session`: the age and Comeback
        /// status frozen on its breakdown when it has them, otherwise the
        /// user's settings as of the night (its end, else its start). A night
        /// stored without them whose Comeback window was later switched off
        /// reads as off: switching off clears the start date, and nothing
        /// else records it. A frozen breakdown with no age (the iCloud copy
        /// carries only the Comeback status) takes the age from the birthday
        /// as of the night (`frozen`).
        init(for session: HRVSession, settings: UserSettings) {
            let asOfNight = Self(from: settings, night: session.endDate ?? session.startDate)
            self = asOfNight.frozen(session.scoreBreakdown?.scoredWith)
        }

        /// Memberwise initializer (for tests and custom configurations)
        init(
            enableTrainingLoadIntegration: Bool,
            isOnTrainingBreak: Bool,
            enableSleepIntegration: Bool,
            penalizeMissingSleep: Bool,
            userAge: Int?,
            isComebackModeActive: Bool = false
        ) {
            self.init(
                enableTrainingLoadIntegration: enableTrainingLoadIntegration,
                isOnTrainingBreak: isOnTrainingBreak,
                enableSleepIntegration: enableSleepIntegration,
                penalizeMissingSleep: penalizeMissingSleep,
                night: NightScoringSettings(isComebackModeActive: isComebackModeActive, userAge: userAge),
                datedSettings: nil
            )
        }

        private init(
            enableTrainingLoadIntegration: Bool, isOnTrainingBreak: Bool, enableSleepIntegration: Bool,
            penalizeMissingSleep: Bool, night: NightScoringSettings, datedSettings: DatedSettings?
        ) {
            self.enableTrainingLoadIntegration = enableTrainingLoadIntegration
            self.isOnTrainingBreak = isOnTrainingBreak
            self.enableSleepIntegration = enableSleepIntegration
            self.penalizeMissingSleep = penalizeMissingSleep
            self.userAge = night.userAge
            self.isComebackModeActive = night.isComebackModeActive
            self.datedSettings = datedSettings
        }

        /// The age and Comeback status this configuration scores with, as
        /// frozen on the breakdown.
        var night: NightScoringSettings {
            NightScoringSettings(isComebackModeActive: isComebackModeActive, userAge: userAge)
        }

        /// This configuration for the night ending at `date`: age and Comeback
        /// mode read again on that date when they came from the user's
        /// settings, unchanged when they were given or frozen. The scorer
        /// calls it with the night's reference date, so a past night is never
        /// scored with today's age or Comeback status.
        func onNight(_ date: Date) -> ScoringConfiguration {
            guard let datedSettings else { return self }
            return withNight(datedSettings.night(date), datedSettings: datedSettings)
        }

        /// This configuration with `frozen` in place of its age and Comeback
        /// status; unchanged when `frozen` is nil. A frozen status with no age
        /// keeps the age this configuration reads from the birthday, on the
        /// night's date when it reads dated settings (`onNight`), with the
        /// Comeback status held as frozen.
        func frozen(_ frozen: NightScoringSettings?) -> ScoringConfiguration {
            guard let frozen else { return self }
            guard frozen.userAge == nil, var dated = datedSettings else { return withNight(frozen, datedSettings: nil) }
            dated.frozenComeback = frozen.isComebackModeActive
            return withNight(NightScoringSettings(isComebackModeActive: frozen.isComebackModeActive, userAge: userAge), datedSettings: dated)
        }

        private func withNight(_ night: NightScoringSettings, datedSettings: DatedSettings?) -> ScoringConfiguration {
            ScoringConfiguration(
                enableTrainingLoadIntegration: enableTrainingLoadIntegration, isOnTrainingBreak: isOnTrainingBreak,
                enableSleepIntegration: enableSleepIntegration, penalizeMissingSleep: penalizeMissingSleep,
                night: night, datedSettings: datedSettings
            )
        }

        /// The two settings whose effect depends on the date: the birthday
        /// (age) and the day Comeback mode was switched on.
        private struct DatedSettings {
            let birthday: Date?
            let comebackModeStartDate: Date?
            /// A Comeback status frozen on the night, held over the start date.
            var frozenComeback: Bool?

            func night(_ date: Date) -> NightScoringSettings {
                NightScoringSettings(
                    isComebackModeActive: frozenComeback ?? ComebackMode.isActive(startedOn: comebackModeStartDate, on: date, calendar: .current),
                    userAge: birthday.flatMap { MaxHeartRate.age(from: $0, to: date, calendar: .current) }
                )
            }
        }
    }

    /// The settings a night was scored with that change with the calendar:
    /// the user's age (the sleep sub-score's age norms) and whether Comeback
    /// mode covered the night (the Tier 3 weights). Frozen on the breakdown
    /// so a later re-score reads the night's own values.
    struct NightScoringSettings: Codable, Equatable, Sendable {
        let isComebackModeActive: Bool
        let userAge: Int?
    }
}
