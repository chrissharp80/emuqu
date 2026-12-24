import Foundation

extension VO2MaxCoordinator {
    /// The first use dates the feature; a maximum already in settings counts
    /// as typed in on that day, and a hand edit is dated the day it is
    /// noticed (section 18.3 item 4). The Settings weight is dated the same
    /// way, marked when Settings filled it from Apple Health.
    /// A question waiting below a new maximum goes away.
    func noteSettingsChanges(now: Date = Date()) {
        let settings = settingsManager.settings
        var estimate = settings.vo2MaxEstimate
        if estimate.featureStartDate == nil { estimate.featureStartDate = now }
        Self.dateMaximum(settings.maxHR, in: &estimate, now: now)
        Self.dateTypedWeight(settings.bodyWeightKg, filledFromAppleHealth: settings.bodyWeightIsFromHealth, in: &estimate, now: now)
        if let question = estimate.pendingQuestion, let maxHR = settings.maxHR, question.reading <= maxHR { estimate.pendingQuestion = nil }
        let movedOverride = Self.movingOverride(settings.vo2MaxOverride, into: &estimate, now: now)
        writeOwn(estimate)
        if movedOverride { settingsManager.settings.vo2MaxOverride = nil }
    }

    /// The retired VO2max override field becomes a lab test the estimate is
    /// anchored by, dated the day it is moved (the field kept no date), so a
    /// value typed there still counts. True when one was moved.
    static func movingOverride(_ override: Double?, into estimate: inout VO2MaxEstimateSettings, now: Date) -> Bool {
        guard let override, override > 0 else { return false }
        estimate.anchors.append(VO2Anchor(id: "settings-override-\(Int(now.timeIntervalSince1970))", date: now, kind: .labTreadmill(vo2max: override), altitudeMeters: nil))
        debugLog("[VO2] Moved the Settings VO2max override into the estimate as a lab test")
        return true
    }

    static func dateMaximum(_ maxHR: Int?, in estimate: inout VO2MaxEstimateSettings, now: Date) {
        guard maxHR != estimate.maxHeartRateDatedValue else { return }
        estimate.maxHeartRateDatedValue = maxHR
        estimate.maxHeartRateSetOn = maxHR == nil ? nil : now
        estimate.maxHeartRateSource = .typedOrAccepted
    }

    /// The first Settings weight stands for all earlier history, so a person
    /// who never weighed themselves in Apple Health still has their workouts
    /// read; a later change is dated the day it is noticed. Each is marked
    /// with whether Settings filled it from Apple Health
    /// (`UserSettings.bodyWeightIsFromHealth`).
    nonisolated static func dateTypedWeight(
        _ weight: Double?, filledFromAppleHealth: Bool, in estimate: inout VO2MaxEstimateSettings, now: Date
    ) {
        guard let weight, weight != estimate.typedWeights.last?.value else { return }
        let date = estimate.typedWeights.isEmpty ? Date.distantPast : now
        estimate.typedWeights.append(VO2SettingsWeight(date: date, value: weight, filledFromAppleHealth: filledFromAppleHealth))
    }

    /// Records where each Settings weight dated before the mark was kept
    /// came from, so a typed one is backed up to iCloud again
    /// (`UserSettings.withoutHealthFilledProfile`). Apple Health is read
    /// only while such a weight remains. Nothing changes when the read goes
    /// unanswered or answers with no reading (access may be off).
    func markWeightsSavedWithoutSource() async {
        guard settingsManager.settings.vo2MaxEstimate.typedWeights.contains(where: { $0.filledFromAppleHealth == nil }),
              let readings = await health.bodyMassHistory() else { return }
        var estimate = settingsManager.settings.vo2MaxEstimate
        estimate.typedWeights = Self.markingSource(of: estimate.typedWeights, against: readings)
        writeOwn(estimate)
    }

    /// The weights with each unmarked one marked: from Apple Health when
    /// any of its readings is within 0.05 kg of it, so a typed weight that
    /// happens to equal one stays off iCloud too; typed when none is. Left
    /// unmarked when Apple
    /// Health holds no reading, since a weight it filled cannot be told from
    /// a typed one then.
    nonisolated static func markingSource(of weights: [VO2SettingsWeight], against readings: [VO2DatedValue]) -> [VO2SettingsWeight] {
        guard !readings.isEmpty else { return weights }
        return weights.map { weight in
            guard weight.filledFromAppleHealth == nil else { return weight }
            var marked = weight
            marked.filledFromAppleHealth = readings.contains { abs($0.value - weight.value) < 0.05 }
            return marked
        }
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
            medications: estimate.medications, weights: (weights + estimate.typedWeights.map(\.dated)).sorted { $0.date < $1.date },
            appleResting: appleResting, overnightLows: overnightLows
        )
    }
}
