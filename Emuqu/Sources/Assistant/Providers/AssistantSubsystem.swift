// Which of the app's AI voices produced an utterance.

import Foundation

/// There are multiple AI mouths in the
/// app (chat tab, mid-workout voice triggers, voice-chat overlay,
/// daily Coach Report email). The user needs to know which one is
/// talking — at a glance via UI label, AND audibly when a voice
/// subsystem speaks. Each utterance carries its subsystem so the
/// rendering surface (bubble or TTS) can announce it.
enum AssistantSubsystem: String, Codable, Hashable {
    /// Main conversational chat (Flo tab). The user is actively
    /// talking with the assistant.
    case coach
    /// Mid-workout observational trigger announcements, fired by
    /// WorkoutTriggerEngine and dispatched via WorkoutVoiceCoach.
    /// One-way; the user isn't asking a question, the system is
    /// surfacing an observation.
    case workoutVoiceCoach
    /// Bidirectional voice-chat overlay (Talk button + AirPods).
    /// Same model + history as the chat tab, but the speech path is
    /// the user's only interface.
    case voiceConversation
    /// Daily / Coach Report email content.
    case coachReport

    /// English identity of the subsystem. `ChatBubble` shows it as-is for
    /// Flo (a name, not translated) and a localized chip name for the
    /// others; the voice subsystems speak `voiceAnnouncement`.
    ///
    /// Naming: the main conversational AI is "Flo"; the
    /// mid-workout observational trigger keeps "Coach" so the user
    /// can audibly distinguish them ("Flo here vs Coach here"). The
    /// auto-generated email also goes out as a Flo Report.
    var displayName: String {
        switch self {
        case .coach: "Flo"
        case .workoutVoiceCoach: "Coach"
        case .voiceConversation: "Flo"
        case .coachReport: "Flo Report"
        }
    }

    /// SF Symbol glyph for the subsystem chip.
    var glyph: String {
        switch self {
        case .coach: "sparkles"
        case .workoutVoiceCoach: "figure.run.circle.fill"
        case .voiceConversation: "waveform"
        case .coachReport: "envelope.fill"
        }
    }

    /// Audible self-announcement spoken on the first utterance of each
    /// session by the voice subsystems. Plain English, no honorifics —
    /// the goal is to set the user's expectation of who's about to
    /// talk, not to be cute. Subsequent utterances within the same
    /// session skip the prefix.
    var voiceAnnouncement: String {
        switch self {
        case .coach: String(localized: "Flo here.", bundle: LanguageManager.appBundle)
        case .workoutVoiceCoach: String(localized: "Coach here.", bundle: LanguageManager.appBundle)
        case .voiceConversation: String(localized: "Flo here.", bundle: LanguageManager.appBundle)
        case .coachReport: String(localized: "Flo Report.", bundle: LanguageManager.appBundle)
        }
    }
}
