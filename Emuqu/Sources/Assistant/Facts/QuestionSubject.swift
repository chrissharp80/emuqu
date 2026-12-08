import Foundation

/// What an English question about the user's own data is about, as
/// `QuestionSubjectModel` sorts it. It only helps choose which tool
/// descriptions fit Apple's window; it never answers anything.
///
/// The raw values are the model's outputs, in order. `other` is everything
/// that is not such a question: general knowledge, app help, commands, small
/// talk.
enum QuestionSubject: Int, CaseIterable, Sendable {
    case recoverySubject, hrvSubject, restingHeartRateSubject, sleepSubject, vitalsSubject, workoutsSubject
    case trainingLoadSubject, vo2MaxSubject, trainingAdviceSubject, overviewSubject, otherSubject

    /// How sure the model has to be, both that the question is about the
    /// user's data and which subject it is.
    static let certainty: Float = 0.9

    /// The read tool that answers it; nil for `otherSubject`.
    var readToolName: String? {
        switch self {
        case .recoverySubject: "get_recovery"
        case .hrvSubject: "get_hrv"
        case .restingHeartRateSubject, .vitalsSubject: "get_vitals"
        case .sleepSubject: "get_sleep"
        case .workoutsSubject: "get_workout"
        case .trainingLoadSubject: "get_training_load"
        case .vo2MaxSubject: "get_user"
        case .trainingAdviceSubject, .overviewSubject: "get_today"
        case .otherSubject: nil
        }
    }

    /// The subject the probabilities are sure of, or nil.
    init?(certainIn probabilities: [Float]) {
        guard probabilities.count == Self.allCases.count else { return nil }
        let aboutUserData = 1 - probabilities[Self.otherSubject.rawValue]
        let subjects = Self.allCases.filter { $0 != .otherSubject }
        guard let best = subjects.max(by: { probabilities[$0.rawValue] < probabilities[$1.rawValue] }),
              aboutUserData >= Self.certainty, probabilities[best.rawValue] / aboutUserData >= Self.certainty else { return nil }
        self = best
    }
}

extension ToolRetriever {
    /// `ranked`, with the subject's tool moved to the front when the tools
    /// that fit would leave it out. With no subject, or with that tool already
    /// in, the word ranking stands as it is.
    static func ranked(_ ranked: [ToolSpec], ensuring subject: QuestionSubject?, fits: ([ToolSpec]) -> [ToolSpec]) -> [ToolSpec] {
        guard let name = subject?.readToolName, let tool = ranked.first(where: { $0.name == name }),
              !fits(ranked).contains(where: { $0.name == name }) else { return ranked }
        return [tool] + ranked.filter { $0.name != name }
    }
}
