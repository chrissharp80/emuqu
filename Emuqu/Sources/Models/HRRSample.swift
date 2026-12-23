import Foundation

// MARK: - HRR Sample

/// Heart-rate recovery sample captured in the minutes after a session ends.
/// Tagged with provenance so UI and analysis can trust strap-derived values
/// above Watch-derived or Apple-computed values when merging.
struct HRRSample: Codable, Equatable {
    enum Provenance: String, Codable {
        case strap              // Computed from Polar RR stream
        case watchSamples       // Computed from HealthKit HR samples (typically Apple Watch)
        case healthKitComputed  // Read directly from HKQuantityTypeIdentifier.heartRateRecoveryOneMinute
    }

    /// Seconds after the user tapped Stop.
    let offsetSec: Int
    /// Heart rate at the sample point (bpm).
    let hr: Int
    /// Drop from `peakHR`, the heart rate at Stop, to this sample (bpm).
    /// Negative if HR hasn't fallen. Always measured from Stop, whichever
    /// reference the workout shows (`shownDrop`), so a build that does not
    /// know the peak reference reads it as it always has.
    let drop: Int
    /// The heart rate when the workout stopped
    /// (`WorkoutRecorder.heartRateAtStop`), the reference `drop` is measured
    /// from. Named for the peak of the exercise test the measure comes from
    /// (Cole 1999), which is where that test ends.
    let peakHR: Int
    let provenance: Provenance
    /// The workout's highest per-second heart rate, the "Peak HR" its
    /// summary shows. Nil on a reading stored before it was kept, which is
    /// shown from Stop whatever Settings says: its drop is not worked out
    /// again from other data.
    var sessionPeakHR: Int?
    /// The reference the drop is shown from: Settings' choice at the time of
    /// reading (`UserSettings.hrrBaseline`), set by
    /// `WorkoutMetadata.hrrReadings(shownFrom:)`. Not stored.
    var shownFrom: HRRBaseline = .stop

    enum CodingKeys: String, CodingKey {
        case offsetSec, hr, drop, peakHR, provenance, sessionPeakHR
    }

    /// The reference this reading is shown from: the peak when Settings
    /// asks for it and the reading kept the peak.
    var measuredFrom: HRRBaseline {
        shownFrom == .peak && sessionPeakHR != nil ? .peak : .stop
    }

    /// The heart rate the shown drop is measured from.
    var referenceHR: Int {
        guard measuredFrom == .peak, let sessionPeakHR else { return peakHR }
        return sessionPeakHR
    }

    /// The drop shown for this reading: from the reference it is measured
    /// from (`measuredFrom`).
    var shownDrop: Int { referenceHR - hr }

    /// The drop measured from `reference`, or nil when the reading kept no
    /// peak.
    func drop(from reference: HRRBaseline) -> Int? {
        switch reference {
        case .stop: drop
        case .peak: sessionPeakHR.map { $0 - hr }
        }
    }
}

/// The heart rate a workout's recovery drops are measured from.
enum HRRBaseline: String, Codable, Sendable {
    /// The heart rate when exercise stopped: the reference of Cole 1999's
    /// 12 bpm convention, of Garmin's recovery heart rate and of Apple's
    /// Cardio Recovery.
    case stop
    /// The workout's highest per-second heart rate, the "Peak HR" its summary
    /// shows. No published cut-off is measured from it, so readings shown
    /// from it are not graded.
    case peak
}

// MARK: - Convenience accessors on HRRSample collections

extension [HRRSample] {
    /// The canonical HRR@60s reading, preferring strap-derived over Watch over
    /// HealthKit-computed when more than one provenance is present.
    var bestAtOneMinute: HRRSample? { best(near: 60) }

    /// Same idea for 2-minute mark.
    var bestAtTwoMinutes: HRRSample? { best(near: 120) }

    /// The reference this workout's drops are shown from. Every reading of
    /// one workout shares it.
    var measuredFrom: HRRBaseline { first?.measuredFrom ?? .stop }

    /// The 1-minute reading the conventional bands (8 / 12 / 18 / 25 bpm)
    /// are read against: only one measured from Stop, the reference they
    /// were set on (register `hrr-12bpm-band`). Nil for a workout measured
    /// from its peak (register `hrr-from-session-peak`), which is shown
    /// without a grade.
    var gradedAtOneMinute: HRRSample? {
        guard let one = bestAtOneMinute, one.measuredFrom == .stop else { return nil }
        return one
    }

    /// The heart rate rose again between the 1- and 2-minute readings: the
    /// user was moving again after Stop, so the 2-minute reading is no
    /// recovery reading. Apple's one-minute value carries a derived rate, so
    /// it is not compared.
    var roseAfterFirstMinute: Bool {
        guard let one = bestAtOneMinute, let two = bestAtTwoMinutes,
              one.provenance != .healthKitComputed else { return false }
        return two.hr > one.hr
    }

    /// The 2-minute reading as a recovery reading: nil when the heart rate
    /// rose again after the first minute (`roseAfterFirstMinute`).
    var recoveryAtTwoMinutes: HRRSample? {
        roseAfterFirstMinute ? nil : bestAtTwoMinutes
    }

    /// Within the tolerance the capture stores readings by.
    private func best(near offset: Int) -> HRRSample? {
        let within = filter { HRRSample.isReading(atOffset: $0.offsetSec, for: offset) }
        let order: [HRRSample.Provenance] = [.strap, .watchSamples, .healthKitComputed]
        return order.lazy.compactMap { prov in within.first { $0.provenance == prov } }.first
    }
}

extension [HRRSample] {
    /// The readings shown from `baseline` (`HRRSample.shownFrom`).
    func shown(from baseline: HRRBaseline) -> [HRRSample] {
        map { sample in
            var shown = sample
            shown.shownFrom = baseline
            return shown
        }
    }
}

extension WorkoutMetadata {
    /// The workout's HRR readings as Settings shows them (`baseline`). Every
    /// place that shows a drop reads them through here. A workout stored
    /// before the peak was kept reads from Stop.
    func hrrReadings(shownFrom baseline: HRRBaseline) -> [HRRSample]? {
        hrrSamples?.shown(from: baseline)
    }
}
