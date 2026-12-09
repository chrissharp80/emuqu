@preconcurrency import CoreBluetooth
import Foundation

/// Live heart rate straight from the strap's standard Heart Rate Service.
///
/// ## Why the app reads this itself
///
/// The Polar SDK delivers heart rate only after it has set the whole strap up:
/// every service discovered in one step, every characteristic, every readable
/// value read, notifications enabled one at a time. On a link the app built
/// that takes seconds; on a link the phone already had open when the app
/// connected, the discovery step alone can take 16–23 s and the first beat
/// arrive 25–70 s in. Heart rate needs none of that — one service,
/// one characteristic, one subscription — and it is what every heart-rate app
/// reads, which is why they show a beat as soon as they open.
///
/// So live beats come from here, asking iOS for the Heart Rate Service alone,
/// and the SDK keeps doing everything that is Polar-specific — the H10's own
/// recording, the Verity's PPI stream, file transfer — in the background.
/// Nothing waits on it for a beat.
///
/// ## The connection
///
/// This attaches to the strap by its CoreBluetooth identifier through a
/// `CBCentralManager` of its own, from the moment the user taps Connect
/// (`StrapPreLinkHeartRate`) while the SDK makes its own connection. iOS keeps
/// one physical link per strap and shares it between the two. The connection
/// made here is held for as long as the SDK's link lasts: a subscription that
/// ends and re-opens only turns notifications off and on. `releaseAll()` lets
/// go when the SDK's link ends — a drop, the user's disconnect, a reset — or a
/// connect is abandoned, so this never keeps the strap connected after the app
/// meant it to go.
///
/// A subscription opened while the connect to its strap has not completed
/// connects again (`attachStep`). iOS keeps a connect pending until the strap
/// is in reach, and one that is stuck never completes; the subscribers end a
/// silent subscription and open another on a schedule, so the connect is
/// re-issued with each one.
///
/// ## Finding the strap
///
/// The connection needs the strap's CoreBluetooth identifier. The SDK reports
/// it with its link and the app saves it; a strap with none saved (a first
/// pairing, a reinstall, a lost pairing) is looked up by its advertised name
/// (`findPeripheral`): first among the straps iOS already has connected, to
/// the SDK or another app, and otherwise by a short scan for the Heart Rate
/// Service.
///
/// A disconnect callback counts only while the strap is actually disconnected.
/// The one that answers `releaseAll()` can arrive after a new subscription has
/// already started reconnecting; by then the strap is connecting again, and
/// that callback is about the connection that was let go.
///
/// ## Threading
///
/// The central runs on the main queue, so every delegate callback arrives on
/// the main thread in the order iOS delivered it; `MainActor.assumeIsolated`
/// states that rather than hopping through a `Task`, which would not preserve
/// the order of the beats. A discovery from a scan is the exception: the order
/// of those does not matter, so it hops through a task.
@MainActor
final class StandardHeartRateLink: NSObject {
    enum LinkError: Error, Equatable {
        /// The SDK has not reported which peripheral the strap is, or iOS does
        /// not know it.
        case strapNotConnected
        /// Bluetooth is off or the app is not allowed to use it.
        case bluetoothUnavailable
        /// The strap does not publish the Heart Rate Service.
        case serviceNotFound
        /// The link dropped while subscribed.
        case disconnected
    }

    static let heartRateService = CBUUID(string: "180D")
    static let heartRateMeasurement = CBUUID(string: "2A37")

    /// Created on the first subscription or lookup, not at launch: the app does
    /// not stand up a Bluetooth central before the user connects a strap.
    private lazy var central = CBCentralManager(delegate: self, queue: .main)
    /// The strap this central is connected (or connecting) to.
    private var held: CBPeripheral?
    /// Its Heart Rate Measurement characteristic, once discovered.
    private var measurement: CBCharacteristic?
    private var active: Subscription?
    private var search: Search?
    private var searchTimer: Task<Void, Never>?

    private struct Subscription {
        let id: UUID
        let peripheralId: UUID
        let continuation: AsyncThrowingStream<[StrapHRSample], Error>.Continuation
        let startedAt: Date
        var delivered = false
        var reportedValueError = false
    }

    /// A lookup of one strap by its advertised name.
    private struct Search {
        let id: UUID
        let deviceId: String
        let continuation: CheckedContinuation<UUID?, Never>
    }

