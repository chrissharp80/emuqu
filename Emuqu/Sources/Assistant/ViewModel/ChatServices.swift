/// The services the chat view model and its router and tool runner read,
/// and nothing else.
///
/// The view model is handed one at construction; its router and tool runner
/// read through `owner.services`. Each accessor resolves on use, as the
/// container's do, and a test substitutes one by building the view model
/// from a container with that override set.
struct ChatServices: Sendable {
    private let container: AppDependencies

    init(_ container: AppDependencies) { self.container = container }

    /// The moment a tool result the view model returns is stamped with.
    var now: Date { container.app.now }

    /// The services a fact registry this view model builds is handed, for a
    /// provider with `sharing`.
    func facts(sharing: HealthDataSharing) -> FactServices { FactServices(container, sharing: sharing) }

    /// The fact services for what the app does on the device without a
    /// provider: spoken requests and the turn's email ledger.
    var onDeviceFacts: FactServices { facts(sharing: .allData) }

    /// The services the system prompt this view model sends is composed from.
    var prompt: PromptServices { PromptServices(container) }

    var analysisSummaryCache: AnalysisSummaryCache { container.assistant.analysisSummaryCache }
    var apiKeyStore: APIKeyStore { container.providers.apiKeyStore }
    @MainActor
    var appleToolDispatcher: AppleToolDispatcher { container.providers.appleToolDispatcher }
    var assistantContextSource: AssistantContextSource { container.assistant.assistantContextSource }
    var conversationStore: ConversationStore { container.assistant.conversationStore }
    var featureFlags: FeatureFlags { container.app.featureFlags }
    var keyboardPerfSignpost: KeyboardPerfSignpost { container.app.keyboardPerfSignpost }
    var liveWorkoutBroker: LiveWorkoutBroker { container.assistant.liveWorkoutBroker }
    @MainActor
    var llmCacheTelemetry: LLMCacheTelemetry { container.providers.llmCacheTelemetry }
    @MainActor
    var llmRequestAudit: LLMRequestAudit { container.providers.llmRequestAudit }
    @MainActor
    var providerConsentTracker: ProviderConsentTracker { container.providers.providerConsentTracker }
    @MainActor
    var providerRegistry: ProviderRegistry { container.providers.providerRegistry }
    var sessionArchive: SessionArchive { container.storage.sessionArchive }
    var settingsManager: SettingsManager { container.app.settingsManager }
    @MainActor
    var smartProviderRouter: SmartProviderRouter { container.providers.smartProviderRouter }
    @MainActor
    var trainingMetricsCache: TrainingMetricsCache { container.analysis.trainingMetricsCache }
    var userFactsStore: UserFactsStore { container.assistant.userFactsStore }
    @MainActor
    var webSearchService: WebSearchService { container.providers.webSearchService }
    /// The values the metrics verifier checks a reply against: the live
    /// workout broker and the app state, the same ones voice checks, as a
    /// provider with `sharing` may see them.
    @MainActor
    func verifiedAppState(sharing: HealthDataSharing) -> MetricsVerifier.AppState {
        MetricsVerifier.AppState(
            settings: settingsManager.settings, trainingMetricsCache: trainingMetricsCache, archive: sessionArchive,
            now: container.app.now, sharing: sharing, liveWorkout: LiveWorkoutFeed(container, sharing: sharing).snapshot()
        )
    }
    @MainActor
    var voiceConversationController: VoiceConversationController { container.assistant.voiceConversationController }
}
