@preconcurrency import CoreBluetooth
import Foundation

// MARK: - ZwiftPeripheralBroadcaster
//
// Makes the iPhone show up to Zwift (or any BLE-aware indoor-cycling app)
// as a Heart Rate + Cycling Power sensor. Zwift has no API to push data
// IN, so the integration model is reversed: we BROADCAST our merged
// strap-HR + Stryd / FTMS power as standard BLE peripherals, Zwift sees
// us as a sensor and pairs.
//
// Use case: indoor trainer rider whose Stryd is strapped to their shoe and
// whose Polar H10 is on their chest. Both already pair with Emuqu
// for HRV / TRIMP capture. Without this broadcaster they'd have to either
// (a) disconnect from Emuqu while riding so Zwift can pair with
// the strap directly, or (b) use a separate BLE bridge accessory. Now
// Emuqu does the bridging in software — one ride, full HRV
// capture in Emuqu AND live HR + power in Zwift.
//
// Standard BLE profiles used (no proprietary anything):
//   • Heart Rate Service     0x180D, Heart Rate Measurement char 0x2A37
//   • Cycling Power Service  0x1818, Cycling Power Measurement   0x2A63,
//                            Cycling Power Feature              0x2A65,
//                            Sensor Location                    0x2A5D
//
// Spec: bluetooth.com/specifications. Zwift confirms support for any BLE
// HRS / CPS sensor: support.zwift.com/en_us/ant-and-ble-overview-B1S1BVgr

/// Which measurement characteristics each subscribed central listens to. A
/// central (Zwift) usually subscribes to both heart rate and power; it stops
/// being a subscriber only when it has left both.
struct ZwiftSubscribers: Equatable {
    private(set) var byCentral: [UUID: Set<CBUUID>] = [:]

    var count: Int { byCentral.count }

    mutating func add(_ central: UUID, _ characteristic: CBUUID) {
        byCentral[central, default: []].insert(characteristic)
    }

    mutating func remove(_ central: UUID, _ characteristic: CBUUID) {
        byCentral[central]?.remove(characteristic)
        if byCentral[central]?.isEmpty == true { byCentral[central] = nil }
    }

    mutating func removeAll() {
        byCentral = [:]
    }
}

@Observable
@MainActor
final class ZwiftPeripheralBroadcaster: NSObject {
    static let shared = ZwiftPeripheralBroadcaster()

    // MARK: Public state

    // NOTE: `isAdvertising` / `subscriberCount` are read by AI live-state
    // resolution (LiveHRVFacts) even when the Zwift broadcaster
    // feature is OFF. Their getters MUST NOT touch `peripheralManager`, or
    // they'd force-create the CBPeripheralManager and trigger the iOS
    // bluetooth-peripheral permission prompt on users who never enabled the
    // feature. The manager is created by `prepare()` or `startBroadcasting()`.
    // `isAdvertising` turns true only when CoreBluetooth reports that
    // advertising started.
    private(set) var isAdvertising: Bool = false
    private(set) var subscriberCount: Int = 0
    /// A broadcast is wanted but cannot run: Bluetooth is off, denied or
    /// unsupported, or CoreBluetooth refused to advertise. Exposed so the UI
    /// can tell the rider that Zwift cannot see the sensor.
    private(set) var isBroadcastBlocked: Bool = false
    /// A broadcast was asked for and not stopped. A new peripheral manager
    /// reports `.unknown` until the radio answers, so the request is kept and
    /// carried out when the state turns `.poweredOn`.
    @ObservationIgnored private var wantsBroadcast = false

    // MARK: BLE infra

    // Created by `prepare()` or the first `startBroadcasting()`, never in
    // `init()`, so the Bluetooth prompt only appears for a user who turned
    // broadcasting on. nil until then.
    @ObservationIgnored private var peripheralManager: CBPeripheralManager?
    @ObservationIgnored private var hrMeasurementChar: CBMutableCharacteristic?
    @ObservationIgnored private var cpMeasurementChar: CBMutableCharacteristic?
    @ObservationIgnored private var subscribers = ZwiftSubscribers()
    /// The services this publish sent to `add(_:)` whose `didAdd` has not
    /// arrived. Held by identity, so a late `didAdd` for a service an earlier
    /// publish added (before a quick stop and restart) is not counted.
    @ObservationIgnored private var servicesAwaitingAdd: Set<ObjectIdentifier> = []
    /// `startAdvertising` was called and its answer has not arrived.
    @ObservationIgnored private var advertisingRequested = false
    /// The newest packet per characteristic that `updateValue` refused because
    /// the transmit queue was full; resent from `peripheralManagerIsReady`.
    @ObservationIgnored private var pendingPackets: [CBUUID: Data] = [:]

