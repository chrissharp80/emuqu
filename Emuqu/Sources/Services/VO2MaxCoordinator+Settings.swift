import Foundation

extension VO2MaxCoordinator {
    /// The first use dates the feature; a maximum already in settings counts
    /// as typed in on that day, and a hand edit is dated the day it is
    /// noticed (section 18.3 item 4). A typed weight is dated the same way.
    /// A question waiting below a new maximum goes away.
    func noteSettingsChanges(now: Date = Date()) {
        let settings = settingsManager.settings
        var estimate = settings.vo2MaxEstimate
        if estimate.featureStartDate == nil { estimate.featureStartDate = now }
        Self.dateMaximum(settings.maxHR, in: &estimate, now: now)
        Self.dateTypedWeight(settings.bodyWeightKg, in: &estimate, now: now)
        if let question = estimate.pendingQuestion, let maxHR = settings.maxHR, question.reading <= maxHR { estimate.pendingQuestion = nil }
        writeOwn(estimate)
    }

    static func dateMaximum(_ maxHR: Int?, in estimate: inout VO2MaxEstimateSettings, now: Date) {
        guard maxHR != estimate.maxHeartRateDatedValue else { return }
        estimate.maxHeartRateDatedValue = maxHR
        estimate.maxHeartRateSetOn = maxHR == nil ? nil : now
        estimate.maxHeartRateSource = .typedOrAccepted
    }

    /// The first typed weight stands for all earlier history, so a person who
    /// never weighed themselves in Apple Health still has their workouts
    /// read; a later change is dated the day it is noticed.
    nonisolated static func dateTypedWeight(_ weight: Double?, in estimate: inout VO2MaxEstimateSettings, now: Date) {
        guard let weight, weight != estimate.typedWeights.last?.value else { return }
        let date = estimate.typedWeights.isEmpty ? Date.distantPast : now
        estimate.typedWeights.append(VO2DatedValue(date: date, value: weight))
    }

    /// Writes what the coordinator itself changed, and records it as seen so
    /// the write does not start a second recompute.
    func writeOwn(_ estimate: VO2MaxEstimateSettings) {
        guard estimate != settingsManager.settings.vo2MaxEstimate else { return }
        settingsManager.settings.vo2MaxEstimate = estimate
        lastRelevantSettings = VO2RelevantSettings(settingsManager.settings)
    }

    /// "Yes": the maximum heart rate setting becomes the reading, dated when
    /// it was recorded, and the estimate is rebuilt from the start.
    func acceptMaxHeartRate() {
        var settings = settingsManager.settings
        guard let question = settings.vo2MaxEstimate.pendingQuestion else { return }
        settings.maxHR = question.reading
        settings.vo2MaxEstimate.maxHeartRateDatedValue = question.reading
        settings.vo2MaxEstimate.maxHeartRateSetOn = question.recordedAt
        settings.vo2MaxEstimate.maxHeartRateSource = .typedOrAccepted
        settings.vo2MaxEstimate.pendingQuestion = nil
        settingsManager.settings = settings
    }

    /// "No": the setting stays, and the reading is kept as the highest refused.
    func refuseMaxHeartRate() {
        var estimate = settingsManager.settings.vo2MaxEstimate
        guard let question = estimate.pendingQuestion else { return }
        estimate.highestRefusedReading = max(estimate.highestRefusedReading ?? 0, Double(question.reading))
        estimate.pendingQuestion = nil
        settingsManager.settings.vo2MaxEstimate = estimate
    }

    /// The person-level inputs from settings plus Apple Health history. Typed
    /// weights join the Apple Health readings, each on its own date.
    func person(weights: [VO2DatedValue], appleResting: [VO2DatedValue], overnightLows: [VO2DatedValue]) -> VO2Person {
        let settings = settingsManager.settings
        let estimate = settings.vo2MaxEstimate
        return VO2Person(
            birthday: settings.birthday, isFemale: settings.biologicalSex == .female, setup: estimate.setup,
            setupDate: estimate.featureStartDate ?? Date(),
            maxHeartRate: VO2MaxHeartRateSetting(
                value: settings.maxHR, source: estimate.maxHeartRateSource, setOn: estimate.maxHeartRateSetOn,
                highestRefused: estimate.highestRefusedReading
            ),
            medications: estimate.medications, weights: (weights + estimate.typedWeights).sorted { $0.date < $1.date },
            appleResting: appleResting, overnightLows: overnightLows
        )
    }
}
