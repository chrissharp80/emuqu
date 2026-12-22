// Observing Apple Health for new vitals samples after an Apple Watch sync.

import Foundation
import HealthKit

extension VitalsHealthQueries {
    /// Start observing HealthKit for new vitals samples (Apple Watch sync).
    /// Apple Watch writes overnight respiratory rate, SpO2, wrist temperature,
    /// and resting HR MINUTES to HOURS after sleep ends — long after the user
    /// has tapped "I'm Up" and the vitalsSnapshot was captured. Each time
    /// another source's sample arrives, `vitalsDataVersion` is incremented:
    /// `VitalsBackfillCoordinator` fills the recent nights' stored snapshots,
    /// and open screens re-fetch what they show.
    /// Started at launch, so it runs whether or not the night was streamed;
    /// starting again replaces the running queries.
    func startObservingVitalsData() {
        guard access.isAvailable else { return }
        stopObservingVitalsData()
        for type in Self.observedVitalsTypes() {
            observeVitalsType(type)
        }
    }

    nonisolated private static func observedVitalsTypes() -> [HKQuantityType] {
        var types: [HKQuantityType] = []
        if let t = HKQuantityType.quantityType(forIdentifier: .respiratoryRate) { types.append(t) }
        if let t = HKQuantityType.quantityType(forIdentifier: .oxygenSaturation) { types.append(t) }
        if let t = HKQuantityType.quantityType(forIdentifier: .restingHeartRate) { types.append(t) }
        if #available(iOS 16.0, *) {
            if let t = HKQuantityType.quantityType(forIdentifier: .appleSleepingWristTemperature) { types.append(t) }
        }
        return types
    }

    /// Watched through `HealthSampleWatch`, which reads what was added since
    /// the last read, across launches, and leaves out the app's own samples:
    /// the resting heart rate Emuqu exports is not new data, and must not set
    /// off a re-fetch.
    ///
    /// No background delivery: a fire bumps a version the open screens and
    /// the vitals backfill watch, and the backfill also runs each time the
    /// app becomes active, so waking the app in the background for it would
    /// spend battery for nothing. Delivery enabled by earlier builds is
    /// turned off; samples that arrive meanwhile are read on the next launch.
    private func observeVitalsType(_ type: HKQuantityType) {
        let query = HealthSampleWatch.observerQuery(
            for: type, anchorKey: "HealthSampleWatch.vitalsAnchor.\(type.identifier).v1", store: access.store
        ) { [weak observation] _ in
            guard let observation else { return }
            await MainActor.run { observation.vitalsDataVersion += 1 }
        }
        observation.vitalsObserverQueries.append(query)
        access.store.execute(query)
        let typeName = type.identifier
        access.store.disableBackgroundDelivery(for: type) { @Sendable success, error in
            guard !success else { return }
            debugLog("[HealthKitManager] Background delivery for \(typeName) not turned off: \(error?.localizedDescription ?? "no error given")")
        }
    }

    /// Stop observing all vitals data queries.
    func stopObservingVitalsData() {
        for query in observation.vitalsObserverQueries {
            access.store.stop(query)
        }
        observation.vitalsObserverQueries.removeAll()
    }
}
