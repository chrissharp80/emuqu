// Which data source an overnight analysis used, the beat counts it compared,
// and the sentence the Morning Results data-source card shows.

import Foundation
import UIKit

extension HRVSession {
    /// Records which data source was selected for overnight analysis and the comparison stats
    struct DataSourceSummary: Codable, Equatable {
        /// Which source was ultimately used: "internal", "streaming", or
        /// "composite" (`DataSource`'s raw values). Read through `source`.
        let selectedSource: String
        /// Number of beats from BLE streaming
        let streamingBeats: Int
        /// Number of beats from device internal memory (nil if not fetched)
        let deviceBeats: Int?
        /// Total beats used for analysis (may exceed both if composite filled gaps)
        let totalBeats: Int
        /// Percentage difference between streaming and device beat counts (nil if device unavailable)
        let beatDifferencePercent: Double?
        /// Number of BLE reconnections during the recording
        let reconnectCount: Int
        /// Device model name (e.g. "Polar H10", "Polar Verity Sense") — nil for legacy data
        let deviceModel: String?

        /// Backward-compatible initializer (deviceModel defaults to nil)
        init(
            selectedSource: String,
            streamingBeats: Int,
            deviceBeats: Int?,
            totalBeats: Int,
            beatDifferencePercent: Double?,
            reconnectCount: Int,
            deviceModel: String? = nil
        ) {
            self.selectedSource = selectedSource
            self.streamingBeats = streamingBeats
            self.deviceBeats = deviceBeats
            self.totalBeats = totalBeats
            self.beatDifferencePercent = beatDifferencePercent
            self.reconnectCount = reconnectCount
            self.deviceModel = deviceModel
        }

        /// The stored tag as a `DataSource`; nil for a tag this build does not
        /// know, which never counts as the strap's beats.
        var source: DataSource? { DataSource(rawValue: selectedSource) }

        /// Whether the stored model is the name this app writes for a Verity
        /// Sense (`PolarDeviceType.recorded(modelName:)`); any other name,
        /// or none, is not.
        private var isVeritySense: Bool {
            deviceModel.flatMap(PolarDeviceType.recorded(modelName:)) == .veritySense
        }

        /// What happened to the data, in the app's language, for the Morning
        /// Results data-source card.
        var description: String {
            let b = LanguageManager.appBundle
            switch source {
            case .composite?:
                let pct = beatDifferencePercent.map { String(format: "%.1f", locale: LanguageManager.appLocale, $0) } ?? "?"
                return String(localized: "Streamed + strap merged — \(pct)% more beats recovered", bundle: b)
            case .internal?:
                if let db = deviceBeats, db > 0 {
                    return String(localized: "Strap recording (\(db) beats)", bundle: b)
                }
                return String(localized: "Strap recording", bundle: b)
            case .streaming?:
                return streamingDescription
            case nil:
                return String(localized: "\(selectedSource) data used", bundle: b)
            }
        }

        private var streamingDescription: String {
            let b = LanguageManager.appBundle
            if isVeritySense {
                return String(localized: "Streamed from Verity Sense", bundle: b)
            }
            if let db = deviceBeats {
                return String(localized: "Streamed (\(streamingBeats) streamed, \(db) on strap)", bundle: b)
            }
            return String(localized: "Streamed from strap", bundle: b)
        }
    }
}
