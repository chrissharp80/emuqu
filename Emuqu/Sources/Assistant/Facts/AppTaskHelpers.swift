import Foundation

/// Workouts Apple Health has and Emuqu doesn't, listed and imported as the
/// import sheet does (`HealthWorkoutImporter`).
@MainActor
struct AppTaskHealthImport {
    let services: FactServices

    private var appTaskHealthImporter: HealthWorkoutImporter {
        let health = services.healthKitManager
        return HealthWorkoutImporter(access: health.access, training: health.training, heartRate: health.heartRate)
    }

    func appTaskHealthList() async -> FactValue {
        guard let candidates = await appTaskHealthImporter.candidates(days: 30, archive: services.sessionArchive) else {
            return .missing(reason: .notYetComputed, detail: "Apple Health could not be read just now")
        }
        guard !candidates.isEmpty else { return .missing(reason: .notRecorded, detail: "every workout in Apple Health from the last 30 days is already in Emuqu") }
        return .list(candidates.map { candidate in
            var record: [String: FactValue] = [
                "date": .date(candidate.startDate), "sport": .string(candidate.sport.rawValue), "source": .string(candidate.sourceLabel),
                "duration_sec": .integer(Int(candidate.duration))
            ]
            if let distance = candidate.distanceMeters { record["distance_m"] = .double(distance) }
            return .record(record)
        })
    }

    func appTaskHealthImportOne(date: String?, sport: String?) async -> FactValue {
        guard let date, FactLocalDay.formatter().date(from: date) != nil else {
            return .missing(reason: .invalidParameter, detail: "import_health_workout needs `date` as YYYY-MM-DD")
        }
        guard let candidates = await appTaskHealthImporter.candidates(days: 30, archive: services.sessionArchive) else {
            return .missing(reason: .notYetComputed, detail: "Apple Health could not be read just now")
        }
        let day = FactLocalDay.formatter()
        let onDay = candidates.filter { candidate in
            day.string(from: candidate.startDate) == date && (sport.map { candidate.sport.rawValue.lowercased().contains($0.lowercased()) } ?? true)
        }
        guard onDay.count == 1, let candidate = onDay.first else {
            return .missing(reason: .invalidParameter, detail: onDay.isEmpty ? "no workout to import on \(date)" : "\(onDay.count) workouts on \(date); say which sport")
        }
        if let ask = importUnconfirmed(candidate) { return ask }
        return await appTaskHealthImport(candidate)
    }

    private func appTaskHealthImport(_ candidate: HealthWorkoutImporter.Candidate) async -> FactValue {
        switch await appTaskHealthImporter.session(for: candidate) {
        case let .session(session):
            if let failed = await appTaskHealthSave(session) { return failed }
            return .record(["done": .string("imported the workout"), "date": .date(candidate.startDate), "sport": .string(candidate.sport.rawValue), "source": .string(candidate.sourceLabel)])
        case .gone: return .missing(reason: .notRecorded, detail: "that workout is no longer in Apple Health")
        case .unanswered: return .missing(reason: .notYetComputed, detail: "Apple Health could not be read just now")
        }
    }

    /// The answer asking the user first, else nil once they confirmed
    /// importing `candidate`: the date and sport the model passed may come
    /// from what it read.
    private func importUnconfirmed(_ candidate: HealthWorkoutImporter.Candidate) -> FactValue? {
        let started = candidate.startDate.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened).locale(LanguageManager.appLocale))
        let question = String(
            localized: "Import the \(candidate.sport.displayName) from \(candidate.sourceLabel) on \(started) into your history?",
            bundle: LanguageManager.appBundle
        )
        let confirmations = AssistantMemoryNamespace.DestructiveActionContext.live(services)
        return confirmations.gate(action: "app.task.import_health_workout", target: candidate.id.uuidString, question: question)
    }

    /// Saved as the Apple Health import screen saves one; nil once saved.
    private func appTaskHealthSave(_ session: HRVSession) async -> FactValue? {
        let archive = services.sessionArchive
        do {
            _ = try await Task.detached { try archive.archiveRebuilt(session, requestingReupload: true) }.value
            return nil
        } catch {
            return .missing(reason: .internalError, detail: "the workout could not be saved: \(error.localizedDescription)")
        }
    }
}

/// The recording left on the Polar strap, as the Record tab's Recover Data
/// reads and downloads it.
@MainActor
struct AppTaskStrap {
    let services: FactServices

    func appTaskStrapStatus() async -> FactValue {
        guard let collector = services.collectorBox.collector else { return .missing(reason: .notYetComputed, detail: "the recorder is not ready yet") }
        await collector.polarManager.recording.checkForStoredExercises()
        let device = collector.polarManager.deviceRecording
        var record: [String: FactValue] = [
            "recording_waiting": .boolean(collector.offersStrapRecovery || device.hasStoredExercise),
            "recording_on_strap_now": .boolean(device.isRecordingOnDevice)
        ]
        if let date = device.storedExerciseDate { record["waiting_recording_started"] = .date(date) }
        return .record(record)
    }

