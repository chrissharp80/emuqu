import Foundation

// `vitals.hr_now`: the newest heart-rate sample of the last ten minutes,
// told apart from an Apple Health read that went unanswered.

extension VitalsNamespace {
    /// How far back a reading still counts as "right now", in seconds.
    static let heartRateNowWindowSec: TimeInterval = 600
    /// The ceiling on the `vitals.hr_now` read, in seconds.
    static let heartRateNowTimeoutSec: Double = 5

    /// `vitals.hr_now` from `read` (the samples of the last
    /// `heartRateNowWindowSec`): the newest sample as a record. An empty
    /// answer and a read Health answered with none are `.notRecorded`, each
    /// with its own advice; any other failure and a read that does not
    /// finish within `timeout` are unanswered (`.notYetComputed`).
    static func heartRateNowFromRead(
        now: Date, timeout: Double = heartRateNowTimeoutSec,
        read: @escaping @Sendable () async throws -> [HeartRateSample]
    ) async -> FactValue {
        let noSample = "no HR sample in the last 10 minutes — wear your Apple Watch or start a workout to get a live reading"
        switch await HealthFactAnswer.boundedRead(seconds: timeout, read) {
        case nil: return HealthFactAnswer.unanswered
        case let .failure(error)?:
            let accessOff = "Apple Health heart-rate access is off for Emuqu — turn it on in Settings → Privacy & Security → Health → Emuqu"
            return HealthFactAnswer.missing(forFailure: error, noneDetail: TrainingHealthQueries.isUnauthorizedAnswer(error) ? accessOff : noSample)
        case let .success(samples)?:
            guard let latest = samples.max(by: { $0.date < $1.date }) else { return .missing(reason: .notRecorded, detail: noSample) }
            return .record([
                "bpm": .double(latest.hr), "observed_at": .date(latest.date),
                "age_seconds": .double(now.timeIntervalSince(latest.date)), "source": .string(latest.source)
            ])
        }
    }
}
