import Foundation
import HealthKit

/// HealthKit queries about vitals and daily activity: respiratory rate, wrist
/// temperature, blood oxygen, steps, distance, flights.
///
/// A value over the parts it uses: queries run through `access`, heart-rate
/// reads use `heartRate`'s predicate, and the vitals observers live in
/// `observation`.
@MainActor
struct VitalsHealthQueries {
    let access: HealthKitAccess
    let heartRate: HeartRateHealthQueries
    let observation: HealthObservation

}

extension VitalsHealthQueries {
    /// Fetch recovery vitals from last night's sleep (or a specific night for historical sessions)
    /// - Parameter referenceDate: Anchor date for the vitals query window. Defaults to now.
    ///   For historical sessions, pass the session's end date to fetch that night's vitals.
    func fetchRecoveryVitals(relativeTo referenceDate: Date = Date()) async -> HealthKitManager.RecoveryVitals {
        async let respRate = fetchRespiratoryRate(relativeTo: referenceDate)
        async let respBaseline = fetchRespiratoryRateBaseline(relativeTo: referenceDate)
        async let spo2 = fetchOxygenSaturation(relativeTo: referenceDate)
        async let spo2Min = fetchOxygenSaturationMin(relativeTo: referenceDate)
        async let temp = fetchWristTemperature(relativeTo: referenceDate)
        async let tempBaseline = fetchWristTemperatureBaseline(relativeTo: referenceDate)
        async let rhr = fetchRestingHeartRate(relativeTo: referenceDate)

        return await HealthKitManager.RecoveryVitals(
            respiratoryRate: respRate,
            respiratoryRateBaseline: respBaseline,
            oxygenSaturation: spo2,
            oxygenSaturationMin: spo2Min,
            wristTemperature: temp,
            wristTemperatureBaseline: tempBaseline,
            restingHeartRate: rhr,
            restingHeartRateSource: .appleResting
        )
    }

    /// Fetch respiratory rate for the night before a reference date: the mean
    /// of every sample in the trailing 24-hour window ending at the reference
    /// date (clamped to now), so a night with many samples is represented
    /// whole, not by its last few.
    private func fetchRespiratoryRate(relativeTo referenceDate: Date = Date()) async -> Double? {
        guard access.isAvailable, let respType = HKTypes.quantity(.respiratoryRate) else { return nil }
        let predicate = Self.vitalsWindow(hours: 24, relativeTo: referenceDate)
        let sortDescriptor = NSSortDescriptor(key: HKSampleSortIdentifierEndDate, ascending: false)
        return await access.runBoundedQuery(timeout: HealthKitAccess.vitalsQueryTimeoutSec) { resolve in
            HKSampleQuery(
                sampleType: respType,
                predicate: predicate,
                limit: HKObjectQueryNoLimit,
                sortDescriptors: [sortDescriptor]
            ) { _, samples, error in
                resolve(Self.meanRespiratoryRate(samples: samples, error: error))
            }
        }
    }

    /// Trailing window of `hours` ending at the reference date, clamped to now.
    /// Every vitals read shares this shape.
    nonisolated private static func vitalsWindow(hours: Int, relativeTo referenceDate: Date) -> NSPredicate {
        let windowEnd = min(referenceDate, Date())
        // No force-unwrap: fall back to an empty window.
        let windowStart = Calendar.current.date(byAdding: .hour, value: -hours, to: windowEnd) ?? windowEnd
        return HKQuery.predicateForSamples(withStart: windowStart, end: windowEnd, options: .strictStartDate)
    }

    /// The `days` before tonight's 24-hour reading window: ends where
    /// `vitalsWindow(hours: 24, ...)` begins, so a baseline built on it never
    /// contains the reading it is compared with.
    nonisolated private static func priorNightsWindow(days: Int, relativeTo referenceDate: Date) -> NSPredicate {
        let tonightStart = min(referenceDate, Date()).addingTimeInterval(-24 * 3600)
        let windowStart = Calendar.current.date(byAdding: .day, value: -days, to: tonightStart) ?? tonightStart
        return HKQuery.predicateForSamples(withStart: windowStart, end: tonightStart, options: .strictStartDate)
    }

