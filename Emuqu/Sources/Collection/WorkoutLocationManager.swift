import Combine
import CoreLocation
import CoreMotion
import Foundation

// MARK: - Workout Location Manager
//
// CoreLocation wrapper for workout GPS capture. Uses "While Using" permission
// only: a workout is started from the app, and While-Using authorization with
// the `location` background mode keeps the fixes coming when the screen locks
// (`startTracking` turns on `allowsBackgroundLocationUpdates` and the
// background location indicator), so there's no need for Always.
//
// Responsibilities:
//   - Request While-Using authorization on demand
//   - Stream CLLocation fixes while a workout is active, in the background too
//   - Track cumulative distance across the session
//   - Provide a polyline suitable for map rendering and persistence
//
// What this does NOT do:
//   - Request Always authorization
//   - Keep updating once the workout stops tracking
//   - Process routing, geofencing, or significant-change monitoring
@Observable
@MainActor
final class WorkoutLocationManager: NSObject {
    // MARK: Published live state

    private(set) var authorizationStatus: CLAuthorizationStatus
    private(set) var currentLocation: CLLocation?
    /// Fixes count only while true (`receive`). `startTracking` sets it and
    /// `stopTracking` clears it.
    var isTracking = false
    /// A workout asked to track before location was allowed. The answer to
    /// the permission prompt arrives later, through the authorization
    /// callback, and that is where tracking starts; without this the first
    /// outdoor workout of a new install would record no route and no GPS
    /// distance even when the user taps Allow.
    private var startsWhenAuthorized = false
    /// Set while the workout is paused. Fixes still extend the route, so the
    /// map shows where the user went, but their movement is not workout
    /// distance (see `trackPauses`).
    var isPaused = false {
        didSet {
            // The next fix after a resume closes a step that spans the pause.
            if oldValue, !isPaused { trackPauses.gaps.insert(track.count) }
        }
    }
    /// Which steps of `track` the finished workout leaves out: those laid
    /// down while paused (distance and time), and the step across each resume
    /// (time only). Without it the splits counted the paused stretch.
    private(set) var trackPauses = WorkoutAnalyzer.TrackPauses()
    private(set) var distanceMeters: Double = 0
    private(set) var elevationGainMeters: Double = 0
    private(set) var elevationLossMeters: Double = 0
    /// Ordered sequence of captured fixes. Consumers can transform this into
    /// a compact polyline or persist verbatim.
    private(set) var track: [CLLocation] = []

    // MARK: Private

    private let manager = CLLocationManager()
    /// Fixes with horizontal accuracy worse than this threshold are dropped.
    /// Relaxed from 25m to 65m so we still collect SOMETHING indoors / in
    /// urban canyons — production running apps use ~50–100m for this gate.
    /// Individual bad fixes still get filtered; the track just isn't purist.
    private let accuracyThresholdMeters: Double = 65
    /// Movement below this threshold between consecutive fixes is ignored to
    /// prevent jitter-inflated distance while stationary. Stationary GPS
    /// easily produces 2–3 m of apparent movement
    /// per fix. 3.5 m (~2 casual steps) is the floor where "you're actually
    /// walking" becomes statistically distinguishable from "you're still".
    /// True slow walks (0.5 m/s) register once every ~7 s at this threshold —
    /// coarser cadence but the integrated distance comes out the same.
    private let minimumMovementMeters: Double = 3.5
    /// Movement below 1.5× the worst of the two fixes' horizontal-accuracy
    /// uncertainties is treated as noise. If your GPS says you're accurate
    /// to 10 m and you "moved" 3 m, that's within the measurement noise —
    /// accept the fix but don't credit the distance. This is the gate that
    /// actually kills chair-sitting drift: indoor accuracy is typically
    /// 8–15 m, so any apparent movement under ~20 m gets filtered out.
    private let accuracyNoiseMultiplier: Double = 1.5

