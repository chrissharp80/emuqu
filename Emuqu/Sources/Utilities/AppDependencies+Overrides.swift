// The test substitutes a container carries: one lock-guarded box of optional
// services that every group's accessor checks before the app's own instance.

import Foundation
import os
import SwiftUI

extension AppDependencies {
    /// Test substitutes for the services the groups resolve. The values sit behind a lock so
    /// a test can install one from any isolation and the accessors stay
    /// `Sendable` without an unchecked conformance.
    final class Overrides: Sendable {
        private struct Values: Sendable {
            var clock: (@Sendable () -> Date)?
            var alpha1StatsCache: Alpha1StatsCache?
            var crashLogManager: CrashLogManager?
            var debugLogger: DebugLogger?
            var emailContactStore: EmailContactStore?
            var featureFlags: FeatureFlags?
            var globalKeyboardDismissal: GlobalKeyboardDismissal?
            var keyboardPerfSignpost: KeyboardPerfSignpost?
            var launchCoordinator: LaunchCoordinator?
            var organizedZonesCache: OrganizedZonesCache?
            var recorderBox: RecorderBox?
            var collectorBox: CollectorBox?
            var settingsManager: SettingsManager?
            var systemDiagnosticsManager: SystemDiagnosticsManager?
            var beatConsistencyPriorsCache: BeatConsistencyPriorsCache?
            var heatAcclimationCache: HeatAcclimationCache?
            var vo2MaxCoordinator: VO2MaxCoordinator?
            var trainingMetricsCache: TrainingMetricsCache?
            var analysisSummaryCache: AnalysisSummaryCache?
            var assistantArtifactStore: AssistantArtifactStore?
            var assistantContextSource: AssistantContextSource?
            var derivedAssistantContextSource: AssistantContextSource?
            var assistantEmailBridge: AssistantEmailBridge?
            var assistantInbox: AssistantInbox?
            var assistantViewModel: AssistantViewModel?
            var conversationStore: ConversationStore?
            var liveHRVBroker: LiveHRVBroker?
            var liveWorkoutBroker: LiveWorkoutBroker?
            var userFactsStore: UserFactsStore?
            var voiceConversationController: VoiceConversationController?
            var backgroundAudioManager: BackgroundAudioManager?
            var startCueSpeaker: StartCueSpeaker?
            var concept2Manager: Concept2Manager?
            var footPodManager: FootPodManager?
            var healthKitManager: HealthKitManager?
            var workoutStartLatencyTracker: WorkoutStartLatencyTracker?
            var zwiftPeripheralBroadcaster: ZwiftPeripheralBroadcaster?
            var baselineTracker: BaselineTracker?
            var archiveSignal: ArchiveSignal?
            var sessionScoring: SessionScoringContext?
            var sessionReanalysis: SessionReanalysisCoordinator?
            var activeRouteSession: ActiveRouteSession?
            var ambientLocationService: AmbientLocationService?
            var breadcrumbRecorder: BreadcrumbRecorder?
            var breadcrumbStore: BreadcrumbStore?
            var roadGeocodingService: RoadGeocodingService?
            var roadGraphService: RoadGraphService?
            var savedRouteStore: SavedRouteStore?
            var surroundingsPOIService: SurroundingsPOIService?
            var trailDiscoveryService: TrailDiscoveryService?
            var weatherService: WeatherService?
            var apiKeyStore: APIKeyStore?
            var appleToolDispatcher: AppleToolDispatcher?
            var capabilityClassifier: CapabilityClassifier?
            var llmCacheTelemetry: LLMCacheTelemetry?
            var llmRequestAudit: LLMRequestAudit?
            var providerConsentTracker: ProviderConsentTracker?
            var providerRegistry: ProviderRegistry?
            var appleIntelligenceStatus: AppleIntelligenceStatus?
            var smartProviderRouter: SmartProviderRouter?
            var webSearchService: WebSearchService?
            var whisperKitSTTBridge: WhisperKitSTTBridge?
            var audioSessionCoordinator: AudioSessionCoordinator?
            var languageManager: LanguageManager?
            var morningNotificationScheduler: MorningNotificationScheduler?
            var powerStatePolicy: PowerStatePolicy?
            var hapticCuePlayer: HapticCuePlayer?
            var screenWake: ScreenWakeController?
            var preScorePromptTelemetry: PreScorePromptTelemetry?
            var recoveryScoreFeedbackStore: RecoveryScoreFeedbackStore?
            var storeKitManager: StoreKitManager?
            var validationTelemetry: ValidationTelemetry?
            var watchConnectivityBridge: WatchConnectivityBridge?
            var cloudKitSettingsSync: CloudKitSettingsSync?
            var cloudKitSyncManager: CloudKitSyncManager?
            var derivedCloudKitSyncManager: CloudKitSyncManager?
            var encryptionManager: EncryptionManager?
            var sessionArchive: SessionArchive?
            var uiStateCache: UIStateCache?
            var workoutTrackBackup: WorkoutTrackBackup?
        }