    /// What `attach` does for a subscription.
    enum AttachStep: Equatable {
        /// The strap is connected: turn its notifications on.
        case subscribe
        /// Nothing is held for it, another strap is, or its connect has not
        /// completed: connect to it afresh.
        case connect
    }

    /// Heart-rate samples from the strap whose CoreBluetooth identifier is
    /// `peripheralId`, until the stream is cancelled or the link drops. One
    /// subscription at a time: a new one ends the previous, as the feed opens
    /// exactly one per link.
    func samples(peripheralId: UUID?) -> AsyncThrowingStream<[StrapHRSample], Error> {
        let (stream, continuation) = AsyncThrowingStream.makeStream(of: [StrapHRSample].self)
        guard let peripheralId else {
            continuation.finish(throwing: LinkError.strapNotConnected)
            return stream
        }
        let id = UUID()
        continuation.onTermination = { [weak self] _ in
            Task { @MainActor in self?.end(id) }
        }
        if let previous = active { finish(previous, throwing: nil) }
        active = Subscription(id: id, peripheralId: peripheralId, continuation: continuation, startedAt: Date())
        attach()
        return stream
    }

    /// Lets go of the strap: ends the subscription and a lookup still
    /// scanning, and cancels this central's connection, made or pending.
    /// Called whenever the SDK's link ends or a connect is abandoned.
    func releaseAll() {
        if let search { endSearch(search.id, found: nil) }
        if let active { finish(active, throwing: nil) }
        guard let peripheral = held else { return }
        held = nil
        measurement = nil
        guard central.state == .poweredOn, peripheral.state != .disconnected else { return }
        central.cancelPeripheralConnection(peripheral)
    }

    // MARK: - Finding the strap