    /// Deadband (m) of the live elevation accumulator: altitude has to move
    /// this far from the last banked level before the move counts.
    /// Larger than the post-hoc processor's threshold (which operates on
    /// SMOOTHED data with much lower noise) — the raw signal needs more
    /// margin so brief HVAC / pressure-front blips don't cross before
    /// reversing. 3 m matches what the field-test data converged on.
    private let liveSustainedClimbThresholdMeters: Double = 3.0
    /// The altitude last banked as gain or loss; nil before the first sample.
    private var liveAltitudeReference: Double?
    /// Timestamp of the fix whose jitter rejection was last logged.
    private var lastJitterLogAt: Date?
    /// Timestamp of the fix whose accuracy rejection was last logged.
    private var lastDroppedFixLogAt: Date?
    /// Most recent horizontal accuracy from CoreLocation. Surfaced so the UI
    /// can warn the user when GPS is degraded.
    private(set) var lastHorizontalAccuracy: Double?

    // MARK: - Barometric altitude
    //
    // CMAltimeter gives us *relative* pressure-based altitude changes at
    // ±0.5 m accuracy on all iPhones with a barometer (every iPhone 6+).
    // That's an order of magnitude better than raw GPS altitude (±5-10 m)
    // and matches what Strava / Garmin Connect actually use for their
    // elevation numbers. The CMAltimeter callback delivers a cumulative
    // `relativeAltitude` measured from the moment we called `startRelativeAltitudeUpdates`.
    private let altimeter: CMAltimeter
    /// Whether the climb comes from the barometer. False on a device without
    /// one, and while CoreMotion refuses the updates (Motion & Fitness off);
    /// GPS altitude is used then.
    private(set) var barometerAvailable = false

    /// Every barometric sample during the session, verbatim. The live
    /// `elevationGainMeters` value is a rough running estimate for the UI
    /// ticker; the AUTHORITATIVE elevation comes from post-processing
    /// this buffer on finalize via `BarometricAltitudeProcessor`, which
    /// applies a symmetric 15-sample moving average, then 2 m hysteresis on
    /// the smoothed signal (a climb or descent is committed once the altitude
    /// turns back 2 m from its extreme). Smoothing at finalize rather than
    /// thresholding at collect time resists noise spikes and can be
    /// re-processed later.
    private(set) var barometricSamples: [(timestamp: Date, altitudeMeters: Double)] = []
    /// The altimeter's previous raw reading, and the climb made while paused.
    /// Samples are stored with that climb taken out, so walking uphill back
    /// to the car during a pause adds no gain, live or at finalize.
    private var lastRawBarometricAltitude: Double?
    private var pausedAltitudeShift: Double = 0
    /// Every altimeter reading as it came, paused ones included and the climb
    /// made while paused kept, for the workout's sensor trace
    /// (`WorkoutSensorTrace`): the VO2max estimate follows the person's real
    /// altitude on the wall clock, where `barometricSamples` is the climb
    /// counted as the workout's.
    private(set) var sensorBarometer: [WorkoutTrackBackup.PersistedBaro] = []
    /// Every fix Core Location delivered while tracking, before the accuracy
    /// and movement gates `track` applies, with its chip speed and speed
    /// accuracy: the sensor trace's fixes. About one a second; a three-hour
    /// workout holds some ten thousand plain values.
    private(set) var sensorFixes: [WorkoutTrackBackup.PersistedFix] = []
    /// The track's only point is a fix that failed the accuracy gate, kept so
    /// the map has somewhere to start. The first usable fix replaces it rather
    /// than being credited distance from it.
    private var trackSeededByRejectedFix = false

    /// Handed every fix, so the AI's location tools have a fresh one while
    /// a workout runs.
    @ObservationIgnored private let ambientLocation: AmbientLocationService

