import Foundation
#if canImport(PolarBleSdk)
    import PolarBleSdk
#endif

/// Everything the app does with a recording held in the strap's own memory:
/// starting and stopping one, asking whether one is running, listing what is
/// stored, downloading it, and the retry/reconnect dance the SDK needs for a
/// large transfer.
///
/// `PolarManager` stays the BLE link itself — discovery, connection, the
/// observers, and the live stream.
///
/// Recording-to-device is a different job from streaming-to-phone. It runs on a
/// different SDK feature set, it fails in different ways (a file that will not
/// finalize, a transfer that times out at 20 MB), and it is the path that holds
/// a user's night hostage until the download succeeds.
///
/// Three files: `+Recording` starts recordings and reads the strap's status
/// and storage, `StrapRecordingCoordinator+Transfer` is the one way a
/// recording comes off the strap (stop, download, retry/reconnect, deadlines,
/// Cancel), and `+VeritySense` handles the optical variant.
///
/// A value built on demand by the manager. It holds the link (to wait on it
/// and read which strap is linked), the strap's recording state, and
/// discovery (to bring the strap back for a transfer); it stores nothing of
/// its own.
@MainActor
struct StrapRecordingCoordinator {
    let link: StrapLinkControl
    let device: StrapRecordingState
    let discovery: StrapDiscoveryCoordinator

    /// The linked strap, its connection and the readings it reports.
    var linkState: StrapLinkState { link.state }

    #if canImport(PolarBleSdk)
        var strapAPI: (any StrapRadio)? { link.radio.strapAPI }
    #endif
}

/// What the strap's own memory is doing as far as the app knows, and the
/// bookkeeping around taking a recording off it. One per `PolarManager`, which
/// views observe it through.
@Observable
@MainActor
final class StrapRecordingState {
    var recordingState: PolarManager.RecordingState = .idle
    var isRecordingOnDevice: Bool = false
    var hasStoredExercise: Bool = false // True if H10 has stored data that can be recovered
    var storedExerciseDate: Date? // Date of stored exercise on H10 (for archive comparison)
    var fetchProgress: PolarManager.FetchProgress? // Non-nil during fetch operations

    /// The transfer whose download progress the Record screen shows (the
    /// last attended download to start), until its flow ends it. The Cancel
    /// on that progress cancels this one (`cancelShownTransfer`).
    @ObservationIgnored var shownTransfer: StrapTransfer?
    /// Bumped on every progress update, so a clear scheduled after a
    /// finished download never clears a later transfer's progress.
    @ObservationIgnored private var progressGeneration = 0
    /// The strap transfer phase running now, of any flow; arming waits
    /// while one runs. A Cancel ends its own transfer's phase
    /// (`StrapTransfer.cancel`).
    @ObservationIgnored var activeTransfer: StrapTransferHandle?
    /// Downloads and reconnects running now. Arming never starts while one
    /// is: it would stop, clear or start the strap under the transfer.
    @ObservationIgnored var transfersInFlight = 0
    /// Whether the app already holds a strap recording that began at the
    /// given time (`StrapRecordingPolicy.recordingIsSaved`). Set by
    /// RRCollector, which also knows the archive; without it, only a
    /// download on record counts.
    @ObservationIgnored var savedRecordingCheck: ((Date) -> Bool)?
    /// The strap recordings already downloaded; see `StrapDownloadLedger`.
    @ObservationIgnored var downloadLedger = StrapDownloadLedger()
    /// The Verity Sense recordings on disk by recording key and bytes; the
    /// only record a Verity Sense clear reads (`VerityRecordingLedger`).
    @ObservationIgnored var verityLedger = VerityRecordingLedger()
    /// Stored H10 exercises the strap would not hand over this run
    /// (`StrapRecordingCoordinator.strapWillNotHandOver`). The unasked
    /// download skips them, and an arming starts over them rather than
    /// waiting all night on a file no attempt will read.
    @ObservationIgnored var refusedExerciseIds: Set<String> = []
    /// The download of held recordings nobody asked for
    /// (`RRCollector.downloadHeldStrapRecordings`), while it runs. An arming
    /// and the user's Discard end it rather than wait on it
    /// (`StrapRecordingCoordinator.endUnaskedDownload`).
    @ObservationIgnored var unaskedDownload: Task<Void, Never>?

