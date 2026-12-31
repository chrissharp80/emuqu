import Foundation

/// How much recording the strap has done since it last reported a NEW battery
/// percentage, and whether the displayed percentage is still believable.
///
/// A self-contained concern: three counters, their per-device persistence,
/// and one rule for reading them. It touches no BLE
/// and makes no async call.
///
/// One per `PolarManager`. It owns the counters (observed: the battery card
/// shows them) and writes the battery reading and its stale flag on the link
/// state; the strap last paired is where hours are charged with none linked.
@Observable
@MainActor
final class StrapBatteryUsageTracker {
    @ObservationIgnored private let link: StrapLinkState
    @ObservationIgnored private let pairings: StrapPairings

    init(link: StrapLinkState, pairings: StrapPairings) {
        self.link = link
        self.pairings = pairings
    }

    /// The battery value the device most recently reported, tracked separately
    /// from `batteryLevel` so a callback repeating the SAME value (which Polar
    /// emits on connect) is told apart from one carrying a NEW one.
    private(set) var batteryLastReportedValue: Int?
    /// When the device last reported a CHANGED value — not merely a callback.
    private(set) var batteryLastChangedAt: Date?
    /// Recording hours put on the strap since that change. A strict lower
    /// bound on consumed runtime.
    private(set) var hoursRecordedSinceBatteryChanged: Double = 0

    //
    // Polar straps push BLE Battery Service notifications only on CHANGE. An
    // H10 sat at "100%" can stay at "100%" for weeks while the cell silently
    // discharges. Wall-clock heuristics ("stale after 6 hours") are useless
    // for a user who exercises with the strap intermittently — and outright
    // wrong for a user who uses the strap with multiple apps so we can't even
    // see most of the load.
    //
    // What we CAN do is count the recording hours we've put on the strap
    // SINCE the last time the device-reported value actually changed. That's
    // a strict lower bound on consumed runtime: if the device said "85%" four
    // weeks ago and we've recorded 47 h since (and the user has done other
    // workouts we don't see), we're a long way past 85% — flag the reading.
    //
    // Persisted per device ID so swapping straps (his + hers, or two H10s)
    // doesn't cross-contaminate the counters.

    // `batteryLastReportedValue` is kept
    // apart from `batteryLevel` so a callback repeating the SAME value (which
    // doesn't reset the counter) is told from one with a NEW value (which
    // does). `batteryLastChangedAt` advances only on a changed value, unlike
    // `lastBatteryUpdateTime`, which every callback moves — Polar sometimes
    // re-emits the same value on connect. `hoursRecordedSinceBatteryChanged`
    // goes back to 0 when a new value arrives.

    private static let usagePrefix = "polar.batteryUsage."

    private static func usageKey(_ component: String, deviceId: String) -> String {
        "\(usagePrefix)\(component).\(deviceId)"
    }

    /// Restore persisted battery-usage state for a freshly-connected device.
    /// Called from the `deviceConnected` observer. Per-device keying lets
    /// users alternate between multiple straps without losing each one's
    /// counter. The stale flag is recomputed from the restored counter, so a
    /// previous strap's flag never shows against this one.
    @MainActor
    func loadState(for deviceId: String) {
        let defaults = UserDefaults.standard
        let storedValue = defaults.object(forKey: Self.usageKey("value", deviceId: deviceId)) as? Int
        let storedAt = defaults.object(forKey: Self.usageKey("changedAt", deviceId: deviceId)) as? Date
        let storedHours = defaults.double(forKey: Self.usageKey("hours", deviceId: deviceId))
        batteryLastReportedValue = storedValue
        batteryLastChangedAt = storedAt
        hoursRecordedSinceBatteryChanged = max(0, storedHours)
        recomputeStaleness()
    }

    private func persist(for deviceId: String) {
        let defaults = UserDefaults.standard
        if let v = batteryLastReportedValue {
            defaults.set(v, forKey: Self.usageKey("value", deviceId: deviceId))
        }
        if let at = batteryLastChangedAt {
            defaults.set(at, forKey: Self.usageKey("changedAt", deviceId: deviceId))
        }
        defaults.set(hoursRecordedSinceBatteryChanged, forKey: Self.usageKey("hours", deviceId: deviceId))
    }

    /// Add recorded time to the running counter. Call from session-end paths
    /// (overnight stop, workout stop, quick reading stop, etc.) with the
    /// number of hours the strap was actively delivering data. Persists
    /// after each call so a crash doesn't lose the count.
    ///
    /// A strap that dropped or was disconnected before the session ended is
    /// still charged: the counter in memory is the one restored for the strap
    /// last connected (`lastConnectedDeviceId`), and it is persisted under
    /// that strap. Only with no strap ever known are the hours dropped, and
    /// that is logged.
    @MainActor
    func recordRecordingHours(_ hours: Double) {
        guard hours > 0, hours < 48 else { return } // sanity bound: > 48h = telemetry bug
        guard let deviceId = link.connectedDeviceId ?? pairings.lastConnectedDeviceId else {
            debugLog("[StrapBattery] \(String(format: "%.2f", hours)) h of recording not charged — no strap known")
            return
        }
        hoursRecordedSinceBatteryChanged += hours
        persist(for: deviceId)
        recomputeStaleness()
    }

    /// Compare cumulative recording hours against the device's spec runtime
    /// to decide whether the displayed % is plausible. Anything past
    /// `staleShareOfRatedHours` of spec without a fresh device-reported
    /// change is flagged.
    @MainActor
    func recomputeStaleness() {
        guard link.batteryLevel != nil, let deviceType = link.connectedDeviceType else {
            link.isBatteryReadingStale = false
            return
        }
        let spec = deviceType.specRecordingHours
        link.isBatteryReadingStale = hoursRecordedSinceBatteryChanged > spec * Self.staleShareOfRatedHours
    }

    /// The share of the manual's rated hours (`specRecordingHours`) after
    /// which a battery reading that has not changed is flagged stale. A
    /// product choice, not a measured value: a margin that raises the flag
    /// well before the strap is likely to die overnight.
    static let staleShareOfRatedHours = 0.7

    /// The recording-hours counter resets only when the device reports a
    /// value DIFFERENT from the last one we recorded. Polar emits the
    /// current value on connect even if nothing changed — those callbacks
    /// tell us the link is alive but nothing about discharge progress.
    @MainActor
    func applyLevelUpdate(from identifier: String, batteryLevel: UInt) {
        guard link.isActiveDeviceInfoSource(identifier) else { return }
        let normalizedLevel = Int(batteryLevel)
        guard (0 ... 100).contains(normalizedLevel) else {
            debugLog("[StrapBattery] Ignoring invalid battery callback \(batteryLevel) for \(identifier)")
            return
        }
        debugLog("[PolarManager] Battery callback: \(normalizedLevel)% for \(identifier)")
        link.batteryLevel = normalizedLevel
        link.lastBatteryUpdateTime = Date()
        if batteryLastReportedValue != normalizedLevel {
            batteryLastReportedValue = normalizedLevel
            batteryLastChangedAt = Date()
            hoursRecordedSinceBatteryChanged = 0
        }
        persist(for: identifier)
        recomputeStaleness()
    }
}
