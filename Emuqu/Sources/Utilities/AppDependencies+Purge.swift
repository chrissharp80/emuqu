import Foundation

// The composition root's half of "Delete All My Data": every store the purge
// clears or reads back, handed over as closures so the purge reads no
// container. `AppDependencies.swift` and the service groups hold the rest of the root.

extension AppDependencies {
    /// What `DataPurgeService.purgeAllUserData` clears and reads back.
    var purgeStores: DataPurgeService.Stores {
        let app = self.app
        return DataPurgeService.Stores(
            recorderBox: { app.recorderBox },
            collectorBox: { app.collectorBox },
            assistant: purgeAssistantStores,
            location: purgeLocationStores,
            device: purgeDeviceStores
        )
    }

    private var purgeAssistantStores: DataPurgeService.Stores.Assistant {
        let (assistant, providers) = (self.assistant, self.providers)
        return DataPurgeService.Stores.Assistant(
            assistantViewModel: { assistant.assistantViewModel },
            conversationStore: { assistant.conversationStore },
            userFactsStore: { assistant.userFactsStore },
            assistantArtifactStore: { assistant.assistantArtifactStore },
            providerConsentTracker: { providers.providerConsentTracker },
            apiKeyStore: { providers.apiKeyStore },
            llmCacheTelemetry: { providers.llmCacheTelemetry },
            llmRequestAudit: { providers.llmRequestAudit }
        )
    }

    private var purgeLocationStores: DataPurgeService.Stores.Location {
        let location = self.location
        return DataPurgeService.Stores.Location(
            breadcrumbStore: { location.breadcrumbStore },
            breadcrumbRecorder: { location.breadcrumbRecorder },
            activeRouteSession: { location.activeRouteSession },
            savedRouteStore: { location.savedRouteStore },
            ambientLocationService: { location.ambientLocationService },
            roadGeocodingService: { location.roadGeocodingService },
            weatherService: { location.weatherService },
            surroundingsPOIService: { location.surroundingsPOIService }
        )
    }

    private var purgeDeviceStores: DataPurgeService.Stores.Device {
        let (app, analysis, services, storage) = (self.app, self.analysis, self.services, self.storage)
        return DataPurgeService.Stores.Device(
            workoutTrackBackup: { storage.workoutTrackBackup },
            morningNotificationScheduler: { services.morningNotificationScheduler },
            emailContactStore: { app.emailContactStore },
            uiStateCache: { storage.uiStateCache },
            trainingMetricsCache: { analysis.trainingMetricsCache },
            heatAcclimationCache: { analysis.heatAcclimationCache },
            vo2MaxCoordinator: { analysis.vo2MaxCoordinator },
            recoveryScoreFeedbackStore: { services.recoveryScoreFeedbackStore },
            debugLogger: { app.debugLogger },
            crashLogManager: { app.crashLogManager }
        )
    }
}