    init(ambientLocation: AmbientLocationService, altimeter: CMAltimeter = CMAltimeter()) {
        self.ambientLocation = ambientLocation
        self.altimeter = altimeter
        authorizationStatus = manager.authorizationStatus
        super.init()
        manager.delegate = self
        // `Best`, not `BestForNavigation`: Apple meant the navigation level
        // for a device on external power, and a workout runs on the battery
        // for hours. `Best` is the GPS fix a fitness track needs.
        manager.desiredAccuracy = kCLLocationAccuracyBest
        // distanceFilter=kCLDistanceFilterNone — let every fix through; the
        // internal ingest filter decides whether to commit it.
        manager.distanceFilter = kCLDistanceFilterNone
        manager.activityType = .fitness
        // Prevents iOS from auto-pausing long runs when the user stops briefly.
        manager.pausesLocationUpdatesAutomatically = false
    }

    // MARK: - Public control

    /// Requests While-Using authorization. Safe to call repeatedly; iOS will
    /// no-op on subsequent calls once a decision is made.
    func requestAuthorization() {
        switch authorizationStatus {
        case .notDetermined:
            manager.requestWhenInUseAuthorization()
        default:
            break
        }
    }

    /// Begin a fresh tracking session. Resets distance, elevation, and track.
    /// Enables background location so GPS keeps flowing when the screen
    /// locks — the whole point of "don't lose my 4-mile walk". Paired
    /// with the `location` UIBackgroundMode in Info.plist.
    ///
    /// Fine-grained logging inside this function so an
    /// app-watchdog kill (one logged `step=location.startTracking`
    /// and then 17 s of silence until iOS SIGKILLed at the 20 s watchdog
    /// threshold) tells us EXACTLY which sub-step hung. Each step is cheap to
    /// log and gives a deterministic breadcrumb when the iOS APIs misbehave
    /// under whatever race actually caused the freeze.
    func startTracking() {
        debugLog("[WorkoutLocation] startTracking step=1 entry authStatus=\(authorizationStatus.rawValue)")
        guard Self.isAuthorized(authorizationStatus) else {
            startsWhenAuthorized = authorizationStatus == .notDetermined
            requestAuthorization()
            return
        }
        startsWhenAuthorized = false
        debugLog("[WorkoutLocation] startTracking step=2 resetState")
        resetState()
        isTracking = true
        configureManagerForBackgroundTracking()
        debugLog("[WorkoutLocation] startTracking step=6 startUpdatingLocation")
        manager.startUpdatingLocation()
        debugLog("[WorkoutLocation] startTracking step=7 startBarometricAltitudeUpdates")
        // Start the barometer's relative-altitude stream. Drives the
        // elevation-gain/loss accumulators instead of the raw GPS altitude
        // that produced ~2× inflation.
        startBarometricAltitudeUpdates()
        debugLog("[WorkoutLocation] startTracking step=8 done")
    }

    /// Enabling background updates requires the `location` background mode in
    /// Info.plist (present). When set, iOS shows the blue status bar / Dynamic
    /// Island "App is using your location" pill — expected behaviour for a live
    /// fitness tracker.
    ///
    /// `allowsBackgroundLocationUpdates` is the most likely
    /// culprit for the iOS-26 watchdog kill. Its setter makes a synchronous XPC
    /// round-trip to locationd to verify entitlements + background modes; under
    /// BLE-radio contention (the user's session started ~4 s after a BLE
    /// power-cycle), iOS 26 has been observed to stall there for tens of
    /// seconds — hence the per-step logging.
    private func configureManagerForBackgroundTracking() {
        debugLog("[WorkoutLocation] startTracking step=3 allowsBackgroundLocationUpdates=true")
        manager.allowsBackgroundLocationUpdates = true
        debugLog("[WorkoutLocation] startTracking step=4 pausesLocationUpdatesAutomatically=false")
        // Pause on its own decision = BAD for long workouts (e.g. it'll
        // pause during stops at crosswalks). We decide when to pause.
        manager.pausesLocationUpdatesAutomatically = false
        debugLog("[WorkoutLocation] startTracking step=5 showsBackgroundLocationIndicator=true")
        // Hint to the system that we're in an active workout so it keeps
        // the accelerometer + GPS stack warm.
        manager.showsBackgroundLocationIndicator = true
    }