    // MARK: Service / characteristic UUIDs (BLE SIG)

    nonisolated static let heartRateService = CBUUID(string: "180D")
    nonisolated static let heartRateMeasurementChar_UUID = CBUUID(string: "2A37")
    nonisolated static let cyclingPowerService = CBUUID(string: "1818")
    nonisolated static let cyclingPowerMeasurementChar_UUID = CBUUID(string: "2A63")
    nonisolated static let cyclingPowerFeatureChar_UUID = CBUUID(string: "2A65")
    nonisolated static let sensorLocationChar_UUID = CBUUID(string: "2A5D")

    override init() {
        super.init()
        // Intentionally do NOT create the CBPeripheralManager here — see the
        // note on `peripheralManager`. It's created on first broadcast.
    }

    // MARK: Public control

    /// Publish HRS + CPS, then advertise once both are in the GATT database
    /// (`serviceAdded`). Safe to call before Bluetooth is powered on: the
    /// request is remembered and `.poweredOn` starts it.
    func startBroadcasting() {
        wantsBroadcast = true
        let manager = existingOrNewPeripheralManager()
        guard manager.state == .poweredOn else {
            isBroadcastBlocked = Self.isRadioUnusable(manager.state)
            debugLog("[Zwift] Waiting for Bluetooth before advertising", level: isBroadcastBlocked ? .warning : .info)
            return
        }
        guard !isAdvertising, !advertisingRequested, servicesAwaitingAdd.isEmpty else { return }
        // A failed advertise leaves its services registered; adding them
        // again would list each one twice.
        manager.removeAllServices()
        configureServices(on: manager)
        debugLog("[Zwift] publishing heart rate and power services", level: .info)
    }

    /// Builds the peripheral manager ahead of the broadcast: when the user
    /// turns broadcasting on, and on the preflight screen when it is on. A new
    /// manager reports `.unknown` until the radio answers, so building it
    /// early also lets the radio be `.poweredOn` by the Start tap. Only the
    /// opted-in user reaches this, so the Bluetooth prompt never shows to a
    /// user who left the feature off.
    func prepare() {
        _ = existingOrNewPeripheralManager()
    }

    /// The one place that instantiates the manager. Its events arrive on the
    /// main queue (`queue: .main`), where this main-actor class handles them.
    private func existingOrNewPeripheralManager() -> CBPeripheralManager {
        if let existing = peripheralManager { return existing }
        let manager = CBPeripheralManager(delegate: self, queue: .main)
        peripheralManager = manager
        return manager
    }

    func stopBroadcasting() {
        wantsBroadcast = false
        peripheralManager?.stopAdvertising()
        peripheralManager?.removeAllServices()
        isAdvertising = false
        isBroadcastBlocked = false
        forgetPendingRequests()
        clearSubscribers()
    }

    /// Whether broadcasting is allowed; when it is not, a broadcast running
    /// or waiting for the radio is stopped.
    func stopUnlessAllowed(_ allowed: Bool) -> Bool {
        if !allowed, wantsBroadcast || isAdvertising || advertisingRequested { stopBroadcasting() }
        return allowed
    }

    private func clearSubscribers() {
        subscribers.removeAll()
        subscriberCount = 0
    }

    /// Nothing asked of CoreBluetooth is still awaited, and no refused packet
    /// waits to be resent.
    private func forgetPendingRequests() {
        servicesAwaitingAdd = []
        advertisingRequested = false
        pendingPackets = [:]
    }

    /// Push the latest heart rate + power values out to any subscribed
    /// centrals (Zwift). Call at workout-recorder tick rate (~1 Hz).
    /// Either argument can be nil — broadcasts whichever profile has data.
    func update(heartRate: Int?, powerWatts: Int?) {
        guard isAdvertising, let peripheralManager else { return }
        if let hr = heartRate, let char = hrMeasurementChar, let data = Self.heartRateMeasurementPacket(bpm: hr) {
            send(data, on: char, via: peripheralManager)
        }
        if let watts = powerWatts, let char = cpMeasurementChar, let data = Self.cyclingPowerMeasurementPacket(watts: watts) {
            send(data, on: char, via: peripheralManager)
        }
    }

