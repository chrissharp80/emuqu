// Where a session's RR data came from: the device, its firmware, the recording
// mode and the app and OS versions.

import Foundation
import UIKit

/// Metadata about the source device for RR data
struct DeviceProvenance: Codable, Equatable {
    /// Device identifier (e.g., "Polar H10 A1B2C3D4")
    let deviceId: String
    /// Device model (e.g., "Polar H10")
    let deviceModel: String
    /// Firmware version if available (e.g., "5.0.0")
    let firmwareVersion: String?
    /// Recording mode used
    let recordingMode: RecordingMode
    /// App version that collected the data
    let appVersion: String
    /// iOS version at time of collection
    let osVersion: String
    /// Timestamp when provenance was captured
    let capturedAt: Date
    /// The strap the recording was made on, typed. Nil for a recording not
    /// made on a Polar strap, or one saved before the type was stored.
    var deviceType: StoredDeviceType?

    enum RecordingMode: String, Codable {
        case deviceInternal = "device_internal" // H10 internal memory recording
        case streaming // Real-time BLE streaming
        case imported // Imported from external source

        /// A mode a newer build added reads as `.streaming`, the live mode
        /// most recordings use (nothing decides on it), instead of failing
        /// the session; `HRVSession` then reads the payload as newer, so it
        /// is not re-saved over.
        init(from decoder: Decoder) throws {
            let raw = try decoder.singleValueContainer().decode(String.self)
            self = RecordingMode(rawValue: raw) ?? .streaming
        }
    }

    /// Create provenance for current device. `deviceType` is the connected
    /// strap's type, nil when the recording is not a Polar strap's.
    static func current(
        deviceId: String, deviceModel: String, deviceType: PolarDeviceType?,
        firmwareVersion: String? = nil, recordingMode: RecordingMode
    ) -> DeviceProvenance {
        let appVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "unknown"
        return DeviceProvenance(
            deviceId: deviceId,
            deviceModel: deviceModel,
            firmwareVersion: firmwareVersion,
            recordingMode: recordingMode,
            appVersion: appVersion,
            osVersion: DeviceInfo.systemVersion,
            capturedAt: Date(),
            deviceType: deviceType.map(StoredDeviceType.init)
        )
    }

    /// Whether the recording was made on a Verity Sense. The stored type
    /// answers first; without one, a model name this app writes
    /// (`PolarDeviceType.recorded(modelName:)`). Nil when neither answers, so
    /// the caller decides by the strap connected now.
    var recordedOnVeritySense: Bool? {
        (deviceType?.type ?? PolarDeviceType.recorded(modelName: deviceModel)).map { $0 == .veritySense }
    }

}
