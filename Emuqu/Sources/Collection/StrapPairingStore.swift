import Foundation

/// Where Polar pairings and the last-connected timestamp live, and how they got
/// there.
///
/// None of this needs the manager: it is a `UserDefaults` location, a codable
/// list, and two forward migrations.
///
/// The location matters. Pairings sit in the App Group suite, shared with the
/// app's extensions (deleting the app removes it, so a reinstall pairs
/// again); reads fall back to the legacy
/// `.standard` store and migrate across, and below that to the oldest
/// single-device-id format, so an install from any era upgrades in place
/// rather than losing its strap.
enum StrapPairingStore {
    private static let knownDevicesKey = UserDefaultsKeys.knownDevices
    private static let lastConnectedTimeKey = UserDefaultsKeys.lastConnectedTime
    /// Device ID to CoreBluetooth identifier, for heart rate while the SDK connects.
    private static let peripheralIdsKey = "PolarManager.strapPeripheralIds"
    private static var defaults: UserDefaults { SharedUserDefaults.appGroup }

    /// Most recent first, and never listed twice.
    static func adding(_ device: PolarManager.KnownDevice, to devices: [PolarManager.KnownDevice]) -> [PolarManager.KnownDevice] {
        var devices = devices
        devices.removeAll { $0.id == device.id }
        devices.insert(device, at: 0)
        return devices
    }

    /// App Group first, then the legacy `.standard` store (migrated forward),
    /// then the oldest single-device-id format.
    static func load() -> [PolarManager.KnownDevice] {
        if let devices = decode(defaults.data(forKey: knownDevicesKey), source: "suite") {
            return devices
        }
        if let data = UserDefaults.standard.data(forKey: knownDevicesKey),
           let devices = decode(data, source: "legacy") {
            defaults.set(data, forKey: knownDevicesKey)
            debugLog("[StrapPairing] Migrated knownDevices from .standard → App Group")
            return devices
        }
        guard let oldId = UserDefaults.standard.string(forKey: UserDefaultsKeys.legacyLastDeviceId) else {
            return []
        }
        let migrated = [PolarManager.KnownDevice(id: oldId, name: "Polar \(oldId)", deviceType: .h10)]
        save(migrated)
        UserDefaults.standard.removeObject(forKey: UserDefaultsKeys.legacyLastDeviceId)
        return migrated
    }

    static func save(_ devices: [PolarManager.KnownDevice]) {
        do {
            defaults.set(try JSONEncoder().encode(devices), forKey: knownDevicesKey)
        } catch {
            debugLog("[StrapPairing] Failed to encode known devices: \(error)")
        }
    }

    static func loadLastConnectedTime() -> Date? {
        var interval = defaults.double(forKey: lastConnectedTimeKey)
        if interval == 0 {
            interval = UserDefaults.standard.double(forKey: lastConnectedTimeKey)
            if interval > 0 { defaults.set(interval, forKey: lastConnectedTimeKey) }
        }
        return interval > 0 ? Date(timeIntervalSince1970: interval) : nil
    }

    static func saveLastConnectedTime(_ time: Date) {
        defaults.set(time.timeIntervalSince1970, forKey: lastConnectedTimeKey)
    }

    /// The strap's CoreBluetooth identifier, as the SDK reported it on the
    /// last link. iOS keeps it stable for this phone and strap, so the next
    /// connect can subscribe to heart rate on it before the SDK has scanned.
    static func peripheralId(for deviceId: String) -> UUID? {
        (defaults.dictionary(forKey: peripheralIdsKey)?[deviceId] as? String).flatMap(UUID.init(uuidString:))
    }

    static func savePeripheralId(_ peripheralId: UUID, for deviceId: String) {
        var ids = defaults.dictionary(forKey: peripheralIdsKey) as? [String: String] ?? [:]
        guard ids[deviceId] != peripheralId.uuidString else { return }
        ids[deviceId] = peripheralId.uuidString
        defaults.set(ids, forKey: peripheralIdsKey)
    }

    /// Forgets the strap's CoreBluetooth identifier: the strap was forgotten
    /// here, or its pairing was lost, after which iOS can know it by a new one.
    static func removePeripheralId(for deviceId: String) {
        var ids = defaults.dictionary(forKey: peripheralIdsKey) as? [String: String] ?? [:]
        guard ids.removeValue(forKey: deviceId) != nil else { return }
        defaults.set(ids, forKey: peripheralIdsKey)
    }

    /// Every pairing, in every place one has been kept — for the UI tests'
    /// fresh-install reset, which must start with no strap paired.
    static func removeAll() {
        for store in [defaults, UserDefaults.standard] {
            store.removeObject(forKey: knownDevicesKey)
            store.removeObject(forKey: lastConnectedTimeKey)
            store.removeObject(forKey: peripheralIdsKey)
        }
        UserDefaults.standard.removeObject(forKey: UserDefaultsKeys.legacyLastDeviceId)
    }

    private static func decode(_ data: Data?, source: String) -> [PolarManager.KnownDevice]? {
        guard let data else { return nil }
        do {
            return try JSONDecoder().decode([PolarManager.KnownDevice].self, from: data)
        } catch {
            debugLog("[StrapPairing] Failed to decode known devices (\(source)): \(error)")
            return nil
        }
    }
}

/// The straps this app has paired, most recent first, and when one was last
/// connected. Persisted through `StrapPairingStore`; loaded when built.
@Observable
@MainActor
final class StrapPairings {
    var knownDevices: [PolarManager.KnownDevice] = []
    /// When this device was last successfully connected.
    var lastConnectedTime: Date?

    init() {
        knownDevices = StrapPairingStore.load()
        if let time = StrapPairingStore.loadLastConnectedTime() { lastConnectedTime = time }
    }

    /// The most recently connected device ID (first in knownDevices list)
    var lastConnectedDeviceId: String? { knownDevices.first?.id }

    func addKnownDevice(id: String, name: String, deviceType: PolarDeviceType) {
        knownDevices = StrapPairingStore.adding(
            PolarManager.KnownDevice(id: id, name: name, deviceType: deviceType), to: knownDevices
        )
        StrapPairingStore.save(knownDevices)
    }

    func removeKnownDevice(id: String) {
        knownDevices.removeAll { $0.id == id }
        StrapPairingStore.save(knownDevices)
        StrapPairingStore.removePeripheralId(for: id)
    }

    func saveLastConnectedTime() {
        if let time = lastConnectedTime { StrapPairingStore.saveLastConnectedTime(time) }
    }
}
