// The connect-by-identifier handshake the BLE sensor managers share.

@preconcurrency import CoreBluetooth
import Foundation

/// The connect-by-identifier step the BLE sensor managers share
/// (`FootPodManager`, `Concept2Manager`). Each keeps its own central,
/// characteristics, and parsing; only this handshake is common.
///
/// Building a `CBCentralManager` is what shows the iOS Bluetooth prompt, so
/// each manager builds its central on first use by `central`, from a scan or
/// connect the user asked for (or a reconnect to a sensor they paired).
/// Creating the manager object itself never builds one; `centralIfCreated`
/// is how teardown paths reach the central without building it.
@MainActor
protocol BLEPeripheralConnecting: AnyObject {
    /// The central, built on first access.
    var central: CBCentralManager { get }
    /// The central if something has already built it; nil before that.
    var centralIfCreated: CBCentralManager? { get }
    /// Pending reconnect: Bluetooth was not powered on yet, or the peripheral
    /// was not retrievable by id and must be picked up from a scan's results.
    var pendingReconnectId: String? { get set }
    func attach(peripheral: CBPeripheral)
    func startScanning()
    func stopScanning()
}

extension BLEPeripheralConnecting {
    /// Connect to a specific peripheral. Pass a discovered or known device id.
    func connect(deviceId: String) {
        stopScanning()
        // A central built moments ago is not powered on yet, and CoreBluetooth
        // refuses lookups until it is; `.poweredOn` connects the parked id.
        guard central.state == .poweredOn else {
            pendingReconnectId = deviceId
            return
        }
        // Ask CoreBluetooth to retrieve by identifier (works for
        // previously-paired peripherals the system still knows about).
        if let uuid = UUID(uuidString: deviceId),
           let peripheral = central.retrievePeripherals(withIdentifiers: [uuid]).first {
            attach(peripheral: peripheral)
            return
        }
        // Fallback: peripheral must be in this scan's results; defer connect.
        pendingReconnectId = deviceId
        startScanning()
    }
}