    /// Called when a recording left on the strap is downloaded so the strap
    /// can be cleared or reused, or when a download turns out not to belong
    /// to the session that asked for it. RRCollector backs it up via
    /// RawRRBackup, dated by the recording's own start, and returns the
    /// backup's id once it is on disk, nil when it is not.
    var onUnrecoveredDataRescued: ((StrapRecording) -> UUID?)?

    /// Called once a new link has read whether the strap is recording and
    /// what it stores (`StrapLinkCoordinator`). RRCollector downloads then
    /// what the strap holds that the app lacks, when no session uses it.
    @ObservationIgnored var onStrapContentsRead: (() -> Void)?

    /// Whether a stored strap recording that began at `start` may be cleared.
    func isRecordingSaved(startedAt start: Date) -> Bool {
        savedRecordingCheck?(start) ?? downloadLedger.wasSaved(recordingStartedAt: start)
    }

    /// Backs `recording` up through `onUnrecoveredDataRescued`. False when
    /// the backup failed or nothing is set to take it: the strap then still
    /// holds the only copy, and must not be cleared. A backup on disk puts
    /// the recording on the saved record.
    func rescueToBackup(_ recording: StrapRecording) -> Bool {
        rescuedBackupId(of: recording) != nil
    }

    /// `rescueToBackup`, returning the id of the backup that holds the
    /// recording; nil when none does.
    func rescuedBackupId(of recording: StrapRecording) -> UUID? {
        guard let id = onUnrecoveredDataRescued?(recording) else { return nil }
        noteSaved(recording, beatsWritten: recording.points.count)
        return id
    }

    /// `recording`'s beats are on disk, in a backup or an archived session,
    /// so the strap's copy of it may be cleared (`StrapDownloadLedger`). Call
    /// it once the copy is written, with `beatsWritten` the beats that copy
    /// holds: a Verity Sense recording is clearable only when that is every
    /// beat its parse gave (`VerityRecordingLedger.markWritten`).
    func noteSaved(_ recording: StrapRecording, beatsWritten: Int) {
        verityLedger.markWritten(recording.files, beatsWritten: beatsWritten)
        guard let start = recording.startedAt else { return }
        downloadLedger.markSaved(recordingStartedAt: start)
    }

    /// The beats of the recording a session downloaded for itself, one that
    /// began at or after the session's `start`, are on disk.
    func noteDownloadsSaved(recordedSince start: Date) {
        downloadLedger.markDownloadsSaved(recordedSince: start)
    }

    /// Helper to update fetch progress on main thread
    func updateProgress(
        _ stage: PolarManager.FetchProgress.Stage, progress: Double,
        attempt: Int = 1, maxAttempts: Int = 5, message: String = ""
    ) async {
        await MainActor.run {
            progressGeneration += 1
            fetchProgress = PolarManager.FetchProgress(
                stage: stage,
                progress: progress,
                attempt: attempt,
                maxAttempts: maxAttempts,
                statusMessage: message
            )
        }
    }

    /// How long a finished download's progress stays on screen. A display
    /// choice, not a data dependency.
    static let completeProgressHoldNanoseconds: UInt64 = 500_000_000

    /// Shows the finished download, then clears the progress after
    /// `completeProgressHoldNanoseconds` unless a later update replaced it.
    /// Returns at once: the transfer does not wait on the display.
    func showDownloadCompleteBriefly(message: String) async {
        await updateProgress(.complete, progress: 1.0, message: message)
        let generation = progressGeneration
        Task { [weak self] in
            await sleepQuietly(Self.completeProgressHoldNanoseconds, context: "StrapRecordingState.completeProgress")
            guard let self, self.progressGeneration == generation else { return }
            self.fetchProgress = nil
        }
    }
}