    /// The CoreBluetooth identifier of the Polar strap `deviceId`, from its
    /// advertised name: a strap iOS already has connected is answered at once,
    /// any other by a scan for the Heart Rate Service. Nil when `seconds` pass
    /// without it, or the calling task is cancelled. One lookup at a time: a
    /// new one ends the previous with nil.
    func findPeripheral(deviceId: String, within seconds: TimeInterval) async -> UUID? {
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                beginSearch(Search(id: id, deviceId: deviceId, continuation: continuation), seconds: seconds)
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.endSearch(id, found: nil) }
        }
    }

    /// Polar straps advertise as "Polar <model> <device id>", for example
    /// "Polar H10 A1B2C3D4" or "Polar Sense B5A2D12F".
    static func advertisedName(_ name: String?, isStrap deviceId: String) -> Bool {
        guard let last = name?.split(separator: " ").last else { return false }
        return last.uppercased() == deviceId.uppercased()
    }

    /// Runs synchronously inside the calling task, so a cancellation that
    /// already happened is seen here and the continuation never parks.
    private func beginSearch(_ next: Search, seconds: TimeInterval) {
        if let previous = search { endSearch(previous.id, found: nil) }
        guard !Task.isCancelled else {
            next.continuation.resume(returning: nil)
            return
        }
        search = next
        let id = next.id
        searchTimer = Task { [weak self] in
            guard await pauseUnlessCancelled(seconds: seconds) else { return }
            self?.endSearch(id, found: nil)
        }
        advanceSearch()
    }

    /// Answers the lookup from the straps iOS has connected, or scans for one
    /// advertising. Called again when the central powers on.
    private func advanceSearch() {
        guard let search, central.state == .poweredOn else { return }
        let connected = central.retrieveConnectedPeripherals(withServices: [Self.heartRateService])
        if let strap = connected.first(where: { Self.advertisedName($0.name, isStrap: search.deviceId) }) {
            endSearch(search.id, found: strap.identifier)
            return
        }
        guard !central.isScanning else { return }
        central.scanForPeripherals(withServices: [Self.heartRateService])
    }

    fileprivate func discovered(_ peripheralId: UUID, name: String?) {
        guard let search, Self.advertisedName(name, isStrap: search.deviceId) else { return }
        endSearch(search.id, found: peripheralId)
    }

    private func endSearch(_ id: UUID, found peripheralId: UUID?) {
        guard let current = search, current.id == id else { return }
        search = nil
        searchTimer?.cancel()
        searchTimer = nil
        if central.isScanning { central.stopScan() }
        current.continuation.resume(returning: peripheralId)
    }

    // MARK: - The subscription

    /// Brings the active subscription as far as it can go now; each callback
    /// that moves the connection on calls back in.
    private func attach() {
        guard let subscription = active else { return }
        switch central.state {
        case .poweredOn: break
        case .unknown, .resetting: return
        default:
            finish(subscription, throwing: LinkError.bluetoothUnavailable)
            return
        }
        switch Self.attachStep(heldId: held?.identifier, heldState: held?.state, for: subscription.peripheralId) {
        case .subscribe:
            if let held { subscribe(on: held) }
        case .connect: connect(to: subscription)
        }
    }

    /// A connected strap is subscribed on; any other is connected afresh, so a
    /// subscription re-opened on a connect that never completed re-issues it.
    static func attachStep(heldId: UUID?, heldState: CBPeripheralState?, for wanted: UUID) -> AttachStep {
        heldId == wanted && heldState == .connected ? .subscribe : .connect
    }

    private func connect(to subscription: Subscription) {
        releaseHeldPeripheral()
        guard let peripheral = central.retrievePeripherals(withIdentifiers: [subscription.peripheralId]).first else {
            Self.log("iOS does not know strap \(Self.short(subscription.peripheralId)); no connect")
            finish(subscription, throwing: LinkError.strapNotConnected)
            return
        }
        peripheral.delegate = self
        held = peripheral
        Self.log("connecting to \(Self.short(peripheral.identifier))")
        central.connect(peripheral)
    }

    /// A subscription for a different strap than the one held.
    private func releaseHeldPeripheral() {
        guard let peripheral = held else { return }
        held = nil
        measurement = nil
        if peripheral.state != .disconnected { central.cancelPeripheralConnection(peripheral) }
    }

    private func subscribe(on peripheral: CBPeripheral) {
        guard let measurement else {
            Self.log("looking up the Heart Rate Service on \(Self.short(peripheral.identifier))")
            peripheral.discoverServices([Self.heartRateService])
            return
        }
        Self.log("turning heart-rate notifications on for \(Self.short(peripheral.identifier))")
        peripheral.setNotifyValue(true, for: measurement)
    }

    private func end(_ id: UUID) {
        guard let subscription = active, subscription.id == id else { return }
        active = nil
        stopNotifying()
    }

    private func finish(_ subscription: Subscription, throwing error: Error?) {
        if active?.id == subscription.id {
            active = nil
            stopNotifying()
        }
        subscription.continuation.finish(throwing: error)
    }

    /// Ends the notifications, not the connection: the next subscription on
    /// this link turns them back on.
    private func stopNotifying() {
        guard let peripheral = held, peripheral.state == .connected, let measurement else { return }
        peripheral.setNotifyValue(false, for: measurement)
    }

    /// This central is connected to the strap `peripheralId`.
    func holdsConnection(to peripheralId: UUID) -> Bool {
        held?.identifier == peripheralId && held?.state == .connected
    }

    private func isHeld(_ peripheral: CBPeripheral) -> Bool {
        held?.identifier == peripheral.identifier
    }

    fileprivate func powerChanged() {
        if central.state != .poweredOn {
            held = nil
            measurement = nil
        }
        attach()
        advanceSearch()
    }

    fileprivate func connected(_ peripheral: CBPeripheral) {
        guard isHeld(peripheral), active != nil else { return }
        Self.log("connected to \(Self.short(peripheral.identifier))")
        subscribe(on: peripheral)
    }

    fileprivate func lost(_ peripheral: CBPeripheral, error: Error?) {
        guard isHeld(peripheral), peripheral.state == .disconnected else { return }
        Self.log("lost \(Self.short(peripheral.identifier))\(error.map { ": \($0.localizedDescription)" } ?? "")")
        held = nil
        measurement = nil
        if let active { finish(active, throwing: error ?? LinkError.disconnected) }
    }

    fileprivate func discoveredServices(on peripheral: CBPeripheral, error: Error?) {
        guard isHeld(peripheral), let subscription = active else { return }
        guard let service = peripheral.services?.first(where: { $0.uuid == Self.heartRateService }) else {
            Self.log("no Heart Rate Service on \(Self.short(peripheral.identifier))\(error.map { ": \($0.localizedDescription)" } ?? "")")
            finish(subscription, throwing: error ?? LinkError.serviceNotFound)
            return
        }
        Self.log("found the Heart Rate Service on \(Self.short(peripheral.identifier)); looking up its measurement")
        peripheral.discoverCharacteristics([Self.heartRateMeasurement], for: service)
    }

    fileprivate func discoveredCharacteristics(of service: CBService, on peripheral: CBPeripheral, error: Error?) {
        guard isHeld(peripheral), let subscription = active else { return }
        guard let characteristic = service.characteristics?.first(where: { $0.uuid == Self.heartRateMeasurement }) else {
            Self.log("no heart-rate measurement on \(Self.short(peripheral.identifier))\(error.map { ": \($0.localizedDescription)" } ?? "")")
            finish(subscription, throwing: error ?? LinkError.serviceNotFound)
            return
        }
        measurement = characteristic
        Self.log("turning heart-rate notifications on for \(Self.short(peripheral.identifier))")
        peripheral.setNotifyValue(true, for: characteristic)
    }

    /// Turning notifications on is the step the strap can refuse; a refusal
    /// ends the subscription so the feed tries again rather than waiting on
    /// beats that will not come.
    fileprivate func notificationStateChanged(on peripheral: CBPeripheral, isNotifying: Bool, error: Error?) {
        guard isHeld(peripheral), let subscription = active else { return }
        guard let error else {
            if isNotifying { Self.log("heart-rate notifications on for \(Self.short(peripheral.identifier)); waiting for a beat") }
            return
        }
        Self.log("the strap refused heart-rate notifications: \(error.localizedDescription)")
        finish(subscription, throwing: error)
    }

    /// One line per step of a subscription, so a feed that goes silent shows
    /// in the log which step it stopped at. Beats are not logged.
    private static func log(_ step: String) {
        debugLog("[PolarManager] Heart Rate Service: \(step)")
    }

    private static func short(_ id: UUID) -> String { String(id.uuidString.prefix(8)) }

    fileprivate func received(_ data: Data, from peripheral: CBPeripheral) {
        guard isHeld(peripheral), var subscription = active, let sample = HeartRateMeasurement.parse(data) else { return }
        if !subscription.delivered {
            subscription.delivered = true
            active = subscription
            let seconds = Date().timeIntervalSince(subscription.startedAt)
            debugLog("[PolarManager] Heart Rate Service delivering — first sample \(String(format: "%.1f", seconds)) s after subscribing")
        }
        subscription.continuation.yield([sample])
    }

    /// Logged once per subscription: a strap that keeps failing reads would
    /// otherwise write a line every beat.
    fileprivate func receiveFailed(from peripheral: CBPeripheral, error: Error) {
        guard isHeld(peripheral), var subscription = active, !subscription.reportedValueError else { return }
        subscription.reportedValueError = true
        active = subscription
        debugLog("[PolarManager] Heart Rate Service read failed: \(error.localizedDescription)")
    }
}