    /// The last-known-good baseline caches stand in for today's value when
    /// HealthKit is locked, so only a baseline read for today may refresh
    /// them: a historical reanalysis would otherwise store a past night's
    /// baseline under today's timestamp.
    nonisolated private static func refreshesBaselineCache(relativeTo referenceDate: Date) -> Bool {
        Calendar.current.isDateInToday(referenceDate)
    }

    /// The cached baseline stands in only for a reading of today: the cache
    /// holds the latest baseline, and a historical reanalysis scored against
    /// it would compare an old night with a different week. A past night
    /// with no HealthKit baseline has none.
    nonisolated private static func cachedBaselineIfToday(_ cached: Double?, relativeTo referenceDate: Date) -> Double? {
        refreshesBaselineCache(relativeTo: referenceDate) ? cached : nil
    }

    nonisolated private static func meanRespiratoryRate(samples: [HKSample]?, error: Error?) -> Double? {
        if let error {
            debugLog("[HealthKitManager] Respiratory rate query error: \(error.localizedDescription)")
            return nil
        }
        guard let samples = samples as? [HKQuantitySample], !samples.isEmpty else {
            debugLog("[HealthKitManager] No respiratory rate samples found in 24h window")
            return nil
        }
        let perMinute = HKUnit.count().unitDivided(by: .minute())
        return samples.map { $0.quantity.doubleValue(for: perMinute) }.reduce(0, +) / Double(samples.count)
    }

    /// Fetch the respiratory rate baseline: the mean of the 7 days BEFORE the
    /// night being read (`priorNightsWindow`), so tonight's own rate is not
    /// averaged into the baseline it is compared with.
    ///
    /// Always tries HealthKit first. On success for today, the value is persisted to
    /// `RespiratoryBaselineCache` so future callers can fall back to it when
    /// HK is unreachable (e.g. morning processing on a still-locked phone,
    /// which returns `errorDatabaseInaccessible`). When HK returns nil/error
    /// for today's reading, the cached value is returned — a baseline from a
    /// few days ago is the same physiology as today's, and far better than a
    /// frozen "no data" label. A historical reading gets no cached stand-in
    /// (`cachedBaselineIfToday`).
    private func fetchRespiratoryRateBaseline(relativeTo referenceDate: Date = Date()) async -> Double? {
        guard access.isAvailable, let respType = HKTypes.quantity(.respiratoryRate) else {
            return Self.cachedBaselineIfToday(RespiratoryBaselineCache.read()?.value, relativeTo: referenceDate)
        }
        let predicate = Self.priorNightsWindow(days: 7, relativeTo: referenceDate)
        let liveValue: Double? = await access.runBoundedQuery(timeout: HealthKitAccess.vitalsQueryTimeoutSec) { resolve in
            HKSampleQuery(
                sampleType: respType, predicate: predicate, limit: HKObjectQueryNoLimit, sortDescriptors: nil
            ) { _, samples, error in
                resolve(Self.respiratoryBaselineValue(samples: samples, error: error))
            }
        }
        if let liveValue {
            if Self.refreshesBaselineCache(relativeTo: referenceDate) { RespiratoryBaselineCache.write(value: liveValue) }
            return liveValue
        }
        return Self.cachedBaselineIfToday(RespiratoryBaselineCache.read()?.value, relativeTo: referenceDate)
    }

    nonisolated private static func respiratoryBaselineValue(samples: [HKSample]?, error: Error?) -> Double? {
        if let error {
            debugLog("[HealthKitManager] Respiratory baseline query error: \(error.localizedDescription)")
            return nil
        }
        let unit = HKUnit.count().unitDivided(by: .minute())
        let readings = (samples as? [HKQuantitySample] ?? []).map { (end: $0.endDate, value: $0.quantity.doubleValue(for: unit)) }
        guard let mean = VitalsScoring.baselineMean(readings) else {
            debugLog("[HealthKitManager] Respiratory baseline: too few nights in the 7-day window")
            return nil
        }
        return mean
    }

