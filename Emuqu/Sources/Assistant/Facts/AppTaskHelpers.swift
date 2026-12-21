import Foundation

/// Workouts Apple Health has and Emuqu doesn't, listed and imported as the
/// import sheet does (`HealthWorkoutImporter`).
@MainActor
struct AppTaskHealthImport {
    let services: FactServices

    /// The importer and the archive it compares with and saves to; nil for a
    /// provider not given Apple Health (`FactServices.healthKitManager`).
    private var healthImport: (importer: HealthWorkoutImporter, archive: SessionArchive)? {
        guard let health = services.healthKitManager, let archive = services.archive.appleHealthImportArchive else { return nil }
        return (HealthWorkoutImporter(access: health.access, training: health.training, heartRate: health.heartRate), archive)
    }

    private static let withheld = AppleHealthWithheld.answer("Apple Health's workouts")

    func appTaskHealthList() async -> FactValue {
        guard let healthImport else { return Self.withheld }
        guard let candidates = await healthImport.importer.candidates(days: 30, archive: healthImport.archive) else {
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
        guard let healthImport else { return Self.withheld }
        guard let candidates = await healthImport.importer.candidates(days: 30, archive: healthImport.archive) else {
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
        return await appTaskHealthImport(candidate, with: healthImport)
    }

    private func appTaskHealthImport(
        _ candidate: HealthWorkoutImporter.Candidate, with healthImport: (importer: HealthWorkoutImporter, archive: SessionArchive)
    ) async -> FactValue {
        switch await healthImport.importer.session(for: candidate) {
        case let .session(session):
            if let failed = await appTaskHealthSave(session, to: healthImport.archive) { return failed }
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
    private func appTaskHealthSave(_ session: HRVSession, to archive: SessionArchive) async -> FactValue? {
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

/// A report opened on the Reports screen, as the Dashboard's report menu
/// opens it; the user previews, emails or copies it there.
@MainActor
struct AppTaskReport {
    let services: FactServices

    func appTaskOpenReport(kind raw: String?) -> FactValue {
        guard let kind = raw.flatMap({ ReportKind(rawValue: $0.lowercased()) }) else {
            return .missing(reason: .invalidParameter, detail: "open_report needs `kind`: 'recovery', 'workout' or 'daily'")
        }
        services.assistantInbox.requestedReport = ReportRequest(kind: kind)
        return .record(["done": .string("opened the Reports screen on the latest \(kind.rawValue) report, for the user to preview, email or copy")])
    }
}
