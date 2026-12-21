// What a scoring pass returns: each factor of the composite and the breakdown that
// carries the score, its tier, its factors and its penalties.

import CryptoKit
import Foundation

extension RecoveryScoreCalculator {
    /// Describes one factor contributing to the composite recovery score
    struct ScoreFactor: Identifiable, Codable {
        let id: UUID
        let label: String
        let detail: String
        let score: Double // 0-100 sub-score
        let weight: Double // 0-1 weight in composite
        let impact: Impact
        /// The numbers `detail` quotes, so the line can be shown in the app
        /// language and temperature unit of the moment
        /// (`displayDetail(temperatureUnit:)`). `detail` keeps the line as
        /// written at scoring time, for older builds and for factors scored
        /// before these were stored. Absent on those factors.
        let facts: ScoreFactorFacts?

        /// The fixed English identifiers `label` holds. Scoring matches on
        /// them (the perceived-readiness blend, the vitals refresh) and copy
        /// translates them, so the writer and every reader use one spelling.
        enum Label {
            static let hrv = "HRV"
            static let sleep = "Sleep"
            static let vitals = "Vitals"
        }

        enum Impact: String, Codable {
            case positive, neutral, negative

            /// An impact a newer build added reads as `.neutral` instead of
            /// failing the breakdown and the session holding it. The session
            /// then reads as newer than this build
            /// (`HRVSession.sourceSchemaVersion`), so the archive refuses a
            /// re-save that would write `.neutral` over it.
            init(from decoder: Decoder) throws {
                let raw = try decoder.singleValueContainer().decode(String.self)
                self = Impact(rawValue: raw) ?? .neutral
            }
        }

        init(
            label: String, detail: String, score: Double, weight: Double, impact: Impact,
            facts: ScoreFactorFacts? = nil
        ) {
            id = Self.identity(for: label)
            self.label = label
            self.detail = detail
            self.score = score
            self.weight = weight
            self.impact = impact
            self.facts = facts
        }

        /// Weighted contribution to the composite
        var contribution: Double {
            score * weight
        }

        /// The factor's identity, derived from its label.
        ///
        /// A fresh `UUID()` per initialiser would make the same factor a
        /// different element on every rebuild: SwiftUI would see the breakdown
        /// list replaced rather than updated, and two breakdowns of identical
        /// numbers would never compare equal. The label is what identifies a
        /// factor — there is one HRV row, one Sleep row, one Vitals row.
        ///
        /// It is a `UUID`, and encoded, so archived sessions with clock-based
        /// identities still decode.
        static func identity(for label: String) -> UUID {
            var bytes = Array(SHA256.hash(data: Data(label.utf8)).prefix(16))
            // Name-based from a SHA-256 digest of the label, with the version-5
            // and RFC 4122 variant bits set so the value is a well-formed UUID.
            // Standard v5 hashes a namespace with SHA-1; stored breakdowns carry
            // these values, so the digest stays SHA-256.
            bytes[6] = (bytes[6] & 0x0F) | 0x50
            bytes[8] = (bytes[8] & 0x3F) | 0x80
            return bytes.withUnsafeBytes { UUID(uuid: $0.loadUnaligned(as: uuid_t.self)) }
        }
    }

    /// Full breakdown of how the composite score was computed
    struct ScoreBreakdown: Codable {
        let compositeScore: Double
        let tier: Int // 1, 2, or 3
        let factors: [ScoreFactor]
        /// One line per deduction, in the language the night was scored in.
        /// Shown through `displayPenalties`, which re-words each line in the
        /// app language.
        let penalties: [String]

        /// Whether the composite carries the flat SpO₂ deduction. Stored rather
        /// than read off `penalties`, whose text is in the scoring language.
        let spo2PenaltyApplied: Bool

        /// Which scoring algorithm produced `compositeScore`.
        ///
        /// Defaults to `ScoringVersion.current` when constructed and to
        /// `ScoringVersion.unversioned` when decoded from a record written
        /// before this field existed — see `ScoringVersion` for why those two
        /// defaults differ, and why that difference is the point.
        var scoringVersion: String = ScoringVersion.current

        /// The night's age and Comeback status the score was computed with,
        /// so a later re-score reads them rather than today's. Nil on a
        /// breakdown stored before it was kept: a re-score of that night reads
        /// them from the settings as of the night (`ScoringConfiguration.onNight`).
        let scoredWith: NightScoringSettings?

        /// How far a display-time refresh moved the factors' weighted sum
        /// after the composite was frozen (`VitalsScoring.breakdownRefreshingVitalsFactor`).
        /// Not stored: it exists only on the refreshed copy, so the gap
        /// between factors and composite stays the one scoring produced.
        var refreshedFactorShift: Double = 0

        private enum CodingKeys: String, CodingKey {
            case compositeScore, tier, factors, penalties, spo2PenaltyApplied, scoringVersion, scoredWith
        }

        /// `spo2PenaltyApplied` left nil is read from `penalties` as records
        /// scored before the flag existed wrote them: in English.
        init(compositeScore: Double, tier: Int, factors: [ScoreFactor], penalties: [String],
             spo2PenaltyApplied: Bool? = nil, scoringVersion: String = ScoringVersion.current,
             scoredWith: NightScoringSettings? = nil) {
            self.compositeScore = compositeScore
            self.tier = tier
            self.factors = factors
            self.penalties = penalties
            self.spo2PenaltyApplied = spo2PenaltyApplied ?? ScoreBreakdownCopy.listsEnglishSpO2Penalty(penalties)
            self.scoringVersion = scoringVersion
            self.scoredWith = scoredWith
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            compositeScore = try c.decode(Double.self, forKey: .compositeScore)
            tier = try c.decode(Int.self, forKey: .tier)
            factors = try c.decode([ScoreFactor].self, forKey: .factors)
            penalties = try c.decode([String].self, forKey: .penalties)
            spo2PenaltyApplied = try c.decodeIfPresent(Bool.self, forKey: .spo2PenaltyApplied)
                ?? ScoreBreakdownCopy.listsEnglishSpO2Penalty(penalties)
            // Absent on records written before the stamp existed. Those scores
            // could be v1 or v2 and the archive cannot tell, so they are
            // labelled unknown rather than assumed current.
            scoringVersion = try c.decodeIfPresent(String.self, forKey: .scoringVersion)
                ?? ScoringVersion.unversioned
            scoredWith = try c.decodeIfPresent(NightScoringSettings.self, forKey: .scoredWith)
        }

        /// Factor-aware advice that calls out what's dragging the score and
        /// what's carrying it, in `NarrativeLanguage`. Computed when read, so
        /// it follows the app language rather than the language of the night.
        var message: String { ScoreBreakdownCopy.message(for: self) }

        /// `penalties` for display, in the app language whichever shipped
        /// language each line was stored in.
        var displayPenalties: [String] { penalties.map(ScoreBreakdownCopy.displayPenalty) }

        /// The gap between the weighted factor average and the composite. A
        /// positive gap means something outside the factors pulled the score down.
        /// A refreshed factor's shift is taken back out: the composite was not
        /// rescored, so the refresh is not a gap (a penalty, or baselines that
        /// moved since the night).
        var gapFromFactors: Double {
            factors.reduce(0.0) { $0 + $1.contribution } - refreshedFactorShift - compositeScore
        }
    }
}