    /// End the current tracking session. Keeps the accumulated track so the
    /// caller can persist it before calling `reset()` or starting fresh.
    func stopTracking() {
        startsWhenAuthorized = false
        manager.stopUpdatingLocation()
        altimeter.stopRelativeAltitudeUpdates()
        isTracking = false
    }

    /// Buffers every raw barometric sample AND advances the live display
    /// accumulator.
    ///
    /// 1) The buffer is authoritative: `BarometricAltitudeProcessor` runs over
    ///    it at finalize time. The live accumulator below is just for the
    ///    ticker display.
    /// 2) The live estimate uses a deadband (hysteresis) accumulator, NOT a
    ///    per-delta 1 m gate — that overcounts by ~2× from environmental
    ///    pressure noise (HVAC, weather fronts), which is also why the
    ///    post-hoc processor uses hysteresis. This value is what the
    ///    live UI shows AND the fallback persisted value when
    ///    `barometricSamples` is somehow empty at finalize, so it has to be
    ///    honest.
    ///
    /// The handler is `@Sendable` because `to: .main` does not cover every
    /// call: with the updates refused, CoreMotion reports the error on its own
    /// permission queue (`com.apple.CoreMotion.tcc`). A handler that inherited
    /// this class's main-actor isolation traps there (see
    /// `WorkoutPedometer.subscribeToUpdates`).
    func startBarometricAltitudeUpdates() {
        debugLog("[WorkoutLocation] barometer step=a checkAvailability")
        barometerAvailable = type(of: altimeter).isRelativeAltitudeAvailable()
        guard barometerAvailable else {
            debugLog("[WorkoutLocation] barometer unavailable — falling back to GPS altitude (less accurate)")
            return
        }
        debugLog("[WorkoutLocation] barometer step=b startRelativeAltitudeUpdates")
        altimeter.startRelativeAltitudeUpdates(to: .main) { @Sendable [weak self] data, error in
            let raw = data?.relativeAltitude.doubleValue
            let failure = error?.localizedDescription
            Task { @MainActor [weak self] in self?.receiveBarometer(raw: raw, failure: failure) }
        }
    }

    /// One altimeter callback. A reading that arrives after tracking stopped
    /// is dropped. A failure before the first reading hands the climb to GPS
    /// altitude until a reading arrives, so a passing error does not cost the
    /// workout its barometer; after a reading, the barometer stays in use.
    private func receiveBarometer(raw: Double?, failure: String?) {
        if let raw {
            guard isTracking else { return }
            barometerAvailable = true
            ingestBarometricAltitude(raw: raw)
        } else if barometerAvailable, lastRawBarometricAltitude == nil {
            debugLog("[WorkoutLocation] barometer gave no reading (\(failure ?? "no error")) — using GPS altitude", level: .warning)
            barometerAvailable = false
        }
    }

    /// While paused, the climb is only followed, not recorded: it goes into
    /// `pausedAltitudeShift`, which later samples subtract.
    private func ingestBarometricAltitude(raw: Double) {
        let step = raw - (lastRawBarometricAltitude ?? raw)
        lastRawBarometricAltitude = raw
        sensorBarometer.append(WorkoutTrackBackup.PersistedBaro(timestamp: Date(), altitudeMeters: raw))
        if isPaused {
            pausedAltitudeShift += step
            return
        }
        let current = raw - pausedAltitudeShift
        barometricSamples.append((Date(), current))
        advanceLiveAltitudeRun(current: current)
    }

    /// Single-step the live elevation accumulator with the most recent
    /// altitude sample. See the comment in `startBarometricAltitudeUpdates`
    /// for why we don't just sum per-sample deltas with a fixed gate.
    ///
    /// Algorithm: a deadband (hysteresis) gate. Once the altitude is
    /// `liveSustainedClimbThresholdMeters` above or below the last banked
    /// level, the whole move is banked as gain or loss and the banked level
    /// moves there. A noise reversal smaller than the deadband never resets a
    /// gradual climb, as an accumulator restarted on every change of
    /// direction would, reading a long gentle climb as almost no gain.
    private func advanceLiveAltitudeRun(current: Double) {
        guard let reference = liveAltitudeReference else {
            // First sample seeds the anchor; nothing to accumulate yet.
            liveAltitudeReference = current
            return
        }
        let move = current - reference
        guard abs(move) >= liveSustainedClimbThresholdMeters else { return }
        if move > 0 {
            elevationGainMeters += move
        } else {
            elevationLossMeters += -move
        }
        liveAltitudeReference = current
    }

