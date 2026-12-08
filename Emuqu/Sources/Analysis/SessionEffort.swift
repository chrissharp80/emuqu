import Foundation

/// How hard a finished workout was. The one call on it: the summary's chip
/// and sentence, the workout PDF, the daily report and the coach report all
/// read it, so no two name one session differently.
///
/// A session is named for its meaningful hard time, not for the band with
/// the most minutes: warm-up, recoveries and cool-down fill most of an
/// interval session, which is still an interval session (Seiler & Kjerland
/// 2006 sort sessions by their goal for the same reason). The minimum times
/// and shares are product rules; the science register lists them under
/// `session-effort-from-alpha1`.
enum SessionEffort: Equatable, Sendable {
    case easy
    case threshold
    case hard

    /// Seconds of a session in each intensity band.
    struct BandTime: Equatable, Sendable {
        let easy: Int
        let threshold: Int
        let veryHard: Int
        var total: Int { easy + threshold + veryHard }
    }

    /// Very hard time (α1 under 0.50) that makes a session hard: at least
    /// this long and at least this share of the measured time. The share keeps a few hard
    /// minutes in a long ride from naming it.
    static let hardMinimum = (seconds: 300, share: 0.10)
    /// Time above easy (α1 under 0.75) that makes a session a threshold one.
    static let thresholdMinimum = (seconds: 600, share: 0.25)
    /// A band holding this share names the session however short it is.
    static let majorityShare = 0.5

    /// Nil when nothing was measured. An easy session always has more than
    /// half its time easy. A short one named by its majority is hard when
    /// most of that majority was very hard.
    init?(_ time: BandTime) {
        guard time.total > 0 else { return nil }
        guard Self.names(time.threshold + time.veryHard, of: time.total, minimum: Self.thresholdMinimum)
            || Self.names(time.veryHard, of: time.total, minimum: Self.hardMinimum)
        else { self = .easy; return }
        let isHard = time.veryHard > time.threshold || Self.names(time.veryHard, of: time.total, minimum: Self.hardMinimum)
        self = isHard ? .hard : .threshold
    }

    private static func names(_ seconds: Int, of total: Int, minimum: (seconds: Int, share: Double)) -> Bool {
        let share = Double(seconds) / Double(total)
        return share >= majorityShare || (seconds >= minimum.seconds && share >= minimum.share)
    }

    /// Shares of max heart rate that count as very hard and as tempo time in
    /// a session without α1.
    static let hardHeartRateShare = 0.85
    static let tempoHeartRateShare = 0.75

    /// The α1 band the effort is shown as: its colour and its word.
    var band: LiveDFAAnalyzer.Band {
        switch self {
        case .easy: .belowAeT
        case .threshold: .nearAeT
        case .hard: .aboveVT2
        }
    }
}

// MARK: - Reading a workout

extension SessionEffort.BandTime {
    /// The α1 time of `samples`, beat-artifact dips left out.
    init(alpha1 samples: [WorkoutSample]) {
        let bands = Alpha1ReportCards.alpha1BandTotals(samples: samples, shadows: Alpha1ReportCards.ectopicShadows(in: samples))
        self.init(easy: bands.belowAT1, threshold: bands.between, veryHard: bands.aboveAT2)
    }

    /// The heart-rate time of `samples`, timed as α1 is, so one spike or
    /// sprint does not name the session.
    init(heartRate samples: [WorkoutSample], userMaxHR: Int) {
        var seconds = (easy: 0, tempo: 0, hard: 0)
        var previous: Int?
        for sample in samples {
            guard let bpm = sample.heartRate, bpm > 0, userMaxHR > 0 else { continue }
            let dt = Alpha1ReportCards.sampleSeconds(at: sample.offsetSec, previous: previous)
            previous = sample.offsetSec
            let share = Double(bpm) / Double(userMaxHR)
            if share >= SessionEffort.hardHeartRateShare {
                seconds.hard += dt
            } else if share >= SessionEffort.tempoHeartRateShare {
                seconds.tempo += dt
            } else {
                seconds.easy += dt
            }
        }
        self.init(easy: seconds.easy, threshold: seconds.tempo, veryHard: seconds.hard)
    }
}

/// A workout's effort and the signal it was read from.
struct MeasuredEffort: Equatable, Sendable {
    enum Source: Sendable { case alpha1, heartRate }

    let effort: SessionEffort
    let source: Source

    /// α1 when the workout recorded any, else heart rate against max. Nil
    /// when it has neither.
    init?(samples: [WorkoutSample], userMaxHR: Int) {
        if let effort = SessionEffort(.init(alpha1: samples)) {
            self.effort = effort
            source = .alpha1
            return
        }
        guard let effort = SessionEffort(.init(heartRate: samples, userMaxHR: userMaxHR)) else { return nil }
        self.effort = effort
        source = .heartRate
    }

    /// The effort in a word or two, in the app's language: the summary chip's
    /// word for α1; heart rate cannot place a threshold, so it says tempo.
    var label: String {
        let bundle = LanguageManager.appBundle
        switch (effort, source) {
        case (_, .alpha1), (.easy, .heartRate): return effort.band.localizedLabel
        case (.threshold, .heartRate): return String(localized: "Tempo", bundle: bundle)
        case (.hard, .heartRate): return String(localized: "Hard", bundle: bundle)
        }
    }

    /// The coach report's verdict.
    var verdict: String {
        let bundle = LanguageManager.appBundle
        switch (effort, source) {
        case (.easy, _): return String(localized: "Easy aerobic effort", bundle: bundle)
        case (.threshold, .alpha1): return String(localized: "Threshold effort", bundle: bundle)
        case (.threshold, .heartRate): return String(localized: "Tempo effort", bundle: bundle)
        case (.hard, .alpha1): return String(localized: "Very hard effort", bundle: bundle)
        case (.hard, .heartRate): return String(localized: "Hard effort", bundle: bundle)
        }
    }
}