    /// Downloads the strap's recording once the user says yes: Recover stops
    /// a recording still running on the strap, so it is never started
    /// without asking. The strap's listing is read fresh before each call,
    /// and the yes is bound to what it showed when the app asked
    /// (`strapTarget`): a yes never downloads a different recording.
    func appTaskStrapDownload() async -> FactValue {
        guard let collector = services.collectorBox.collector else { return .missing(reason: .notYetComputed, detail: "the recorder is not ready yet") }
        await collector.polarManager.recording.checkForStoredExercises()
        let device = collector.polarManager.deviceRecording
        let held = Self.strapTarget(
            strap: collector.polarManager.connectedDeviceId, recordingNow: device.isRecordingOnDevice,
            holdsRecording: device.hasStoredExercise, recordingStarted: device.storedExerciseDate
        )
        let question = String(
            localized: "Download the recording on your Polar strap? If the strap is still recording, this stops it.", bundle: LanguageManager.appBundle
        )
        if let ask = AssistantMemoryNamespace.DestructiveActionContext.live(services).gate(
            action: "app.task.download_strap_recording", target: held, question: question
        ) { return ask }
        return await Self.downloadStrapRecording(with: collector)
    }

    /// The confirmed download: the recording, filed for review, or why not.
    private static func downloadStrapRecording(with collector: RRCollector) async -> FactValue {
        do {
            guard let session = try await collector.recovery.recoverFromDevice() else {
                return .missing(reason: .notRecorded, detail: "the strap had no recording to download")
            }
            return .record([
                "done": .string("downloaded the recording; it is on the Record tab to review and accept"),
                "recording_started": .date(session.startDate)
            ])
        } catch {
            return .missing(reason: .internalError, detail: "the download failed: \(error.localizedDescription)")
        }
    }

    /// What a yes to the download is bound to: the connected strap, whether it
    /// is recording now, and the recording its listing holds.
    nonisolated static func strapTarget(strap: String?, recordingNow: Bool, holdsRecording: Bool, recordingStarted: Date?) -> String {
        let started = recordingStarted.map { String(Int($0.timeIntervalSince1970)) } ?? "none"
        return "\(strap ?? "no-strap")|recording:\(recordingNow)|stored:\(holdsRecording):\(started)"
    }
}

/// A PDF report made as the Send Report menu makes it, attached to an email
/// the user sends themselves.
@MainActor
struct AppTaskReport {
    let services: FactServices

    func appTaskReportEmail(kind raw: String?) async -> FactValue {
        let kind: MainTabView.SendReportKind = raw?.lowercased() == "workout" ? .workout : .recovery
        let archive = services.sessionArchive
        if kind != .workout, let refusal = HistoryExportGate.refusal(indexComplete: archive.hasCompleteIndex) {
            return .missing(reason: .notYetComputed, detail: refusal)
        }
        let inputs = appTaskReportInputs(kind: kind)
        guard kind == .workout ? inputs.workout != nil : inputs.recovery != nil else {
            return .missing(reason: .notRecorded, detail: kind == .workout ? "no workout to report on" : "no overnight reading to report on")
        }
        let metrics = services.trainingMetricsCache
        let outcome = await Task.detached(priority: .userInitiated) {
            await MainTabView.renderReport(
                kind: kind, inputs: MainTabView.withFullSessions(inputs, kind: kind, archive: archive),
                liveLoadSnapshot: await TrainingLoadRegistry.liveRefreshed(from: metrics, reading: inputs.reading)
            )
        }.value
        return appTaskReportStage(outcome, kind: kind)
    }

    /// The finished PDF into an email draft for the user to send.
    private func appTaskReportStage(_ outcome: MainTabView.RenderOutcome, kind: MainTabView.SendReportKind) -> FactValue {
        switch outcome {
        case let .ok(url):
            let settings = services.settingsManager.settings
            services.assistantEmailBridge.stage(AssistantEmailDraft(
                subject: String(localized: "Emuqu report", bundle: LanguageManager.appBundle), body: "",
                recipients: settings.resolvedTrainingEmailRecipient.map { [$0] } ?? [], ccRecipients: settings.resolvedDefaultEmailCC, attachmentURL: url
            ))
            return .record(["done": .string("made the \(kind.rawValue) report and opened an email with it attached, for the user to send")])
        case let .failed(message):
            return .missing(reason: .internalError, detail: "the report could not be made: \(message)")
        }
    }

    private func appTaskReportInputs(kind: MainTabView.SendReportKind) -> MainTabView.SendReportInputs {
        let settings = services.settingsManager.settings
        let archive = services.sessionArchive
        let night = OvernightArchive.latest(archive, scoredOnly: true)
        let workoutEntry = archive.store.entries.filter { $0.sessionType == .workout }.max { $0.date < $1.date }
        let tracker = services.baselineTracker
        return MainTabView.SendReportInputs(
            recovery: night, workout: workoutEntry.flatMap { archive.retrieveLightweightOrLog($0.sessionId) }, pair: nil, recentOvernight: [],
            baselineStats: night.map { tracker.recoveryBaselineStats(excludingNightOf: $0, sleepSchedule: settings.sleepSchedule) } ?? tracker.recoveryBaselineStats,
            maxHR: settings.effectiveMaxHR, restingHR: settings.effectiveRestingHR, lthr: settings.effectiveLTHR,
            units: UnitsPreferenceStore.current.resolved, sleepSchedule: settings.sleepSchedule, temperatureUnit: settings.temperatureUnit, settings: settings
        )
    }
}