    /// Wipe the accumulated state — call after persisting the track.
    func reset() {
        resetState()
    }

    /// Ends the track at `stopDate`, for a workout ended earlier than the
    /// stop reached the phone (a Watch End queued while out of range): the
    /// fixes and barometer samples taken after it are dropped, and the
    /// distance and GPS-altitude climb are counted again over the fixes kept,
    /// by the same rule `creditMovement` applied to them.
    func endTrack(at stopDate: Date) {
        track = track.filter { $0.timestamp <= stopDate }
        barometricSamples = barometricSamples.filter { $0.timestamp <= stopDate }
        sensorBarometer = sensorBarometer.filter { $0.timestamp <= stopDate }
        sensorFixes = sensorFixes.filter { $0.timestamp <= stopDate }
        trackPauses.paused = trackPauses.paused.filter { $0 < track.count }
        trackPauses.gaps = trackPauses.gaps.filter { $0 < track.count }
        distanceMeters = 0
        elevationGainMeters = barometerAvailable ? elevationGainMeters : 0
        elevationLossMeters = barometerAvailable ? elevationLossMeters : 0
        for index in track.indices.dropFirst() where !trackPauses.paused.contains(index) {
            distanceMeters += track[index].distance(from: track[index - 1])
            accumulateGPSElevationFallback(to: track[index], after: track[..<index])
        }
    }

    /// Moves the end of the pause just ended back to `resumedAt`, for a
    /// resume applied after it was asked for (a Watch Resume that arrived
    /// late): the fixes taken after it count again, the first as the step
    /// across the resume (distance, not time), the rest as moving. Their
    /// distance and GPS-altitude climb are credited by the rule
    /// `creditMovement` applies; a fix was only kept once it passed it.
    func moveResume(to resumedAt: Date) {
        let resumed = trackPauses.paused.filter { track[$0].timestamp > resumedAt }.sorted()
        guard let first = resumed.first else { return }
        trackPauses.paused.subtract(resumed)
        trackPauses.gaps.remove(track.count)
        trackPauses.gaps.insert(first)
        for index in resumed {
            distanceMeters += track[index].distance(from: track[index - 1])
            accumulateGPSElevationFallback(to: track[index], after: track[..<index])
        }
    }

    /// One delegate batch, on the main actor: each fix is taken into the
    /// track while tracking, and the freshest goes to the ambient service so
    /// the AI's location tools can fast-path. Workout-while-backgrounded is
    /// the user's primary case ("phone locked, audiobook, workout running");
    /// the ambient service itself is stopped in that state, so without this
    /// push its cache would stay empty and the AI would cold-fetch and time
    /// out.
    func receive(_ fixes: [CLLocation]) {
        fixes.forEach(ingest(location:))
        if let last = fixes.last { ambientLocation.record(last) }
    }

    // MARK: - Internal

    private func resetState() {
        currentLocation = nil
        distanceMeters = 0
        isPaused = false
        trackPauses = WorkoutAnalyzer.TrackPauses()
        elevationGainMeters = 0
        elevationLossMeters = 0
        liveAltitudeReference = nil
        lastJitterLogAt = nil
        lastDroppedFixLogAt = nil
        lastRawBarometricAltitude = nil
        pausedAltitudeShift = 0
        barometricSamples.removeAll()
        sensorBarometer.removeAll()
        sensorFixes.removeAll()
        track.removeAll()
        trackSeededByRejectedFix = false
    }

