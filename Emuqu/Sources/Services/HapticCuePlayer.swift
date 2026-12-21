import AudioToolbox
import UIKit

/// Every haptic the app plays, through one owner of the feedback generators.
///
/// Each generator is built on its first use and kept (`UIFeedbackGenerator`
/// is main-actor isolated), so building the player costs nothing at launch.
/// A generator plays nothing while the app is not active, so the cues that
/// must be felt through a pocket (a started workout, a finished reading, a
/// coach alert) fall back to the system vibration there (`kSystemSoundID_Vibrate` through
/// `AudioServicesPlayAlertSound`, the pairing Apple documents; it does not
/// vibrate while voice chat holds a `.playAndRecord` session). UI
/// cues fire from a touch, in the foreground, and play nothing in the
/// background.
@MainActor
final class HapticCuePlayer {
    enum Cue: Equatable {
        case workoutStarted
        case readingComplete
        case holdBegan
        case holdBlocked
        case holdCompleted
        case holdCancelled
        case stepAdvanced
        /// A workout coach alert; `urgent` for one that preempts the voice
        /// conversation (`WorkoutVoiceCoach`).
        case coachAlert(urgent: Bool)
        /// Voice chat opened and the microphone is live.
        case voiceChatStarted

        /// Whether the cue vibrates when the app is not active.
        var vibratesInBackground: Bool {
            switch self {
            case .workoutStarted, .readingComplete, .coachAlert: true
            case .holdBegan, .holdBlocked, .holdCompleted, .holdCancelled, .stepAdvanced, .voiceChatStarted: false
            }
        }
    }

    /// Gap before the second, heavier thump of a confirmation, so the two
    /// are felt as two.
    static let followUpThumpNanoseconds: UInt64 = 120_000_000

    private lazy var notification = UINotificationFeedbackGenerator()
    private var impacts: [UIImpactFeedbackGenerator.FeedbackStyle: UIImpactFeedbackGenerator] = [:]
    private let isActive: @MainActor () -> Bool
    private let vibrate: @MainActor () -> Void

    /// `isActive` says whether the app is in the foreground, and `vibrate`
    /// plays the system vibration; tests pass stand-ins for both.
    init(
        isActive: @escaping @MainActor () -> Bool = { UIApplication.shared.applicationState == .active },
        vibrate: @escaping @MainActor () -> Void = { AudioServicesPlayAlertSound(kSystemSoundID_Vibrate) }
    ) {
        self.isActive = isActive
        self.vibrate = vibrate
    }

    /// The impact styles whose generators exist, for tests.
    var builtImpactStyles: Set<UIImpactFeedbackGenerator.FeedbackStyle> { Set(impacts.keys) }

    func play(_ cue: Cue) {
        guard isActive() else {
            if cue.vibratesInBackground { vibrate() }
            return
        }
        switch cue {
        case .workoutStarted, .readingComplete: playConfirmation()
        case .holdBlocked: notification.notificationOccurred(.warning)
        case .holdCompleted: notification.notificationOccurred(.success)
        case let .coachAlert(urgent): notification.notificationOccurred(urgent ? .error : .warning)
        case .holdBegan, .voiceChatStarted: impact(.light).impactOccurred()
        case .holdCancelled: impact(.soft).impactOccurred()
        case .stepAdvanced: impact(.medium).impactOccurred()
        }
    }

    /// Ready the generator `cue` uses ahead of it, when the cue is expected
    /// shortly: Apple keeps a prepared generator ready "for a short period of
    /// time", and preparing right before triggering does not help. A hold
    /// that has just begun prepares its completion, for instance.
    func prepare(_ cue: Cue) {
        switch cue {
        case .workoutStarted, .readingComplete, .holdBlocked, .holdCompleted, .coachAlert: notification.prepare()
        case .holdBegan, .voiceChatStarted: impact(.light).prepare()
        case .holdCancelled: impact(.soft).prepare()
        case .stepAdvanced: impact(.medium).prepare()
        }
    }

    /// Success, then a heavy thump felt through a pocket.
    private func playConfirmation() {
        notification.notificationOccurred(.success)
        Task { [weak self] in
            await sleepQuietly(Self.followUpThumpNanoseconds, context: "HapticCuePlayer.followUpThump")
            self?.impact(.heavy).impactOccurred()
        }
    }

    private func impact(_ style: UIImpactFeedbackGenerator.FeedbackStyle) -> UIImpactFeedbackGenerator {
        if let existing = impacts[style] { return existing }
        let made = UIImpactFeedbackGenerator(style: style)
        impacts[style] = made
        return made
    }
}
