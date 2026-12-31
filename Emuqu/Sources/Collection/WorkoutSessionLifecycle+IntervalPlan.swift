// Loading the workout's interval plan and announcing its steps.

import CoreMotion
import Foundation
import UIKit

extension WorkoutSessionLifecycle {
    /// Load an interval plan if provided. The controller's `onStepChange` hook
    /// pipes each transition into the voice coach as an AI-spoken line so the
    /// user hears "next: 3-minute threshold, Zone 4, go" at the right moment.
    /// `onFinish` tells them the structured block is done — any time after
    /// counts as cool-down.
    @MainActor
    func loadIntervalPlan(_ plan: IntervalPlan?, startAt startDate: Date) {
        guard let plan else {
            intervalController.clear()
            return
        }
        intervalController.onStepChange = { [weak self] step, stepNum, total in
            guard let self else { return }
            Self.announceStep(step, number: stepNum, of: total, on: conversation)
        }
        intervalController.onFinish = { [weak self] in
            guard let self else { return }
            Self.announce(
                on: conversation,
                prompt: "Tell the runner their structured interval block is complete in one brief calm sentence.",
                fallback: IntervalSpokenCue.blockComplete
            )
        }
        intervalController.load(plan: plan, startAt: startDate)
    }

    @MainActor
    private static func announceStep(_ step: IntervalStep, number: Int, of total: Int, on conversation: VoiceConversationController) {
        let line = IntervalSpokenCue.step(step, number: number, of: total)
        announce(
            on: conversation,
            prompt: "Announce this interval step in one short, calm sentence for a runner wearing AirPods, no more than 15 words, keep it conversational: \(line)",
            fallback: line
        )
    }

    /// An AI-worded interval call, or the scripted one when the AI can't be
    /// asked (Flo off, its notice not accepted, no consent for the provider),
    /// fails, replies with nothing, or has said nothing a few seconds in, so
    /// interval calls are never silent. The conversation decides which, when
    /// the call comes up (`speakAIResponse(toPrompt:fallback:)`).
    @MainActor
    private static func announce(on conversation: VoiceConversationController, prompt: String, fallback: String) {
        conversation.speakAIResponse(toPrompt: prompt, fallback: fallback)
    }
}
