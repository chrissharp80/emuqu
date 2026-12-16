import Foundation

/// Section 18.3, "Heights from the person's own barometer walks": keeping the
/// height map in step with the app's workouts.
extension VO2MaxCoordinator {
    /// The stored map, and the map with every barometer workout of the
    /// stored catalog added. A map holding a workout that is no longer in the
    /// archive is rebuilt, so a deleted workout leaves nothing behind.
    func streetHeights(adding previous: [VO2CatalogEntry]) async -> (stored: VO2StreetHeights, current: VO2StreetHeights) {
        let store = store
        let stored = await Task.detached(priority: .utility) { store.loadHeights() }.value
        let present = Set(archive.store.entries.map(\.sessionId))
        let start = stored.workouts.isSubset(of: present) ? stored : VO2StreetHeights()
        return (stored, await Self.addingBarometerWorkouts(previous, to: start, archive: archive))
    }

    /// Adds each barometer workout of `entries` the map does not hold yet,
    /// read off the main actor. One that cannot be read is tried next time.
    nonisolated static func addingBarometerWorkouts(_ entries: [VO2CatalogEntry], to heights: VO2StreetHeights, archive: SessionArchive) async -> VO2StreetHeights {
        let missing = entries.compactMap { entry -> UUID? in
            guard entry.heightSource == .barometer, case let .archive(id) = entry.source, !heights.workouts.contains(id) else { return nil }
            return id
        }
        guard !missing.isEmpty else { return heights }
        return await Task.detached(priority: .utility) { missing.reduce(heights) { adding(id: $1, to: $0, archive: archive) } }.value
    }

    nonisolated static func adding(id: UUID, to heights: VO2StreetHeights, archive: SessionArchive) -> VO2StreetHeights {
        guard let trace = archive.retrieveOrLog(id, caller: "VO2MaxCoordinator")?.workoutMetadata?.sensorTrace else { return heights }
        return heights.adding(VO2StreetHeights.points(trace), from: id)
    }

    /// Saved off the main actor, only when it changed.
    func saveStreetHeights(_ heights: VO2StreetHeights, replacing stored: VO2StreetHeights, generation: Int) async {
        guard heights != stored else { return }
        let store = store
        _ = await Task.detached(priority: .utility) {
            attempt("vo2Estimate.saveHeights") { try store.saveHeights(heights, generation: generation) }
        }.value
    }

    /// What an archive read says about the workout's heights.
    nonisolated static func heightSource(_ read: VO2ArchiveRead, mapKey: String) -> VO2HeightSource? {
        switch read {
        case .input(_, usesWatchRoute: true):
            return .watchRoute
        case let .input(input, usesWatchRoute: false):
            guard input.activity.isFoot else { return nil }
            return input.profile == .native ? .barometer : .storedTrack(mapKey: mapKey, digest: input.streetHeightsDigest)
        case .notUsed(.noAltitude), .notUsed(.noTimedTrack):
            return .storedTrack(mapKey: mapKey, digest: nil)
        case .notUsed, .unreadable:
            return nil
        }
    }

    nonisolated static func byRead(_ reads: [VO2ReadWorkout]) -> [VO2WorkoutSource: VO2CatalogEntry] {
        Dictionary(reads.map { ($0.entry.source, $0.entry) }, uniquingKeysWith: { first, _ in first })
    }

    /// A second pass reads only what the map changed; a reading offered on
    /// the first pass is kept.
    nonisolated static func keepingOffers(_ second: [VO2ReadWorkout], from first: [VO2ReadWorkout]) -> [VO2ReadWorkout] {
        let offers = Dictionary(first.compactMap { read in read.offeredReading.map { (read.entry.source, $0) } }, uniquingKeysWith: { first, _ in first })
        return second.map { read in
            var copy = read
            copy.offeredReading = read.offeredReading ?? offers[read.entry.source]
            return copy
        }
    }
}