    /// Only while tracking: fixes reach here through a main-actor hop per
    /// delegate batch, so a batch delivered just before `stopTracking` would
    /// otherwise land after it, extending the stopped workout's track and
    /// distance (or a reset one's).
    private func ingest(location: CLLocation) {
        guard isTracking else { return }
        sensorFixes.append(WorkoutTrackBackup.PersistedFix(location))
        lastHorizontalAccuracy = location.horizontalAccuracy
        guard Self.isUsableFix(location, threshold: accuracyThresholdMeters) else {
            logDroppedFix(location)
            seedTrackIfEmpty(with: location)
            return
        }
        if trackSeededByRejectedFix {
            // The seed may sit hundreds of metres off; no distance from it.
            track = [location]
            trackSeededByRejectedFix = false
        } else if let previous = track.last {
            creditMovement(from: previous, to: location)
        } else {
            track.append(location)
        }
        currentLocation = location
    }

    /// Drop obviously bad fixes. CoreLocation occasionally emits -1 accuracy
    /// shortly after startup. The accuracy-threshold gate is intentionally
    /// generous — production running apps commonly use 50–100 m so that
    /// urban-canyon and early-fix samples still contribute.
    private static func isUsableFix(_ location: CLLocation, threshold: Double) -> Bool {
        location.horizontalAccuracy > 0 && location.horizontalAccuracy <= threshold
    }

    /// At most one line a minute: indoors or in a canyon every fix is
    /// dropped, about one a second, and a line for each filled the log.
    private func logDroppedFix(_ location: CLLocation) {
        if let lastLogged = lastDroppedFixLogAt, location.timestamp.timeIntervalSince(lastLogged) < 60 { return }
        lastDroppedFixLogAt = location.timestamp
        debugLog("[WorkoutLocation] dropped fix — accuracy=\(String(format: "%.0f", location.horizontalAccuracy))m (threshold=\(Int(accuracyThresholdMeters))m)")
    }

    /// Still append a rejected fix to the track when it's the first one, so the
    /// UI can show "searching…" with at least one point. It is a placeholder:
    /// the first usable fix replaces it and no distance is credited from it.
    private func seedTrackIfEmpty(with location: CLLocation) {
        guard track.isEmpty else { return }
        track.append(location)
        trackSeededByRejectedFix = true
        currentLocation = location
    }

    /// Two gates have to both pass before we credit the delta:
    ///   1. Apparent movement exceeds our fixed minimum (kills tiny sub-step
    ///      drift).
    ///   2. Apparent movement exceeds the measurement uncertainty of the worse
    ///      of the two fixes, times a safety factor. Indoor accuracy is
    ///      typically 8–15 m — a 3 m "step" when your fix is accurate to ±10 m
    ///      is noise, not motion.
    private func creditMovement(from previous: CLLocation, to location: CLLocation) {
        let distanceDelta = location.distance(from: previous)
        let noiseFloor = Self.noiseFloor(previous: previous, current: location, multiplier: accuracyNoiseMultiplier)
        let passesMinStep = distanceDelta >= minimumMovementMeters
        let passesNoiseFloor = distanceDelta >= noiseFloor
        guard passesMinStep, passesNoiseFloor else {
            logJitterReject(current: location, delta: distanceDelta, minStep: passesMinStep, noiseFloor: noiseFloor)
            return
        }
        if isPaused {
            trackPauses.paused.insert(track.count)
        } else {
            distanceMeters += distanceDelta
            accumulateGPSElevationFallback(to: location, after: track[...])
        }
        track.append(location)
    }

    /// Cap the noise floor at 20 m. The accuracy×1.5 multiplier exists to kill
    /// chair-drift — indoors, accuracy is 8–15 m so the floor is 12–22 m, far
    /// above the 2–5 m of stationary GPS wander, so a sitting user never
    /// accumulates phantom distance. But with DEGRADED outdoor accuracy (cold
    /// GPS at the start of a walk, urban canyon, tree cover — anything up to
    /// the 65 m accept threshold) an uncapped floor would demand 30–97 m of
    /// movement before crediting ANY distance, so a real walk would read as
    /// "frozen" until the fix sharpens. Capping at 20 m preserves the
    /// stationary-drift rejection (drift never reaches 20 m) while letting
    /// genuine walking accumulate even when GPS is momentarily rough. The 3.5 m
    /// minimum-step gate still independently filters sub-step jitter.
    private static func noiseFloor(previous: CLLocation, current: CLLocation, multiplier: Double) -> Double {
        let worstAccuracy = max(current.horizontalAccuracy, previous.horizontalAccuracy)
        return min(worstAccuracy * multiplier, 20.0)
    }

