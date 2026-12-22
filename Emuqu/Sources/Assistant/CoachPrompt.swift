import Foundation

/// The prompt for one of the coach's AI-worded lines (an interval call, the
/// post-workout heart-rate recovery line), worded when the provider it goes
/// to is known: a prompt that quotes a figure from Apple Health quotes it
/// only to a provider given it (`HealthDataSharing`).
struct CoachPrompt: Sendable {
    private let wording: @Sendable (HealthDataSharing) -> String?

    /// A prompt that quotes nothing read from Apple Health or the motion
    /// sensor, the same for every provider.
    init(_ text: String) {
        wording = { _ in text }
    }

    /// A prompt worded for each sharing; nil for a sharing it has nothing to
    /// say under, when the scripted fallback is said instead.
    init(wordedFor wording: @escaping @Sendable (HealthDataSharing) -> String?) {
        self.wording = wording
    }

    /// The prompt for a provider with `sharing`, or nil.
    func text(for sharing: HealthDataSharing) -> String? {
        wording(sharing)
    }
}
