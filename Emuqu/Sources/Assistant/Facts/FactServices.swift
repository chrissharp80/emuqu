import Foundation

/// The services fact code reads, and nothing else.
///
/// The factory hands one of these to every namespace that needs a service,
/// so a namespace's dependencies are this list rather than any read of
/// `AppDependencies.current`. Each accessor resolves on use, as the
/// container's do: building the registry constructs no Bluetooth, location
/// or HealthKit manager, and a test substitutes a service by building the
/// registry from a container with that override set.
///
/// It is built for one provider's `sharing`, and every accessor that can
/// carry Apple Health or motion data answers as that sharing allows: the
/// archive, the settings, the live workout and the training metrics come
/// shaped, and there is no HealthKit manager under `.withoutAppleHealth`,
/// so the compiler makes every use handle the withheld case.
struct FactServices: Sendable {
    private let container: AppDependencies
    /// What the provider these facts answer may be given.
    let sharing: HealthDataSharing

    /// The app's session archive as this provider may see it, built once:
    /// every read through these services shares its source ledger
    /// (`FactArchive`).
    let archive: FactArchive

    init(_ container: AppDependencies, sharing: HealthDataSharing) {
        self.container = container
        self.sharing = sharing
        archive = FactArchive(container.storage.sessionArchive, sharing: sharing) { container.app.settingsManager.settingsSnapshot }
    }

    /// The moment the user's history is read as of: the period a question
    /// names, the days since a reading and the time a tool result states.
    var now: Date { container.app.now }

    var activeRouteSession: ActiveRouteSession { container.location.activeRouteSession }
    var ambientLocationService: AmbientLocationService { container.location.ambientLocationService }
    var apiKeyStore: APIKeyStore { container.providers.apiKeyStore }
    @MainActor
    var assistantArtifactStore: AssistantArtifactStore { container.assistant.assistantArtifactStore }
    @MainActor
    var assistantEmailBridge: AssistantEmailBridge { container.assistant.assistantEmailBridge }
    @MainActor
    var assistantInbox: AssistantInbox { container.assistant.assistantInbox }
    @MainActor
    var assistantViewModel: AssistantViewModel { container.assistant.assistantViewModel }
    @MainActor
    var breadcrumbRecorder: BreadcrumbRecorder { container.location.breadcrumbRecorder }
    var breadcrumbStore: BreadcrumbStore { container.location.breadcrumbStore }
    @MainActor
    var capabilityClassifier: CapabilityClassifier { container.providers.capabilityClassifier }
    @MainActor
    var concept2Manager: Concept2Manager { container.collection.concept2Manager }
    @MainActor
    var emailContactStore: EmailContactStore { container.app.emailContactStore }
    @MainActor
    var footPodManager: FootPodManager { container.collection.footPodManager }
    /// Apple Health, or nil when this provider may not be given what it reads.
    var healthKitManager: HealthKitManager? {
        sharing.withholdsAppleHealth ? nil : container.collection.healthKitManager
    }
    /// The app's recording collector, once launch has bound it.
    @MainActor
    var collectorBox: CollectorBox { container.app.collectorBox }
    /// The heat-acclimatization readout as this provider may see it: the
    /// card's, from every outdoor workout Emuqu and Apple Health hold, or
    /// under `.withoutAppleHealth` one replayed from the workouts Emuqu
    /// recorded only (`HeatAcclimationCache.readoutFromRecordedWorkouts`).
    @MainActor
    func heatAcclimationReadout() async -> HeatAcclimationCache.Readout? {
        let cache = container.analysis.heatAcclimationCache
        guard sharing.withholdsAppleHealth else { return await cache.currentAwaitingRefresh() }
        return await cache.readoutFromRecordedWorkouts()
    }
    var liveHRVBroker: LiveHRVBroker { container.assistant.liveHRVBroker }
    /// The live workout as this provider may see it.
    var liveWorkoutFeed: LiveWorkoutFeed { LiveWorkoutFeed(container, sharing: sharing) }
    /// The workout recorder, for the coach's workout controls.
    @MainActor
    var recorderBox: RecorderBox { container.app.recorderBox }
    @MainActor
    var baselineTracker: BaselineTracker { container.collection.baselineTracker }
    @MainActor
    var weatherService: WeatherService { container.location.weatherService }
    @MainActor
    var cloudKitSyncManager: CloudKitSyncManager { container.storage.cloudKitSyncManager }
    @MainActor
    var beatConsistencyPriorsCache: BeatConsistencyPriorsCache { container.analysis.beatConsistencyPriorsCache }
    var featureFlags: FeatureFlags { container.app.featureFlags }
    @MainActor
    var providerConsentTracker: ProviderConsentTracker { container.providers.providerConsentTracker }
    @MainActor
    var providerRegistry: ProviderRegistry { container.providers.providerRegistry }
    @MainActor
    var roadGeocodingService: RoadGeocodingService { container.location.roadGeocodingService }
    var roadGraphService: RoadGraphService { container.location.roadGraphService }
    /// The saved-route library itself, for its writes.
    @MainActor
    var savedRouteStore: SavedRouteStore { container.location.savedRouteStore }
    /// The saved routes this provider may see (`HealthDataShaping.savedRoutes`).
    @MainActor
    var savedRoutes: [SavedRoute] { HealthDataShaping.savedRoutes(container.location.savedRouteStore.routes, sharing: sharing) }
    /// Whether the turn-by-turn route engaged now was built from a route
    /// Apple Health supplied, which this provider may not be given.
    var engagedRouteWithheld: Bool {
        container.location.activeRouteSession.snapshot().map(withholds) ?? false
    }
    /// Whether `engaged` was built from a route Apple Health supplied, or
    /// may have (`SavedRoute.mayBeFromAppleHealth`), which this provider may
    /// not be given: not its steps, nor its destination's name.
    func withholds(_ engaged: ActiveRouteSession.Snapshot) -> Bool {
        sharing.withholdsAppleHealth && engaged.builtFromAppleHealthRoute
    }
    /// Whether the library holds a route called `name` (case-insensitive)
    /// that this provider may not be given (`savedRoutes`).
    @MainActor
    func withholdsSavedRoute(named name: String) -> Bool {
        let named = { (route: SavedRoute) in route.name.caseInsensitiveCompare(name) == .orderedSame }
        return container.location.savedRouteStore.routes.filter(named).count > savedRoutes.filter(named).count
    }
    /// The settings as this provider may see them
    /// (`HealthDataShaping.settings`).
    var settings: UserSettings { HealthDataShaping.settings(container.app.settingsManager.settingsSnapshot, sharing: sharing) }
    @MainActor
    var smartProviderRouter: SmartProviderRouter { container.providers.smartProviderRouter }
    @MainActor
    var surroundingsPOIService: SurroundingsPOIService { container.location.surroundingsPOIService }
    /// The training metrics as this provider may see them.
    @MainActor
    var trainingMetrics: FactTrainingMetrics { FactTrainingMetrics(container.analysis.trainingMetricsCache, sharing: sharing) }
    var userFactsStore: UserFactsStore { container.assistant.userFactsStore }
    @MainActor
    var webSearchService: WebSearchService { container.providers.webSearchService }
    @MainActor
    var zwiftPeripheralBroadcaster: ZwiftPeripheralBroadcaster { container.collection.zwiftPeripheralBroadcaster }

    /// Adds a custom tag to the user's settings: the one settings write fact
    /// code makes (`session_edit`).
    @MainActor
    func saveCustomTag(_ tag: ReadingTag) {
        container.app.settingsManager.addCustomTag(tag)
    }
}
