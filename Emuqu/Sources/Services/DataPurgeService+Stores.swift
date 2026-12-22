// The services the purge clears, forgets or reads back beyond the ones passed by
// name, handed over by the composition root.

import Foundation

extension DataPurgeService {
    /// The services the purge clears, forgets or reads back beyond the ones
    /// passed by name, handed over by the composition root
    /// (`AppDependencies.purgeStores`). Each is a resolver, not an instance,
    /// so a service is built only when the purge reaches its step, as the
    /// root's own accessors are, and a refused purge builds none. Grouped by
    /// the steps that use them.
    struct Stores {
        /// Holds the app's workout recorder, which `appIsRecording` asks about.
        let recorderBox: @MainActor () -> RecorderBox
        /// Holds the app's recording collector, which `appIsRecording` asks about.
        let collectorBox: @MainActor () -> CollectorBox
        let assistant: Assistant
        let location: Location
        let device: Device

        /// The AI assistant's chat, memory, consent, keys and telemetry.
        struct Assistant {
            let assistantViewModel: @MainActor () -> AssistantViewModel
            let conversationStore: @MainActor () -> ConversationStore
            let userFactsStore: @MainActor () -> UserFactsStore
            let assistantArtifactStore: @MainActor () -> AssistantArtifactStore
            let providerConsentTracker: @MainActor () -> ProviderConsentTracker
            let apiKeyStore: @MainActor () -> APIKeyStore
            let llmCacheTelemetry: @MainActor () -> LLMCacheTelemetry
            let llmRequestAudit: @MainActor () -> LLMRequestAudit
        }

        /// Trails, routes and the location the app holds.
        struct Location {
            let breadcrumbStore: @MainActor () -> BreadcrumbStore
            let breadcrumbRecorder: @MainActor () -> BreadcrumbRecorder
            let activeRouteSession: @MainActor () -> ActiveRouteSession
            let savedRouteStore: @MainActor () -> SavedRouteStore
            let ambientLocationService: @MainActor () -> AmbientLocationService
            let roadGeocodingService: @MainActor () -> RoadGeocodingService
            let weatherService: @MainActor () -> WeatherService
            let surroundingsPOIService: @MainActor () -> SurroundingsPOIService
        }

        /// Everything else on the device: backups, caches, logs and the
        /// morning push.
        struct Device {
            let workoutTrackBackup: @MainActor () -> WorkoutTrackBackup
            let morningNotificationScheduler: @MainActor () -> MorningNotificationScheduler
            let emailContactStore: @MainActor () -> EmailContactStore
            let uiStateCache: @MainActor () -> UIStateCache
            let trainingMetricsCache: @MainActor () -> TrainingMetricsCache
            let heatAcclimationCache: @MainActor () -> HeatAcclimationCache
            let vo2MaxCoordinator: @MainActor () -> VO2MaxCoordinator
            let recoveryScoreFeedbackStore: @MainActor () -> RecoveryScoreFeedbackStore
            let debugLogger: @MainActor () -> DebugLogger
            let crashLogManager: @MainActor () -> CrashLogManager
        }
    }
}
