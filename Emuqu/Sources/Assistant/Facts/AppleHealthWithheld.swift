import Foundation

/// What a fact answers when the provider it answers may train on what it
/// receives (`HealthDataSharing.withoutAppleHealth`) and the value comes from
/// Apple Health or the iPhone's motion sensor.
///
/// The shaped inputs (`FactArchive`, `FactServices`) are what keep the data
/// out; the key gate here is defense in depth at the registry
/// (`FactResolverRegistry`), so a key whose resolver reads Apple Health
/// answers this even if its inputs were reached another way.
enum AppleHealthWithheld {
    /// Keys answered from Apple Health, wholly or by a live read: HealthKit
    /// activity and heart rate, sleep and vitals (each completed from Apple
    /// Health when the stored copy lacks a field), and Apple Health's VO2max.
    static let keyPrefixes: [String] = [
        "app.healthkit.", "sleep.", "vitals.", "user.profile.vo2_max_trend"
    ]

    /// `app.task` operations that read or import Apple Health workouts.
    static let actionOperations: [String: Set<String>] = [
        "app.task": ["list_health_imports", "import_health_workout"]
    ]

    /// The answer in place of the value, naming `what` was withheld and the
    /// assistants that are given it.
    static func answer(_ what: String) -> FactValue {
        .missing(
            reason: .notSharedWithProvider,
            detail: "\(what) comes from Apple Health or the iPhone's motion sensor. \(appleRule) \(answeringProviders) can answer it"
        )
    }

    /// Why a value is kept from this assistant, in the words it repeats to
    /// the user: Apple's App Review Guidelines 5.1.2(vi) and 5.1.3(i) bar
    /// Apple Health and motion data from use-based data mining, including by
    /// third parties, and this assistant's maker may train AI on its input.
    static let appleRule = """
        Apple's App Store rules (App Review Guidelines 5.1.2 and 5.1.3) do not let an app give Apple Health or motion \
        data to a company that may mine it, and this assistant's maker may train AI on what it receives, so Emuqu is \
        not allowed to send it here. Emuqu has no choice in this.
        """

    /// The system prompt's note for an assistant that is given nothing read
    /// from Apple Health or the iPhone's motion sensor: what it lacks, why,
    /// and what to tell the user (`AssistantSystemPrompt`).
    static var promptNote: String {
        """
        # Data this assistant is not given
        You are not given anything Emuqu read from Apple Health or the iPhone's motion sensor (sleep stages, \
        Apple Watch heart rate and workouts, resting heart rate, blood oxygen, steps and pedometer pace), any \
        figure worked out from them, or older saved data Emuqu cannot trace to its source. \(appleRule) When the \
        user asks for any of it, or it is missing from a value, say so plainly: this is Apple's rule, not a fault \
        in Emuqu, and \(answeringProviders) are given it. Never guess the value.
        """
    }

    /// Whether `key` is withheld under `sharing`.
    static func withholds(key: String, under sharing: HealthDataSharing) -> Bool {
        sharing.withholdsAppleHealth && keyPrefixes.contains(where: key.hasPrefix)
    }

    /// Whether the action `key`'s `operation` is withheld under `sharing`.
    static func withholds(action key: String, operation: String?, under sharing: HealthDataSharing) -> Bool {
        guard sharing.withholdsAppleHealth, let operation else { return false }
        return actionOperations[key]?.contains(operation) == true
    }

    /// The assistants given Apple Health data, by name, in picker order.
    private static var answeringProviders: String {
        ProviderID.allCases.filter { $0.dataUse == .notUsedForTraining }.map(\.displayName).joined(separator: ", ")
    }
}