    /// Elevation-gain / loss is accumulated by the CMAltimeter callback, NOT
    /// from GPS altitude. Raw GPS altitude carries ±5-10 m noise that
    /// accumulated into ~2× the real gain before the barometer swap. We still
    /// append the fix to the track (so the map + polyline encode correctly) —
    /// just don't read altitude from it for gain math. When the barometer is
    /// unavailable (no sensor, or Motion & Fitness access refused), this keeps
    /// a GPS-altitude fallback inside a much higher noise gate.
    ///
    /// A fix with no altitude (negative vertical accuracy, as a Wi-Fi fix
    /// has) reads 0 m, so it adds no climb and the next fix is compared with
    /// the last one that had an altitude, as
    /// `WorkoutRecoveryService.applyGPSElevation` does.
    private func accumulateGPSElevationFallback(to location: CLLocation, after earlier: ArraySlice<CLLocation>) {
        guard !barometerAvailable, location.verticalAccuracy >= 0,
              let previous = earlier.last(where: { $0.verticalAccuracy >= 0 }) else { return }
        let elevationDelta = location.altitude - previous.altitude
        guard abs(elevationDelta) >= 5.0 else { return }  // GPS fallback: tighter gate
        if elevationDelta > 0 {
            elevationGainMeters += elevationDelta
        } else {
            elevationLossMeters += -elevationDelta
        }
    }

    /// Jitter — the fix isn't appended, but `currentLocation` still updates so
    /// the map marker refreshes. Logged once per minute so a debug session can
    /// confirm which gate rejected.
    private func logJitterReject(current: CLLocation, delta: Double, minStep: Bool, noiseFloor: Double) {
        if let lastLogged = lastJitterLogAt, current.timestamp.timeIntervalSince(lastLogged) < 60 { return }
        lastJitterLogAt = current.timestamp
        debugLog(
            "[WorkoutLocation] jitter reject dd=\(String(format: "%.1f", delta))m " +
                "minStep=\(minStep) noiseFloor=\(String(format: "%.1f", noiseFloor))m " +
                "acc=\(String(format: "%.0f", current.horizontalAccuracy))m"
        )
    }
}

// MARK: - CLLocationManagerDelegate

extension WorkoutLocationManager: CLLocationManagerDelegate {
    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        let fixes = locations
        Task { @MainActor in self.receive(fixes) }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        Task { @MainActor in
            self.authorizationStatus = status
            self.startIfAuthorizedWhileWaiting()
        }
    }

    /// Starts the tracking a workout asked for before the user answered the
    /// location prompt. A denial drops the request. A workout paused before
    /// the answer stays paused: `startTracking` resets the pause flag.
    private func startIfAuthorizedWhileWaiting() {
        guard startsWhenAuthorized, authorizationStatus != .notDetermined else { return }
        startsWhenAuthorized = false
        guard Self.isAuthorized(authorizationStatus) else { return }
        let wasPaused = isPaused
        startTracking()
        isPaused = wasPaused
    }

    private static func isAuthorized(_ status: CLAuthorizationStatus) -> Bool {
        status == .authorizedWhenInUse || status == .authorizedAlways
    }

    /// CoreLocation reports `.locationUnknown` transiently in bad signal and
    /// keeps trying, so that one is not logged; anything else (a revoked
    /// permission, a denied service) is, so a route that stopped mid-workout
    /// leaves a trace. The workout carries on without GPS either way.
    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        guard (error as? CLError)?.code != .locationUnknown else { return }
        debugLog("[WorkoutLocation] location error: \(error.localizedDescription)", level: .warning)
    }
}
