import Foundation

/// A rolling summary of the turns that fell out of the send window
/// (`ConversationSummaries`), with the strictest mark of what it
/// restates (`ChatTurn.sensitivity`): a summary of replies written with Apple
/// Health data is given only to a provider allowed that data.
struct ConversationSummary: Equatable, Sendable {
    let text: String
    /// The strictest mark of the turns and the earlier summary it was written
    /// from; nil when every provider may read it.
    let sensitivity: TurnSensitivity?

    /// Whether `provider` may be given this summary.
    func maySend(to provider: ProviderID) -> Bool {
        sensitivity?.allows(provider) != false
    }

    /// The text, for a provider that may be given it, else nil.
    func text(for provider: ProviderID) -> String? {
        maySend(to: provider) ? text : nil
    }
}

/// The rolling summaries, one per `HealthDataSharing`
/// (`AssistantViewModel.priorSummaries`). Each is written only by a provider
/// with its sharing and folds only the turns that provider may see
/// (`AssistantViewModel.summarizable`), so a provider that may train on what
/// it receives keeps a summary of its own turns, and one written with Apple
/// Health data never reaches it. Each also moves on by itself
/// (`AssistantViewModel.summarizedThroughTurnIDs`), so a switch of provider
/// stalls neither.
struct ConversationSummaries: Equatable, Sendable {
    private var bySharing: [HealthDataSharing: ConversationSummary] = [:]

    init(_ bySharing: [HealthDataSharing: ConversationSummary] = [:]) {
        self.bySharing = bySharing
    }

    /// The summary kept for providers with `sharing`.
    subscript(sharing: HealthDataSharing) -> ConversationSummary? {
        get { bySharing[sharing] }
        set { bySharing[sharing] = newValue }
    }

    /// The text `provider` is given: the summary for its sharing, when its
    /// mark allows `provider` (`ConversationSummary.text(for:)`).
    func text(for provider: ProviderID) -> String? {
        bySharing[HealthDataSharing.forProvider(provider)]?.text(for: provider)
    }

    var isEmpty: Bool { bySharing.isEmpty }
}