    /// A packet the full transmit queue refused waits for
    /// `peripheralManagerIsReady`; only the newest per characteristic is kept,
    /// since an older reading is stale by the time there is room.
    private func send(_ data: Data, on characteristic: CBMutableCharacteristic, via manager: CBPeripheralManager) {
        if manager.updateValue(data, for: characteristic, onSubscribedCentrals: nil) {
            pendingPackets[characteristic.uuid] = nil
        } else {
            pendingPackets[characteristic.uuid] = data
        }
    }

    /// The transmit queue has room again: resend what it refused, stopping at
    /// the first refusal (the next ready call resumes).
    private func resendPending() {
        guard isAdvertising, let peripheralManager else {
            pendingPackets = [:]
            return
        }
        for (uuid, data) in pendingPackets {
            guard let characteristic = measurementCharacteristic(uuid) else { continue }
            guard peripheralManager.updateValue(data, for: characteristic, onSubscribedCentrals: nil) else { return }
            pendingPackets[uuid] = nil
        }
    }

    private func measurementCharacteristic(_ uuid: CBUUID) -> CBMutableCharacteristic? {
        switch uuid {
        case Self.heartRateMeasurementChar_UUID: hrMeasurementChar
        case Self.cyclingPowerMeasurementChar_UUID: cpMeasurementChar
        default: nil
        }
    }

    /// HR Measurement layout: byte 0 flags, then BPM. Flag bit 0 = 0 means
    /// BPM is uint8 (range 0-255, enough for HR). nil for a non-positive BPM.
    nonisolated static func heartRateMeasurementPacket(bpm: Int) -> Data? {
        guard bpm > 0 else { return nil }
        return Data([0x00, UInt8(min(255, bpm))])
    }

    /// CPS Measurement layout: bytes 0–1 flags (u16, little-endian), bytes
    /// 2–3 instantaneous power (int16, watts, clamped 0...2000). Only the
    /// mandatory power field is set — no pedal balance, crank revs or torque.
    /// nil for negative watts.
    nonisolated static func cyclingPowerMeasurementPacket(watts: Int) -> Data? {
        guard watts >= 0 else { return nil }
        let raw = UInt16(bitPattern: Int16(min(2000, watts)))
        // flags = 0 → only the mandatory power field is present
        return Data([0x00, 0x00, UInt8(raw & 0xFF), UInt8(raw >> 8)])
    }

    // MARK: Internal

    /// Adds heart rate and cycling power, each awaited by identity.
    private func configureServices(on manager: CBPeripheralManager) {
        let services = [heartRateService(), cyclingPowerService()]
        servicesAwaitingAdd = Set(services.map(ObjectIdentifier.init))
        for service in services { manager.add(service) }
    }

    private func heartRateService() -> CBMutableService {
        let hrService = CBMutableService(type: Self.heartRateService, primary: true)
        let hrChar = CBMutableCharacteristic(
            type: Self.heartRateMeasurementChar_UUID,
            properties: [.notify],
            value: nil,
            permissions: []
        )
        hrService.characteristics = [hrChar]
        self.hrMeasurementChar = hrChar
        return hrService
    }

    /// CP Feature is a mandatory READ characteristic (32-bit bitfield). We
    /// declare zero features — meaning we only support instantaneous power, no
    /// pedal balance / accumulated torque / wheel revs / etc.
    ///
    /// Sensor Location is also required by spec. 0x06 = "Hip", reasonable for a
    /// phone in a jersey pocket. Zwift just needs the byte to be present and
    /// valid; the specific location doesn't change behaviour.
    private func cyclingPowerService() -> CBMutableService {
        let cpService = CBMutableService(type: Self.cyclingPowerService, primary: true)
        let cpMeasurement = CBMutableCharacteristic(
            type: Self.cyclingPowerMeasurementChar_UUID, properties: [.notify], value: nil, permissions: []
        )
        let cpFeature = Self.readOnlyCharacteristic(Self.cyclingPowerFeatureChar_UUID, value: Data([0x00, 0x00, 0x00, 0x00]))
        let sensorLocation = Self.readOnlyCharacteristic(Self.sensorLocationChar_UUID, value: Data([0x06]))
        cpService.characteristics = [cpMeasurement, cpFeature, sensorLocation]
        self.cpMeasurementChar = cpMeasurement
        return cpService
    }

