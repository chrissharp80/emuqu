import Foundation

/// What the hero gauge shows, 0-10: the recovery score, or the ANS readiness
/// of a reading that has none.
enum HeroGauge {
    case recovery(Double)
    case readiness(Double)

    init?(compositeScore: Double?, readiness: Double?) {
        if let compositeScore {
            self = .recovery(compositeScore / 10)
        } else if let readiness {
            self = .readiness(readiness)
        } else {
            return nil
        }
    }

    var score: Double {
        switch self {
        case let .recovery(score), let .readiness(score): score
        }
    }

    var label: String {
        switch self {
        case .recovery: String(localized: "Recovery", bundle: LanguageManager.appBundle)
        case .readiness: String(localized: "Readiness", bundle: LanguageManager.appBundle)
        }
    }
}