    /// Fetch oxygen saturation around a reference date
    private func fetchOxygenSaturation(relativeTo referenceDate: Date = Date()) async -> Double? {
        guard access.isAvailable, let spo2Type = HKTypes.quantity(.oxygenSaturation) else { return nil }
        let predicate = Self.vitalsWindow(hours: 24, relativeTo: referenceDate)
        return await access.runBoundedQuery(timeout: HealthKitAccess.vitalsQueryTimeoutSec) { resolve in
            HKStatisticsQuery(
                quantityType: spo2Type,
                quantitySamplePredicate: predicate,
                options: .discreteAverage
            ) { _, statistics, error in
                resolve(Self.spo2Percent(statistics?.averageQuantity(), error: error, label: "SpO2 query error", logMiss: true))
            }
        }
    }

    /// Fetch minimum SpO2 around a reference date
    private func fetchOxygenSaturationMin(relativeTo referenceDate: Date = Date()) async -> Double? {
        guard access.isAvailable, let spo2Type = HKTypes.quantity(.oxygenSaturation) else { return nil }
        let predicate = Self.vitalsWindow(hours: 24, relativeTo: referenceDate)
        return await access.runBoundedQuery(timeout: HealthKitAccess.vitalsQueryTimeoutSec) { resolve in
            HKStatisticsQuery(
                quantityType: spo2Type,
                quantitySamplePredicate: predicate,
                options: .discreteMin
            ) { _, statistics, error in
                resolve(Self.spo2Percent(statistics?.minimumQuantity(), error: error, label: "SpO2 min query error", logMiss: false))
            }
        }
    }

    /// HealthKit reports SpO2 as a fraction; the app displays a percentage.
    nonisolated private static func spo2Percent(_ quantity: HKQuantity?, error: Error?, label: String, logMiss: Bool) -> Double? {
        if let error {
            logSpO2Error(error, label: label)
            return nil
        }
        guard let value = quantity?.doubleValue(for: .percent()) else {
            if logMiss { debugLog("[HealthKitManager] No SpO2 data found in 24h window") }
            return nil
        }
        return value * 100
    }

    /// "No data available" is the dominant case for users who haven't taken an
    /// SpO2 reading in the last 24h — not a real error. Demoted to debug so the
    /// release log isn't fingerprinting that the user lacks SpO2 data and so
    /// triage logs aren't drowned in routine misses.
    nonisolated private static func logSpO2Error(_ error: Error, label: String) {
        let nsError = error as NSError
        let isMissingData = nsError.domain == HKErrorDomain
            && nsError.code == HKError.Code.errorNoData.rawValue
        guard !isMissingData else { return }
        debugLog("[HealthKitManager] \(label): \(error.localizedDescription)", level: .warning)
    }

    /// Fetch wrist temperature deviation around a reference date (iOS 16+)
    private func fetchWristTemperature(relativeTo referenceDate: Date = Date()) async -> Double? {
        guard access.isAvailable, #available(iOS 16.0, *),
              let tempType = HKTypes.quantity(.appleSleepingWristTemperature)
        else { return nil }
        let sortDescriptor = NSSortDescriptor(key: HKSampleSortIdentifierEndDate, ascending: false)
        let predicate = Self.vitalsWindow(hours: 24, relativeTo: referenceDate)
        return await access.runBoundedQuery(timeout: HealthKitAccess.vitalsQueryTimeoutSec) { resolve in
            HKSampleQuery(
                sampleType: tempType,
                predicate: predicate,
                limit: 1,
                sortDescriptors: [sortDescriptor]
            ) { _, samples, error in
                resolve(Self.latestWristTemperatureDeviation(samples: samples, error: error))
            }
        }
    }

