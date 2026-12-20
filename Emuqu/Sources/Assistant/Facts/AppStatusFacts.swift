import Foundation

// App state the user can see on its screens: iCloud sync's status (Settings →
// Data), the weather the app holds from its last outdoor-workout lookup, and
// whether a recording is waiting on the Polar strap (the Record tab's Recover
// Data).
struct AppStatusNamespace: FactNamespaceResolver {
    let namespace = "app"
    let services: FactServices

    var entries: [FactEntry] {
        [syncStatusEntry, weatherNowEntry, strapRecordingEntry]
    }

    private var syncStatusEntry: FactEntry {
        .fixed(
            key: "app.sync.status",
            description: """
            iCloud sync as Settings → Data shows it: enabled, state ('idle', 'syncing' or 'error' with its message), up_to_date, uploads_waiting, failed_uploads_waiting, \
            records_awaiting_key (sessions from another phone this one can't read yet), held_back_by_icloud (sessions iCloud refused, kept on this phone), \
            uploads_stopped (why every upload is paused, when one is), last_sync. Use for 'is my data backed up', 'did my phone sync'.
            """,
            valueType: "Record"
        ) { syncStatus() }
    }

    @MainActor
    private func syncStatus() -> FactValue {
        guard services.settingsManager.settings.iCloudSyncEnabled else { return .record(["enabled": .boolean(false)]) }
        let sync = services.cloudKitSyncManager
        var record: [String: FactValue] = [
            "enabled": .boolean(true), "up_to_date": .boolean(sync.isUpToDate), "uploads_waiting": .integer(sync.uploadsWaitingCount),
            "failed_uploads_waiting": .integer(sync.failedUploadsWaitingCount), "records_awaiting_key": .integer(sync.recordsAwaitingKeyCount),
            "held_back_by_icloud": .integer(sync.heldBackCount)
        ]
        if let stop = sync.pushStop, stop.holds(at: Date()) { record["uploads_stopped"] = .string(stop.message) }
        switch sync.syncState {
        case .idle: record["state"] = .string("idle")
        case .syncing: record["state"] = .string("syncing")
        case let .error(message): record["state"] = .string("error: \(message)")
        }
        if let last = sync.lastSyncDate { record["last_sync"] = .date(last) }
        return .record(record)
    }

    private var weatherNowEntry: FactEntry {
        .fixed(
            key: "app.weather.now",
            description: """
            The weather the app looked up during the latest outdoor workout, within the last 3 hours: temperature_c, wind_kmh, wind_direction_degrees, humidity_percent, \
            conditions, observed_at (MET Norway, the forecast the workout screen uses). The app sends the user's location to MET Norway only during outdoor workouts, \
            so outside one this holds no newer weather; say when it was observed. Use for 'is it too hot to run now', 'should I wait for the rain'; \
            with get_training_load 'heat_acclimation' for hot-day advice.
            """,
            valueType: "Record"
        ) { weatherNow() }
    }

    /// The weather the app already holds (`WeatherService.current`). The
    /// user agreed to their location reaching MET Norway for weather during
    /// outdoor workouts (the privacy policy and the AI consent sheet say so),
    /// not for a question to the coach, so this never starts a lookup.
    @MainActor
    private func weatherNow() -> FactValue {
        guard let now = services.weatherService.current else {
            return .missing(
                reason: .notRecorded,
                detail: "the app looks the weather up only during an outdoor workout, and holds none from the last 3 hours"
            )
        }
        return .record([
            "temperature_c": .double(now.temperatureC), "wind_kmh": .double(now.windKMH), "wind_direction_degrees": .double(now.windDirectionDegrees),
            "humidity_percent": .double(now.humidityPercent), "conditions": .string(now.conditions), "observed_at": .date(now.observedAt)
        ])
    }

    private var strapRecordingEntry: FactEntry {
        .fixedAsync(
            key: "app.strap.recording",
            description: """
            Whether a recording is waiting on the Polar strap to be downloaded (recording_waiting, waiting_recording_started) and whether the strap is recording on its own now \
            (recording_on_strap_now). app_task 'download_strap_recording' downloads it.
            """,
            valueType: "Record"
        ) { await AppTaskStrap(services: services).appTaskStrapStatus() }
    }
}
