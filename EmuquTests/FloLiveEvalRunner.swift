import CoreLocation
@testable import Emuqu
import Foundation

/// The mid-run eval: questions asked in the middle of a run, through the
/// app's own tool loop and a real provider. Heart rate and pace now, zones,
/// where the user is, the next cross street and turn, the climb ahead, a
/// strap that goes silent, and the same spot on earlier runs. The run is a
/// live seed's scenario (`scenario.json`); the app's live-workout broker,
/// location cache, geocoder and road graph are fed from it, so the answers
/// come from the services a real run uses. `FloAnswerEvalRunner` runs it
/// when the seed folder holds a scenario.
@MainActor
enum FloLiveEval {
    static func isLiveSeed(_ config: FloEvalConfig) -> Bool {
        FileManager.default.fileExists(atPath: config.seedDirectory.appendingPathComponent("scenario.json").path)
    }

    static func run(_ config: FloEvalConfig) async throws -> [FloEvalOutcome] {
        let (scenario, truths) = try FloLiveScenario.load(from: config.seedDirectory)
        let location = FloLiveLocation(overpass: try Data(contentsOf: config.seedDirectory.appendingPathComponent("town.overpass.json")))
        let broker = LiveWorkoutBroker()
        let world = try FloEvalWorld(config: config) { dependencies in
            location.install(on: dependencies)
            dependencies.overrides.liveWorkoutBroker = broker
        }
        let profile = FloLiveProfile.apply(scenario.user, to: world.settings)
        defer {
            profile.restore()
            world.tearDown()
        }
        try FloLivePriors.archive(scenario, into: world.archive)
        let feed = FloLiveFeed(snapshots: FloLiveSnapshots(scenario: scenario, truths: truths), location: location, broker: broker)
        return try await FloLiveRun(config: config, world: world, feed: feed).answerAll()
    }
}

/// The location services the live facts read, over the scenario's town: the
/// road graph answers from `town.overpass.json` and never reaches the
/// network, and the location cache and geocoder are seeded each second.
@MainActor
final class FloLiveLocation {
    let roadGraph: RoadGraphService
    private(set) var ambient: AmbientLocationService?
    private(set) var geocoder: RoadGeocodingService?

    init(overpass: Data) {
        let transport = HTTPTransport { request in
            let response = HTTPURLResponse(url: request.url ?? URL(fileURLWithPath: "/"), statusCode: 200, httpVersion: nil, headerFields: nil)
            return (overpass, response ?? URLResponse())
        }
        roadGraph = RoadGraphService(overpass: OverpassClient(minRequestGap: 0, transport: transport))
    }

    /// The geocoder the location cache asks for, set once both exist.
    private final class GeocoderBox: @unchecked Sendable {
        var geocoder: RoadGeocodingService?
    }

    func install(on dependencies: AppDependencies) {
        let box = GeocoderBox()
        let ambient = AmbientLocationService { box.geocoder ?? dependencies.location.roadGeocodingService }
        let geocoder = RoadGeocodingService(ambientLocationService: ambient, roadGraph: roadGraph)
        box.geocoder = geocoder
        self.ambient = ambient
        self.geocoder = geocoder
        dependencies.overrides.ambientLocationService = ambient
        dependencies.overrides.roadGeocodingService = geocoder
        dependencies.overrides.roadGraphService = roadGraph
    }
}

/// The user's heart-rate profile and units for the run, put back afterwards.
@MainActor
struct FloLiveProfile {
    private let previousUnits: UnitsPreference

    static func apply(_ user: FloLiveScenario.User, to settings: SettingsManager) -> FloLiveProfile {
        let profile = FloLiveProfile(previousUnits: UnitsPreferenceStore.current)
        var updated = settings.settings
        updated.maxHR = user.maxHr
        updated.userRestingHR = user.restingHr
        updated.lactateThresholdHR = user.lthr
        updated.temperatureUnit = user.temperatureUnit == "fahrenheit" ? .fahrenheit : .celsius
        updated.enableAIAssistant = true
        settings.settings = updated
        UnitsPreferenceStore.current = user.units == "imperial" ? .imperial : .metric
        return profile
    }

    func restore() {
        UnitsPreferenceStore.current = previousUnits
    }
}

/// Keeps the app's live state at one second of the run while a turn is
/// answered: the broker's snapshot expires after 12 s of wall clock and the
/// geocoder looks up again after 60 s, so both are re-fed every 2 s.
@MainActor
final class FloLiveFeed {
    let snapshots: FloLiveSnapshots
    let location: FloLiveLocation
    /// The container's broker the app's live tools read.
    let broker: LiveWorkoutBroker
    private var refresher: Task<Void, Never>?

    init(snapshots: FloLiveSnapshots, location: FloLiveLocation, broker: LiveWorkoutBroker) {
        self.snapshots = snapshots
        self.location = location
        self.broker = broker
    }

    func hold(at second: Int) {
        refresher?.cancel()
        publish(second)
        refresher = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                do {
                    try await Task.sleep(nanoseconds: 2_000_000_000)
                } catch {
                    return
                }
                // A refresher that woke before a later hold cancelled it must not
                // publish its older second over the new one.
                guard !Task.isCancelled else { return }
                self?.publish(second)
            }
        }
    }

    func stop() {
        refresher?.cancel()
        refresher = nil
    }

    private func publish(_ second: Int) {
        let now = Date()
        let samples = FloLiveSamples.samples(snapshots.scenario.today.prefix(second + 1))
        broker.registerSamplesProvider { LiveWorkoutSamples(rows: samples, wristHROffsets: []) }
        broker.publish(snapshots.snapshot(at: second, now: now))
        location.ambient?.record(snapshots.location(at: second, now: now))
        location.geocoder?.overrideContext(snapshots.roadContext(at: second, now: now))
    }
}