    nonisolated private static func latestWristTemperatureDeviation(samples: [HKSample]?, error: Error?) -> Double? {
        if let error {
            debugLog("[HealthKitManager] Wrist temp query error: \(error.localizedDescription)")
            return nil
        }
        guard let sample = samples?.first as? HKQuantitySample else {
            debugLog("[HealthKitManager] No wrist temp samples found in 24h window")
            return nil
        }
        let deviation = wristTemperatureDeviation(sample.quantity.doubleValue(for: .degreeCelsius()))
        if deviation == nil {
            debugLog("[HealthKitManager] Wrist temp value out of expected range, ignoring")
        }
        return deviation
    }

    /// Puts a sample on one scale: values that already look like a deviation
    /// (-5 to +5°C) are kept, absolute readings (≈ 33-38°C) are offset by a
    /// fixed 36.5°C. That offset is a common scale, NOT a personal baseline: a
    /// reading only becomes a deviation from the user's own norm once the
    /// baseline (normalised the same way) is subtracted, which the recovery
    /// score does. Anything outside both ranges is not a temperature we can
    /// interpret.
    nonisolated private static func wristTemperatureDeviation(_ temp: Double) -> Double? {
        if temp >= -5, temp <= 5 { return temp }
        if temp >= 30, temp <= 42 { return temp - 36.5 }
        return nil
    }

    /// Fetch the wrist temperature baseline: the mean of the 7 days BEFORE the
    /// night being read, normalised the same way as that night's reading.
    ///
    /// The recovery score reads wrist temperature as tonight minus this value
    /// (`RecoveryScoreCalculator.wristTemperatureAgainstPersonalBaseline`). The
    /// window stops where tonight's 24-hour reading window starts, so tonight's
    /// own sample is not averaged into the baseline it is compared with.
    ///
    /// Same caching behavior as `fetchRespiratoryRateBaseline`: writes the
    /// last-known-good value to `WristTemperatureBaselineCache` on success for
    /// today and falls back to it when HK is unreachable, for today's reading
    /// only.
    private func fetchWristTemperatureBaseline(relativeTo referenceDate: Date = Date()) async -> Double? {
        guard access.isAvailable, #available(iOS 16.0, *),
              let tempType = HKTypes.quantity(.appleSleepingWristTemperature)
        else { return Self.cachedBaselineIfToday(WristTemperatureBaselineCache.read()?.value, relativeTo: referenceDate) }
        let sortDescriptor = NSSortDescriptor(key: HKSampleSortIdentifierEndDate, ascending: false)
        let predicate = Self.priorNightsWindow(days: 7, relativeTo: referenceDate)
        let liveValue: Double? = await access.runBoundedQuery(timeout: HealthKitAccess.vitalsQueryTimeoutSec) { resolve in
            HKSampleQuery(
                sampleType: tempType,
                predicate: predicate,
                limit: HKObjectQueryNoLimit,
                sortDescriptors: [sortDescriptor]
            ) { _, samples, error in
                resolve(Self.meanWristTemperatureDeviation(samples: samples, error: error))
            }
        }
        if let liveValue {
            if Self.refreshesBaselineCache(relativeTo: referenceDate) { WristTemperatureBaselineCache.write(value: liveValue) }
            return liveValue
        }
        return Self.cachedBaselineIfToday(WristTemperatureBaselineCache.read()?.value, relativeTo: referenceDate)
    }

    /// Normalises each sample the same way `fetchWristTemperature` does, then
    /// averages whatever survived (`VitalsScoring.baselineMean`).
    nonisolated private static func meanWristTemperatureDeviation(samples: [HKSample]?, error: Error?) -> Double? {
        if let error {
            debugLog("[HealthKitManager] Wrist temp baseline query error: \(error.localizedDescription)")
            return nil
        }
        let deviations = (samples as? [HKQuantitySample] ?? []).compactMap { sample in
            wristTemperatureDeviation(sample.quantity.doubleValue(for: .degreeCelsius())).map { (end: sample.endDate, value: $0) }
        }
        guard let mean = VitalsScoring.baselineMean(deviations) else {
            debugLog("[HealthKitManager] Wrist temp baseline: too few nights in the 7-day window")
            return nil
        }
        return mean
    }
}
