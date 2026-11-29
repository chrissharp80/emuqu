import CoreLocation
import Foundation

// App state the user can see on its screens and the coach could not: iCloud
// sync's status (Settings → Data), the weather where the user is outside a
// workout (the workout tick fetched it only while recording), and whether a
// recording is waiting on the Polar strap (the Record tab's Recover Data).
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
            records_awaiting_key (sessions from another phone this one can't read yet), last_sync. Use for 'is my data backed up', 'did my phone sync'.
            """,
            valueType: "Record"
        ) { MainActor.assumeIsolated { syncStatus() } }
    }

    @MainActor
    private func syncStatus() -> FactValue {
        guard services.settingsManager.settings.iCloudSyncEnabled else { return .record(["enabled": .boolean(false)]) }
        let sync = services.cloudKitSyncManager
        var record: [String: FactValue] = [
            "enabled": .boolean(true), "up_to_date": .boolean(sync.isUpToDate), "uploads_waiting": .integer(sync.uploadsWaitingCount),
            "failed_uploads_waiting": .integer(sync.failedUploadsWaitingCount), "records_awaiting_key": .integer(sync.recordsAwaitingKeyCount)
        ]
        switch sync.syncState {
        case .idle: record["state"] = .string("idle")
        case .syncing: record["state"] = .string("syncing")
        case let .error(message): record["state"] = .string("error: \(message)")
        }
        if let last = sync.lastSyncDate { record["last_sync"] = .date(last) }
        return .record(record)
    }

    private var weatherNowEntry: FactEntry {
        .fixedAsync(
            key: "app.weather.now",
            description: """
            The weather where the user is now, outside a workout too: temperature_c, wind_kmh, wind_direction_degrees, humidity_percent, conditions, observed_at (MET Norway, \
            the forecast the workout screen uses). Use for 'is it too hot to run now', 'should I wait for the rain'; with get_training_load 'heat_acclimation' for hot-day advice.
            """,
            valueType: "Record"
        ) { await weatherNow() }
    }

    @MainActor
    private func weatherNow() async -> FactValue {
        guard let here = services.ambientLocationService.cachedLocation(maxAgeSec: 1_800) else {
            return .missing(reason: .notRecorded, detail: "the app has no recent location to look the weather up for")
        }
        let weather = services.weatherService
        weather.refreshIfNeeded(for: here)
        for _ in 0 ..< 24 where weather.current == nil {
            do {
                try await Task.sleep(nanoseconds: 250_000_000)
            } catch {
                break
            }
        }
        guard let now = weather.current else { return .missing(reason: .notYetComputed, detail: "the weather didn't come back within 6 s; try again") }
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