extension StandardHeartRateLink: CBCentralManagerDelegate {
    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        MainActor.assumeIsolated { powerChanged() }
    }

    /// Hops to the main actor through a task: the order of discoveries does not
    /// matter, and each carries only what the lookup compares.
    nonisolated func centralManager(
        _ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any], rssi _: NSNumber
    ) {
        let peripheralId = peripheral.identifier
        let name = advertisementData[CBAdvertisementDataLocalNameKey] as? String ?? peripheral.name
        Task { @MainActor [weak self] in self?.discovered(peripheralId, name: name) }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        MainActor.assumeIsolated { connected(peripheral) }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        MainActor.assumeIsolated { lost(peripheral, error: error) }
    }

    nonisolated func centralManager(
        _ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?
    ) {
        MainActor.assumeIsolated { lost(peripheral, error: error) }
    }
}

extension StandardHeartRateLink: CBPeripheralDelegate {
    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        MainActor.assumeIsolated { discoveredServices(on: peripheral, error: error) }
    }

    nonisolated func peripheral(
        _ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?
    ) {
        MainActor.assumeIsolated { discoveredCharacteristics(of: service, on: peripheral, error: error) }
    }

    nonisolated func peripheral(
        _ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?
    ) {
        let isNotifying = characteristic.isNotifying
        MainActor.assumeIsolated { notificationStateChanged(on: peripheral, isNotifying: isNotifying, error: error) }
    }

    nonisolated func peripheral(
        _ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?
    ) {
        let data = characteristic.value
        MainActor.assumeIsolated {
            guard characteristic.uuid == Self.heartRateMeasurement else { return }
            if let error {
                receiveFailed(from: peripheral, error: error)
            } else if let data {
                received(data, from: peripheral)
            }
        }
    }
}
