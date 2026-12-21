import Foundation

/// One Verity Sense recording as the SDK lists it, however many files it
/// spans on the sensor.
///
/// A long offline recording is split into sub-files (`PPI0.REC`, `PPI1.REC`,
/// …). The SDK's fast listing (from `PMDFiles.txt`) returns one entry per
/// recording, but its fallback listing — used when a sensor has no such file —
/// returns one entry per sub-file. Reading or removing an entry already covers
/// every sub-file of its recording, so each sub-file entry downloads the whole
/// recording again (the night arrives N times over, its clock restarting at
/// zero each time) and the second removal fails because the first deleted the
/// directory. Grouping by the path with the sub-file index removed is the same
/// key the SDK's fast listing uses.
enum StrapOfflineRecordingEntries {
    /// The recording a sub-file belongs to.
    static func recordingKey(forPath path: String) -> String {
        path.replacingOccurrences(of: "\\d+\\.REC$", with: ".REC", options: .regularExpression)
    }

    /// One entry per recording, in listing order.
    static func onePerRecording<Entry>(_ entries: [Entry], path: (Entry) -> String) -> [Entry] {
        var seen = Set<String>()
        return entries.filter { seen.insert(recordingKey(forPath: path($0))).inserted }
    }

    /// Each recording's listed bytes, summed over its sub-files: the fast
    /// listing already gives one summed entry per recording, the fallback one
    /// entry per sub-file, so both come to the same total.
    static func listedBytes<Entry>(_ entries: [Entry], path: (Entry) -> String, size: (Entry) -> UInt) -> [String: UInt] {
        entries.reduce(into: [:]) { totals, entry in
            totals[recordingKey(forPath: path(entry)), default: 0] += size(entry)
        }
    }
}

/// One Verity Sense recording a read took off a sensor: the SDK's recording
/// key, the bytes the sensor listed for it, how many samples the SDK's parse
/// of it returned, and how many beats the app took from those samples.
///
/// The SDK reports no proof that a read got every sub-file, and its transfer
/// byte count includes protocol traffic, so neither decides a clear. What
/// does is what the app wrote: `VerityRecordingLedger` puts a recording on
/// the saved record only when the copy written to disk holds every beat the
/// parse gave, and the parse gave some.
struct StrapRecordingFile: Sendable, Equatable {
    let deviceId: String
    let key: String
    let listedBytes: UInt
    /// Samples in the SDK's parsed recording for `key`.
    let parsedSamples: Int
    /// Beats the app took from those samples (`StrapPPIFilter`).
    let beatCount: Int

    /// The file for a recording read into `beatCount` beats from
    /// `parsedSamples` samples; nil when the listing gave no size for it,
    /// which leaves it out of every record.
    static func read(deviceId: String, key: String, listedBytes: UInt?, parsedSamples: Int, beatCount: Int) -> StrapRecordingFile? {
        guard let listedBytes, listedBytes > 0 else { return nil }
        return StrapRecordingFile(deviceId: deviceId, key: key, listedBytes: listedBytes, parsedSamples: parsedSamples, beatCount: beatCount)
    }
}
