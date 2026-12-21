// The errors a provider call ends with, and the message the chat shows for each.

import Foundation

enum AIProviderError: LocalizedError {
    case missingKey(ProviderID)
    case unsupportedOS(required: String)
    case guardrailViolation
    case rateLimited
    /// Apple's on-device model rate limited the app and takes no request
    /// before `until` (`AppleModelPause`).
    case applePaused(until: Date)
    case authFailed
    case network(String)
    case invalidResponse(String)
    case modelUnavailable(String)
    /// The provider turned the request down because the API key's
    /// account has no credit left (see `ProviderAccountReply`).
    case outOfCredit(ProviderID)
    case cancelled
    case unknown(String)
    /// A cloud provider's safety system stopped the reply: Gemini's safety
    /// finish reasons, the OpenAI-compatible `content_filter`, Anthropic's
    /// `refusal`. `reason` is the vendor's stop reason, kept for the log.
    /// Like Apple's guardrail, it is shown as it is and never handed to
    /// another provider.
    case blockedReply(provider: ProviderID, reason: String)
    /// The provider has no data-sharing consent at the moment a request
    /// was about to leave: the user withdrew it during the turn, or it was
    /// never given. Nothing was sent, and no other provider is tried.
    case consentWithdrawn(ProviderID)
    /// Apple Intelligence asked for `web_search` before any of its reply was
    /// shown, and the turn may move to a consented cloud model that can
    /// search (`AppleToolDispatcher`). The chat runs the turn on that model
    /// (`AssistantTurnRouter.escalateForWebSearch`) instead of handing it to
    /// the failure fallback chain, so it is not `isFallbackable`.
    case needsWebSearch

    /// True when this error came from Apple Intelligence's safety
    /// filter. A refusal is shown to the user as it is and never re-sent
    /// to another provider: the Foundation Models acceptable-use terms
    /// forbid circumventing the framework's guardrails. Currently only
    /// `.guardrailViolation` qualifies.
    var isAppleGuardrail: Bool {
        if case .guardrailViolation = self { return true }
        return false
    }

    /// True for a cloud vendor's safety stop (`.blockedReply`). The
    /// fallback chain stops on it instead of trying the next vendor.
    var isBlockedReply: Bool {
        if case .blockedReply = self { return true }
        return false
    }

    /// True when this error is something the user can
    /// reasonably expect another provider to handle. Auth / credit /
    /// rate-limit / model-not-found / network failures all qualify
    /// (the issue is with the provider, not the request). Cancellation,
    /// guardrail violations and blocked replies don't (cancellation is
    /// intentional; a safety refusal, Apple's or a cloud vendor's, stands
    /// and is not routed around). Used by the
    /// generic fallback chain in `AssistantViewModel.send`.
    var isFallbackable: Bool {
        switch self {
        case .missingKey, .authFailed, .rateLimited, .applePaused, .network, .modelUnavailable, .outOfCredit:
            return true
        case .invalidResponse, .unsupportedOS, .unknown:
            // These could go either way; treat as fallbackable so
            // a single provider misconfiguration doesn't dead-end
            // the chat. If the same error comes back from all
            // fallbacks, the user sees the original.
            return true
        case .guardrailViolation, .blockedReply, .cancelled, .consentWithdrawn, .needsWebSearch:
            return false
        }
    }

    /// What Flo says when Apple's model has paused the app: when to ask
    /// again, and how to avoid the pause.
    static func applePausedMessage(until: Date) -> String {
        let time = until.formatted(date: .omitted, time: .shortened)
        return String(
            localized: "Apple has paused its on-device model for Flo until \(time). With the phone locked or a workout running, Apple limits how many questions it answers in a row. Ask again then, keep the screen on, or add your own AI key in Settings → Flo.",
            bundle: LanguageManager.appBundle
        )
    }

    private static var guardrailMessage: String {
        String(
            localized: "Apple Intelligence declined to answer this. Try asking it another way.",
            bundle: LanguageManager.appBundle
        )
    }

    var errorDescription: String? {
        let bundle = LanguageManager.appBundle
        return switch self {
        case let .missingKey(p): String(localized: "No \(p.vendorName) API key set. Add one in Settings → Flo.", bundle: bundle)
        case let .unsupportedOS(req): String(localized: "This model requires \(req).", bundle: bundle)
        case .guardrailViolation: Self.guardrailMessage
        case .rateLimited: String(localized: "Rate limited. Wait a moment and try again.", bundle: bundle)
        case let .applePaused(until): Self.applePausedMessage(until: until)
        case .authFailed: String(localized: "Authentication failed. Check your API key in Settings → Flo.", bundle: bundle)
        case let .network(msg): String(localized: "Network error: \(msg)", bundle: bundle)
        case let .invalidResponse(msg): Self.vendorText(msg) { String(localized: "Unexpected response: \(msg)", bundle: bundle) }
        case let .modelUnavailable(msg): Self.vendorText(msg) { msg }
        case let .outOfCredit(p): Self.outOfCreditMessage(p)
        case .cancelled: String(localized: "Request cancelled.", bundle: bundle)
        case let .blockedReply(provider, _):
            String(localized: "\(provider.displayName) declined to answer this. Try asking it another way.", bundle: bundle)
        case let .unknown(msg): Self.vendorText(msg) { msg }
        case let .consentWithdrawn(provider):
            String(localized: "Sharing with \(provider.displayName) is off, so nothing more was sent to it.", bundle: bundle)
        case .needsWebSearch: String(localized: "Apple Intelligence couldn't answer that. Try again, or ask it another way.", bundle: bundle)
        }
    }

    private static func outOfCreditMessage(_ provider: ProviderID) -> String {
        String(
            localized: "\(provider.vendorName) declined the request because this API key has no credit left. Check the account, then try again.",
            bundle: LanguageManager.appBundle
        )
    }

    /// Text that came from the provider is shown as it is, unless it
    /// points the user at a purchase ("add funds", a billing page); that
    /// is replaced by a neutral sentence so the app never directs the
    /// user to an outside payment (App Store guideline 3.1.1).
    private static func vendorText(_ raw: String, shown: () -> String) -> String {
        guard ProviderAccountReply.carriesPurchasePrompt(raw) else { return shown() }
        return String(
            localized: "The AI provider declined the request because of this API key's account. Check the account, then try again.",
            bundle: LanguageManager.appBundle
        )
    }
}
