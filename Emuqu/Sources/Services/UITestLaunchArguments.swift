import CoreLocation
import Foundation

/// Launch arguments the UI suites pass to reach surfaces a fresh Debug
/// install cannot reach on its own. Each is a no-op unless the argument is
/// present, and all of it is compiled out of Release: a store binary has no
/// way to bypass its entitlement or plant a reading.
///
/// `-UITests-FreshInstall` (handled in `AppLaunchRecovery`) wipes state so a
/// run starts as a new install. That leaves two screens unreachable: the
/// paywall, because a Debug build is a developer install with permanent
/// access, and History, whose only entry point needs one reading in the
/// archive. Tests that skipped on those conditions never ran; these arguments
/// make the conditions true instead.
enum UITestLaunchArguments {
    /// The launch gate treats the run as having no entitlement, so the
    /// paywall presents after onboarding exactly as it does for a store
    /// install whose trial has ended.
    static var forcesPaywall: Bool { isPresent("-UITests-ForcePaywall") }

    /// One synthetic overnight reading is scored by the real morning pipeline
    /// and archived before the first screen, so the dashboard shows the
    /// Recent strip and History has its entry point.
    static var seedsArchive: Bool { isPresent("-UITests-SeedArchive") }

    /// One 40-minute run with a GPS track, splits and per-10-second samples
    /// is archived before the first screen, so History opens a full workout
    /// summary.
    static var seedsWorkout: Bool { isPresent("-UITests-SeedWorkout") }

    /// True when any `-UITests-` argument is present, so system prompts a
    /// test cannot dismiss (the App Store rating request) stay out of runs.
    static var isUITestRun: Bool {
        #if DEBUG
            return CommandLine.arguments.contains { $0.hasPrefix("-UITests-") }
        #else
            return false
        #endif
    }

    private static func isPresent(_ argument: String) -> Bool {
        #if DEBUG
            return CommandLine.arguments.contains(argument)
        #else
            return false
        #endif
    }
}

