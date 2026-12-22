// The context providers a workout hands the conversation and
// `LiveWorkoutBroker`: live samples and heart-rate sources.

import CoreMotion
import Foundation
import UIKit

extension WorkoutSessionLifecycle {
    /// start() — installs the AI snapshot/samples providers.
    func installAIContextProviders() {
        installConversationContextProviders()
        installLiveWorkoutSamplesProvider()
    }

    /// Hand the conversation controller a closure that returns the current
    /// factual workout snapshot on each turn. This is what lets the AI
    /// answer "what's my HR?" with the real value rather than guessing.
    /// The snapshot is the one the provider's `sharing` allows: without the
    /// Apple Watch's wrist heart rate or the pedometer's cadence, distance
    /// and pace for a provider not given Apple Health
    /// (`WorkoutAIContext.limited`), and with the max heart rate, zones and
    /// threshold heart rate worked out from the settings that provider sees,
    /// so a birthday Apple Health filled in cannot be read back from them,
    /// and the heart-rate trends from the rows it sees (`LiveHeartRateProfile`).
    ///
    /// The hallucination guard reads the live workout broker, as the chat
    /// does (`MetricsVerifier.verifyReply`), not a context of its own.
    private func installConversationContextProviders() {
        conversation.contextSnapshotProvider = { [weak self] sharing in
            guard let self, let sport = lifecycle.currentSession?.sport else { return nil }
            return aiContext.buildContext(sport: sport)
                .limited(to: sharing, heartRate: ticker.liveHeartRateSources, distance: ticker.liveDistanceSources) {
                    LiveHeartRateProfile.withoutAppleHealth(
                        settings: self.settingsProvider(), rows: self.liveSamples.withoutAppleHealthReadings()
                    )
                }
                .asFactSheet()
        }
    }

    /// The recorder's per-second rows, and which of them the Apple Watch's
    /// wrist heart rate or the pedometer measured.
    private var liveSamples: LiveWorkoutSamples {
        LiveWorkoutSamples(
            rows: capture.workoutSamples, wristHROffsets: Set(capture.wristHROffsets), pedometerOffsets: Set(capture.pedometerOffsets)
        )
    }

    /// Registers a samples provider with
    /// the broker so the AI's `workout.live.timeline` tool can pull
    /// recent correlated HR / elevation / pace / power samples on
    /// demand without us shipping the buffer through the broker every
    /// tick. The provider is `@MainActor`, as `capture.workoutSamples` is:
    /// the broker calls it only from `publish`, on the recorder's main-actor
    /// tick, and hands other threads the answer it kept. Cleared at stop via
    /// broker.clear(). The rows carrying the Apple Watch's wrist heart rate,
    /// and those whose distance or pace the pedometer measured, go with them,
    /// so a provider not given Apple Health is not handed either
    /// (`LiveWorkoutFeed`).
    private func installLiveWorkoutSamplesProvider() {
        services.liveWorkoutBroker.registerSamplesProvider { [weak capture] in
            LiveWorkoutSamples(
                rows: capture?.workoutSamples ?? [], wristHROffsets: Set(capture?.wristHROffsets ?? []),
                pedometerOffsets: Set(capture?.pedometerOffsets ?? [])
            )
        }
    }
}