    /// Off, denied or unsupported: the radio will not advertise until the
    /// user changes something. `.unknown` / `.resetting` settle on their own.
    private static func isRadioUnusable(_ state: CBManagerState) -> Bool {
        switch state {
        case .poweredOff, .unauthorized, .unsupported: return true
        case .poweredOn, .unknown, .resetting: return false
        @unknown default: return false
        }
    }

    private static func readOnlyCharacteristic(_ uuid: CBUUID, value: Data) -> CBMutableCharacteristic {
        CBMutableCharacteristic(type: uuid, properties: [.read], value: value, permissions: [.readable])
    }
}

// MARK: - CBPeripheralManagerDelegate

/// The peripheral manager runs on the main queue (`existingOrNewPeripheralManager`),
/// so these arrive on the main thread in delivery order; the
/// `@preconcurrency` conformance makes them main-actor methods and checks
/// that at each call (see `FootPodManager`'s central conformance).
extension ZwiftPeripheralBroadcaster: @preconcurrency CBPeripheralManagerDelegate {
    func peripheralManagerDidUpdateState(_ peripheral: CBPeripheralManager) {
        radioStateChanged(peripheral.state)
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, didAdd service: CBService, error: Error?) {
        serviceAdded(service, error: error)
    }

    func peripheralManagerDidStartAdvertising(_ peripheral: CBPeripheralManager, error: Error?) {
        advertisingStarted(error: error)
    }

    /// A subscribe that arrives after the broadcast ended (or the radio was
    /// lost) adds nothing.
    func peripheralManager(_ peripheral: CBPeripheralManager, central: CBCentral, didSubscribeTo characteristic: CBCharacteristic) {
        guard isAdvertising else { return }
        subscribers.add(central.identifier, characteristic.uuid)
        subscriberCount = subscribers.count
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, central: CBCentral, didUnsubscribeFrom characteristic: CBCharacteristic) {
        subscribers.remove(central.identifier, characteristic.uuid)
        subscriberCount = subscribers.count
    }

    func peripheralManagerIsReady(toUpdateSubscribers peripheral: CBPeripheralManager) {
        resendPending()
    }
}

// MARK: - Answers from CoreBluetooth

extension ZwiftPeripheralBroadcaster {
    /// A broadcast asked for before the radio was ready starts now.
    /// Losing the radio ends the advertisement and drops every subscriber.
    private func radioStateChanged(_ state: CBManagerState) {
        guard state == .poweredOn else {
            isAdvertising = false
            forgetPendingRequests()
            clearSubscribers()
            isBroadcastBlocked = wantsBroadcast && Self.isRadioUnusable(state)
            return
        }
        if wantsBroadcast, !isAdvertising { startBroadcasting() }
    }

    /// One service of this publish reached the GATT database (or failed
    /// to). Advertising starts when both have.
    private func serviceAdded(_ service: CBService, error: Error?) {
        guard servicesAwaitingAdd.remove(ObjectIdentifier(service)) != nil else { return }
        if let error {
            servicesAwaitingAdd = []
            isBroadcastBlocked = wantsBroadcast
            debugLog("[Zwift] service \(service.uuid.uuidString) not published: \(error.localizedDescription)", level: .warning)
            return
        }
        guard servicesAwaitingAdd.isEmpty, wantsBroadcast, let peripheralManager else { return }
        advertisingRequested = true
        peripheralManager.startAdvertising([
            CBAdvertisementDataLocalNameKey: "Emuqu",
            CBAdvertisementDataServiceUUIDsKey: [Self.heartRateService, Self.cyclingPowerService]
        ])
    }

    /// CoreBluetooth answered `startAdvertising`.
    private func advertisingStarted(error: Error?) {
        advertisingRequested = false
        guard wantsBroadcast else {
            peripheralManager?.stopAdvertising()
            return
        }
        if let error {
            debugLog("[Zwift] Advertising failed: \(error.localizedDescription)", level: .warning)
            isAdvertising = false
            isBroadcastBlocked = true
            return
        }
        isAdvertising = true
        isBroadcastBlocked = false
        debugLog("[Zwift] advertising heart rate and power", level: .info)
    }
}