        private let values = OSAllocatedUnfairLock(initialState: Values())

        var clock: (@Sendable () -> Date)? {
            get { values.withLock { $0.clock } }
            set { values.withLock { $0.clock = newValue } }
        }
        var alpha1StatsCache: Alpha1StatsCache? {
            get { values.withLock { $0.alpha1StatsCache } }
            set { values.withLock { $0.alpha1StatsCache = newValue } }
        }
        var crashLogManager: CrashLogManager? {
            get { values.withLock { $0.crashLogManager } }
            set { values.withLock { $0.crashLogManager = newValue } }
        }
        var debugLogger: DebugLogger? {
            get { values.withLock { $0.debugLogger } }
            set { values.withLock { $0.debugLogger = newValue } }
        }
        var emailContactStore: EmailContactStore? {
            get { values.withLock { $0.emailContactStore } }
            set { values.withLock { $0.emailContactStore = newValue } }
        }
        var featureFlags: FeatureFlags? {
            get { values.withLock { $0.featureFlags } }
            set { values.withLock { $0.featureFlags = newValue } }
        }
        var globalKeyboardDismissal: GlobalKeyboardDismissal? {
            get { values.withLock { $0.globalKeyboardDismissal } }
            set { values.withLock { $0.globalKeyboardDismissal = newValue } }
        }
        var keyboardPerfSignpost: KeyboardPerfSignpost? {
            get { values.withLock { $0.keyboardPerfSignpost } }
            set { values.withLock { $0.keyboardPerfSignpost = newValue } }
        }
        var launchCoordinator: LaunchCoordinator? {
            get { values.withLock { $0.launchCoordinator } }
            set { values.withLock { $0.launchCoordinator = newValue } }
        }
        var organizedZonesCache: OrganizedZonesCache? {
            get { values.withLock { $0.organizedZonesCache } }
            set { values.withLock { $0.organizedZonesCache = newValue } }
        }
        var recorderBox: RecorderBox? {
            get { values.withLock { $0.recorderBox } }
            set { values.withLock { $0.recorderBox = newValue } }
        }
        var collectorBox: CollectorBox? {
            get { values.withLock { $0.collectorBox } }
            set { values.withLock { $0.collectorBox = newValue } }
        }
        var settingsManager: SettingsManager? {
            get { values.withLock { $0.settingsManager } }
            set { values.withLock { $0.settingsManager = newValue } }
        }
        var systemDiagnosticsManager: SystemDiagnosticsManager? {
            get { values.withLock { $0.systemDiagnosticsManager } }
            set { values.withLock { $0.systemDiagnosticsManager = newValue } }
        }
        var beatConsistencyPriorsCache: BeatConsistencyPriorsCache? {
            get { values.withLock { $0.beatConsistencyPriorsCache } }
            set { values.withLock { $0.beatConsistencyPriorsCache = newValue } }
        }
        var heatAcclimationCache: HeatAcclimationCache? {
            get { values.withLock { $0.heatAcclimationCache } }
            set { values.withLock { $0.heatAcclimationCache = newValue } }
        }
        var vo2MaxCoordinator: VO2MaxCoordinator? {
            get { values.withLock { $0.vo2MaxCoordinator } }
            set { values.withLock { $0.vo2MaxCoordinator = newValue } }
        }
        var trainingMetricsCache: TrainingMetricsCache? {
            get { values.withLock { $0.trainingMetricsCache } }
            set { values.withLock { $0.trainingMetricsCache = newValue } }
        }
        var analysisSummaryCache: AnalysisSummaryCache? {
            get { values.withLock { $0.analysisSummaryCache } }
            set { values.withLock { $0.analysisSummaryCache = newValue } }
        }
        var assistantArtifactStore: AssistantArtifactStore? {
            get { values.withLock { $0.assistantArtifactStore } }
            set { values.withLock { $0.assistantArtifactStore = newValue } }
        }
        var assistantContextSource: AssistantContextSource? {
            get { values.withLock { $0.assistantContextSource } }
            set { values.withLock { $0.assistantContextSource = newValue } }
        }
        /// The context source built over this container, built by `build` once.
        func derivedAssistantContextSource(_ build: @Sendable () -> AssistantContextSource) -> AssistantContextSource {
            values.withLock { values in
                let derived = values.derivedAssistantContextSource ?? build()
                values.derivedAssistantContextSource = derived
                return derived
            }
        }
        var assistantEmailBridge: AssistantEmailBridge? {
            get { values.withLock { $0.assistantEmailBridge } }
            set { values.withLock { $0.assistantEmailBridge = newValue } }
        }
        var assistantInbox: AssistantInbox? {
            get { values.withLock { $0.assistantInbox } }
            set { values.withLock { $0.assistantInbox = newValue } }
        }
        var assistantViewModel: AssistantViewModel? {
            get { values.withLock { $0.assistantViewModel } }
            set { values.withLock { $0.assistantViewModel = newValue } }
        }
        var conversationStore: ConversationStore? {
            get { values.withLock { $0.conversationStore } }
            set { values.withLock { $0.conversationStore = newValue } }
        }
        var liveHRVBroker: LiveHRVBroker? {
            get { values.withLock { $0.liveHRVBroker } }
            set { values.withLock { $0.liveHRVBroker = newValue } }
        }
        var liveWorkoutBroker: LiveWorkoutBroker? {
            get { values.withLock { $0.liveWorkoutBroker } }
            set { values.withLock { $0.liveWorkoutBroker = newValue } }
        }
        var userFactsStore: UserFactsStore? {
            get { values.withLock { $0.userFactsStore } }
            set { values.withLock { $0.userFactsStore = newValue } }
        }
        var voiceConversationController: VoiceConversationController? {
            get { values.withLock { $0.voiceConversationController } }
            set { values.withLock { $0.voiceConversationController = newValue } }
        }
        var backgroundAudioManager: BackgroundAudioManager? {
            get { values.withLock { $0.backgroundAudioManager } }
            set { values.withLock { $0.backgroundAudioManager = newValue } }
        }
        var startCueSpeaker: StartCueSpeaker? {
            get { values.withLock { $0.startCueSpeaker } }
            set { values.withLock { $0.startCueSpeaker = newValue } }
        }
        var concept2Manager: Concept2Manager? {
            get { values.withLock { $0.concept2Manager } }
            set { values.withLock { $0.concept2Manager = newValue } }
        }
        var footPodManager: FootPodManager? {
            get { values.withLock { $0.footPodManager } }
            set { values.withLock { $0.footPodManager = newValue } }
        }
        var healthKitManager: HealthKitManager? {
            get { values.withLock { $0.healthKitManager } }
            set { values.withLock { $0.healthKitManager = newValue } }
        }
        var workoutStartLatencyTracker: WorkoutStartLatencyTracker? {
            get { values.withLock { $0.workoutStartLatencyTracker } }
            set { values.withLock { $0.workoutStartLatencyTracker = newValue } }
        }
        var zwiftPeripheralBroadcaster: ZwiftPeripheralBroadcaster? {
            get { values.withLock { $0.zwiftPeripheralBroadcaster } }
            set { values.withLock { $0.zwiftPeripheralBroadcaster = newValue } }
        }
        var baselineTracker: BaselineTracker? {
            get { values.withLock { $0.baselineTracker } }
            set { values.withLock { $0.baselineTracker = newValue } }
        }
        var archiveSignal: ArchiveSignal? {
            get { values.withLock { $0.archiveSignal } }
            set { values.withLock { $0.archiveSignal = newValue } }
        }
        var sessionScoring: SessionScoringContext? {
            get { values.withLock { $0.sessionScoring } }
            set { values.withLock { $0.sessionScoring = newValue } }
        }
        var sessionReanalysis: SessionReanalysisCoordinator? {
            get { values.withLock { $0.sessionReanalysis } }
            set { values.withLock { $0.sessionReanalysis = newValue } }
        }
        var activeRouteSession: ActiveRouteSession? {
            get { values.withLock { $0.activeRouteSession } }
            set { values.withLock { $0.activeRouteSession = newValue } }
        }
        var ambientLocationService: AmbientLocationService? {
            get { values.withLock { $0.ambientLocationService } }
            set { values.withLock { $0.ambientLocationService = newValue } }
        }
        var breadcrumbRecorder: BreadcrumbRecorder? {
            get { values.withLock { $0.breadcrumbRecorder } }
            set { values.withLock { $0.breadcrumbRecorder = newValue } }
        }
        var breadcrumbStore: BreadcrumbStore? {
            get { values.withLock { $0.breadcrumbStore } }
            set { values.withLock { $0.breadcrumbStore = newValue } }
        }
        var roadGeocodingService: RoadGeocodingService? {
            get { values.withLock { $0.roadGeocodingService } }
            set { values.withLock { $0.roadGeocodingService = newValue } }
        }
        var roadGraphService: RoadGraphService? {
            get { values.withLock { $0.roadGraphService } }
            set { values.withLock { $0.roadGraphService = newValue } }
        }
        var savedRouteStore: SavedRouteStore? {
            get { values.withLock { $0.savedRouteStore } }
            set { values.withLock { $0.savedRouteStore = newValue } }
        }
        var surroundingsPOIService: SurroundingsPOIService? {
            get { values.withLock { $0.surroundingsPOIService } }
            set { values.withLock { $0.surroundingsPOIService = newValue } }
        }
        var trailDiscoveryService: TrailDiscoveryService? {
            get { values.withLock { $0.trailDiscoveryService } }
            set { values.withLock { $0.trailDiscoveryService = newValue } }
        }
        var weatherService: WeatherService? {
            get { values.withLock { $0.weatherService } }
            set { values.withLock { $0.weatherService = newValue } }
        }
        var apiKeyStore: APIKeyStore? {
            get { values.withLock { $0.apiKeyStore } }
            set { values.withLock { $0.apiKeyStore = newValue } }
        }
        var appleToolDispatcher: AppleToolDispatcher? {
            get { values.withLock { $0.appleToolDispatcher } }
            set { values.withLock { $0.appleToolDispatcher = newValue } }
        }
        var capabilityClassifier: CapabilityClassifier? {
            get { values.withLock { $0.capabilityClassifier } }
            set { values.withLock { $0.capabilityClassifier = newValue } }
        }
        var llmCacheTelemetry: LLMCacheTelemetry? {
            get { values.withLock { $0.llmCacheTelemetry } }
            set { values.withLock { $0.llmCacheTelemetry = newValue } }
        }
        var llmRequestAudit: LLMRequestAudit? {
            get { values.withLock { $0.llmRequestAudit } }
            set { values.withLock { $0.llmRequestAudit = newValue } }
        }
        var providerConsentTracker: ProviderConsentTracker? {
            get { values.withLock { $0.providerConsentTracker } }
            set { values.withLock { $0.providerConsentTracker = newValue } }
        }
        var providerRegistry: ProviderRegistry? {
            get { values.withLock { $0.providerRegistry } }
            set { values.withLock { $0.providerRegistry = newValue } }
        }
        var appleIntelligenceStatus: AppleIntelligenceStatus? {
            get { values.withLock { $0.appleIntelligenceStatus } }
            set { values.withLock { $0.appleIntelligenceStatus = newValue } }
        }
        var smartProviderRouter: SmartProviderRouter? {
            get { values.withLock { $0.smartProviderRouter } }
            set { values.withLock { $0.smartProviderRouter = newValue } }
        }
        var webSearchService: WebSearchService? {
            get { values.withLock { $0.webSearchService } }
            set { values.withLock { $0.webSearchService = newValue } }
        }
        var whisperKitSTTBridge: WhisperKitSTTBridge? {
            get { values.withLock { $0.whisperKitSTTBridge } }
            set { values.withLock { $0.whisperKitSTTBridge = newValue } }
        }
        var audioSessionCoordinator: AudioSessionCoordinator? {
            get { values.withLock { $0.audioSessionCoordinator } }
            set { values.withLock { $0.audioSessionCoordinator = newValue } }
        }
        var languageManager: LanguageManager? {
            get { values.withLock { $0.languageManager } }
            set { values.withLock { $0.languageManager = newValue } }
        }
        var morningNotificationScheduler: MorningNotificationScheduler? {
            get { values.withLock { $0.morningNotificationScheduler } }
            set { values.withLock { $0.morningNotificationScheduler = newValue } }
        }
        var powerStatePolicy: PowerStatePolicy? {
            get { values.withLock { $0.powerStatePolicy } }
            set { values.withLock { $0.powerStatePolicy = newValue } }
        }
        var hapticCuePlayer: HapticCuePlayer? {
            get { values.withLock { $0.hapticCuePlayer } }
            set { values.withLock { $0.hapticCuePlayer = newValue } }
        }
        var screenWake: ScreenWakeController? {
            get { values.withLock { $0.screenWake } }
            set { values.withLock { $0.screenWake = newValue } }
        }
        var preScorePromptTelemetry: PreScorePromptTelemetry? {
            get { values.withLock { $0.preScorePromptTelemetry } }
            set { values.withLock { $0.preScorePromptTelemetry = newValue } }
        }
        var recoveryScoreFeedbackStore: RecoveryScoreFeedbackStore? {
            get { values.withLock { $0.recoveryScoreFeedbackStore } }
            set { values.withLock { $0.recoveryScoreFeedbackStore = newValue } }
        }
        var storeKitManager: StoreKitManager? {
            get { values.withLock { $0.storeKitManager } }
            set { values.withLock { $0.storeKitManager = newValue } }
        }
        var validationTelemetry: ValidationTelemetry? {
            get { values.withLock { $0.validationTelemetry } }
            set { values.withLock { $0.validationTelemetry = newValue } }
        }
        var watchConnectivityBridge: WatchConnectivityBridge? {
            get { values.withLock { $0.watchConnectivityBridge } }
            set { values.withLock { $0.watchConnectivityBridge = newValue } }
        }
        var cloudKitSettingsSync: CloudKitSettingsSync? {
            get { values.withLock { $0.cloudKitSettingsSync } }
            set { values.withLock { $0.cloudKitSettingsSync = newValue } }
        }
        var cloudKitSyncManager: CloudKitSyncManager? {
            get { values.withLock { $0.cloudKitSyncManager } }
            set { values.withLock { $0.cloudKitSyncManager = newValue } }
        }
        /// The sync manager this container built over its own archive or
        /// settings (`StorageServices.cloudKitSyncManager`), kept so every
        /// read gets the same one.
        var derivedCloudKitSyncManager: CloudKitSyncManager? {
            get { values.withLock { $0.derivedCloudKitSyncManager } }
            set { values.withLock { $0.derivedCloudKitSyncManager = newValue } }
        }
        var encryptionManager: EncryptionManager? {
            get { values.withLock { $0.encryptionManager } }
            set { values.withLock { $0.encryptionManager = newValue } }
        }
        var sessionArchive: SessionArchive? {
            get { values.withLock { $0.sessionArchive } }
            set { values.withLock { $0.sessionArchive = newValue } }
        }
        var uiStateCache: UIStateCache? {
            get { values.withLock { $0.uiStateCache } }
            set { values.withLock { $0.uiStateCache = newValue } }
        }
        var workoutTrackBackup: WorkoutTrackBackup? {
            get { values.withLock { $0.workoutTrackBackup } }
            set { values.withLock { $0.workoutTrackBackup = newValue } }
        }
    }
}