#if DEBUG
    /// Plants one overnight reading through the same path a real night takes:
    /// synthetic RR intervals in, `RRCollector.processOvernightData` scores
    /// them, and the result is archived. Nothing here bypasses the analysis.
    enum UITestArchiveSeed {
        /// Six hours at a resting rate near 63 bpm, with slow respiratory-band
        /// modulation and beat-to-beat jitter, so artifact detection, window
        /// selection and the DFA fit all see plausible data. Deterministic: a
        /// fixed-seed generator, so every run scores the same night.
        static func syntheticOvernightPoints(hours: Double = 6) -> [RRPoint] {
            var generator = SeededGenerator(seed: 0x5EED_2026)
            var points: [RRPoint] = []
            var tMs: Int64 = 0
            let endMs = Int64(hours * 3_600_000)
            while tMs < endMs {
                let seconds = Double(tMs) / 1000
                let respiratory = 40 * sin(2 * .pi * seconds / 4.2)
                let slowDrift = 60 * sin(2 * .pi * seconds / 5_400)
                let jitter = Double(Int(generator.next() % 41)) - 20
                let rr = max(600, min(1_300, Int((950 + respiratory + slowDrift + jitter).rounded())))
                tMs += Int64(rr)
                points.append(RRPoint(t_ms: tMs, rr_ms: rr))
            }
            return points
        }

        @MainActor
        static func plantIfRequested(into collector: RRCollector) async {
            guard UITestLaunchArguments.seedsArchive, collector.archive.state.index.isEmpty else { return }
            let points = syntheticOvernightPoints()
            // Background-refinement mode: the sleep-boundary poll makes one
            // HealthKit attempt instead of fifteen, since no Watch will ever
            // deliver data to a test simulator, and no status is shown.
            let session = await collector.morning.processOvernightData(
                points: points, baseSession: baseSession(ending: Date(), points: points),
                dataSource: "streaming", reconnectCount: 0, streamingBeats: points.count,
                isBackgroundRefinement: true
            )
            archive(session, into: collector)
        }

        private static func baseSession(ending end: Date, points: [RRPoint]) -> HRVSession {
            let start = end.addingTimeInterval(-Double(points.last?.t_ms ?? 0) / 1000)
            return HRVSession(
                id: UUID(), startDate: start, endDate: end,
                state: .analyzing, sessionType: .overnight,
                rrSeries: nil, analysisResult: nil, artifactFlags: nil,
                deviceProvenance: nil, linkedSessionIds: nil, pausedDate: nil
            )
        }

        @MainActor
        private static func archive(_ session: HRVSession, into collector: RRCollector) {
            do {
                _ = try collector.archive.archive(session)
                NSLog("[App][launch] -UITests-SeedArchive — planted one scored overnight reading")
            } catch {
                NSLog("[App][launch] -UITests-SeedArchive could not archive the seed: \(error.localizedDescription)")
            }
        }

        /// A small linear congruential generator; the standard library's
        /// generator cannot be seeded.
        private struct SeededGenerator: RandomNumberGenerator {
            private var state: UInt64
            init(seed: UInt64) { state = seed }
            mutating func next() -> UInt64 {
                state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
                return state >> 33
            }
        }
    }

    /// A 40-minute run east at a steady build in pace and heart rate, recorded
    /// the way a strap and GPS record one: beats, a fix every 10 seconds, and
    /// splits and samples derived from them by the app's own analysis.
    enum UITestWorkoutSeed {
        private static let seedFixCount = 240
        private static let seedFixSeconds = 10.0

        /// Under `-UITests-SeedWorkout`, archives the run unless the archive
        /// already holds a workout. Runs after the overnight seed, which needs
        /// an empty archive.
        @MainActor
        static func plantIfRequested(into collector: RRCollector) {
            guard UITestLaunchArguments.seedsWorkout,
                  !collector.archive.state.index.contains(where: { $0.sessionType == .workout }) else { return }
            do {
                _ = try collector.archive.archive(seedRun(ending: Date()))
                NSLog("[App][launch] -UITests-SeedWorkout — planted one run")
            } catch {
                NSLog("[App][launch] -UITests-SeedWorkout could not archive the run: \(error.localizedDescription)")
            }
        }

        static func seedRun(ending end: Date) -> HRVSession {
            let start = end.addingTimeInterval(-Double(seedFixCount) * seedFixSeconds)
            let track = seedTrack(from: start)
            let beats = seedBeats(lasting: Double(seedFixCount) * seedFixSeconds)
            var meta = WorkoutMetadata(sport: .run)
            meta.samples = seedSamples()
            meta.distanceMeters = 10_800
            meta.elevationGainMeters = 60
            meta.elevationLossMeters = 12
            meta.gpsPolyline = WorkoutAnalyzer.encodePolyline(track: track)
            meta.gpsFixTimes = WorkoutAnalyzer.encodeFixTimes(track: track)
            meta.splits = WorkoutAnalyzer.computeSplits(track: track, rrPoints: beats, startDate: start)
            var session = HRVSession(startDate: start, sessionType: .workout)
            session.endDate = end
            session.state = .complete
            session.workoutMetadata = meta
            session.rrSeries = RRSeries(points: beats, sessionId: session.id, startDate: start)
            return session
        }

        private static func seedTrack(from start: Date) -> [CLLocation] {
            (0 ..< seedFixCount).map { i in
                CLLocation(
                    coordinate: CLLocationCoordinate2D(latitude: 51.5074, longitude: -0.1278 + Double(i) * 0.000_65),
                    altitude: 20 + Double(i) * 0.25, horizontalAccuracy: 5, verticalAccuracy: 8,
                    timestamp: start.addingTimeInterval(Double(i) * seedFixSeconds)
                )
            }
        }

        /// Beats from 120 to 160 bpm across the run.
        private static func seedBeats(lasting seconds: Double) -> [RRPoint] {
            var points: [RRPoint] = []
            var tMs: Int64 = 0
            while Double(tMs) < seconds * 1_000 {
                let bpm = 120 + 40 * Double(tMs) / (seconds * 1_000)
                let rr = Int((60_000 / bpm).rounded())
                tMs += Int64(rr)
                points.append(RRPoint(t_ms: tMs, rr_ms: rr))
            }
            return points
        }

        private static func seedSamples() -> [WorkoutSample] {
            (0 ..< seedFixCount).map { i in
                let frac = Double(i) / Double(seedFixCount)
                return WorkoutSample(
                    offsetSec: i * Int(seedFixSeconds), heartRate: Int(120 + 40 * frac), distanceMeters: Double(i) * 45,
                    paceSecPerKm: 300 - 40 * frac, cadenceStepsPerMin: 168 + 6 * (frac - 0.5),
                    altitudeMeters: 100 + 60 * frac, alpha1: 1.15 - 0.6 * frac, mets: 8 + 4 * frac,
                    powerWatts: Int(220 + 60 * frac)
                )
            }
        }
    }
#endif
