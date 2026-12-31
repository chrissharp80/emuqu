// Recording, the strap and its link: session resume, recorder claims, the strap link and
// scans, the strap-rescue ledger, and the recovery, vitals-backfill, migration and
// baseline-sync passes over saved recordings.

import Foundation

enum SessionConstants {
    /// Maximum age (seconds) for a paused session to be considered resumable.
    /// After this threshold, the recording gap is too large to produce a meaningful merged result.
    static let maxResumableSessionAge: TimeInterval = 6 * 3600 // 6 hours
}

enum RecorderClaimConstants {
    /// How long a claim on the recorder may be held before it is logged as
    /// stuck (`SessionState.overdueClaims`). Every step under a claim is
    /// bounded (the strap budgets, the Health timeouts, the analysis); half
    /// an hour also covers work the system suspended briefly in the
    /// background. A claim past it stops blocking starts and is reported as
    /// an error.
    static let longestExpectedHold: TimeInterval = 30 * 60
}

enum StrapLinkConstants {
    /// How long the strap is kept after the app goes to the background with
    /// no session: two and a half minutes of wall-clock time.
    ///
    /// Long enough for the trips that end in coming straight back: iOS
    /// Settings → Bluetooth, a reply to a message, a look at Polar Flow. Let
    /// go at once, each of those is a fresh connect on the way back, which
    /// waits for the strap to advertise and repeats the SDK's setup of it
    /// (25–70 s on a busy link, minutes when the strap is slow to advertise).
    /// Short enough that a phone put away for the night, or left in a bag,
    /// lets the strap go within minutes: another app gets it, and an idle
    /// link holding the Heart Rate Service open does not run the strap's and
    /// the phone's batteries.
    static let backgroundGraceSec: TimeInterval = 150
    /// How often a hold looks at the clock and the link while the app is awake.
    static let backgroundHoldCheckSec: TimeInterval = 5
    /// Connection attempts made after the strap turns down a pairing
    /// negotiation, before the user is asked to try again with the strap on
    /// and close. Each attempt is a full connect, so three span a few seconds
    /// of radio trouble without retrying forever.
    static let pairingRejectionLimit = 3
    /// How long one heart-rate attempt before the SDK link has for a beat: a
    /// strap in reach connects, offers the service and sends a beat within a
    /// few seconds, so ten keeps the first beat inside fifteen seconds even
    /// when the first attempt is the one that stalls.
    static let preLinkAttemptSec: TimeInterval = 10
    /// How long a lookup of the strap by name may scan.
    static let preLinkSearchSec: TimeInterval = 8
    /// Silent attempts on a saved identifier before the strap is looked up
    /// by name instead: iOS can know a strap paired again by a new one.
    static let preLinkAttemptsOnSavedId = 2
    /// How long a connect that dropped before the link came up waits before
    /// it is asked for again, by how many such drops came before it since the
    /// last link or the user's connect. The SDK keeps reconnecting on its own
    /// in the meantime; asking again only matters when it stops. Asked for at
    /// once, the SDK's few-second cutoff of each connect turned a strap out of
    /// reach into a new connect every three seconds all night.
    static let preLinkReconnectDelays: [TimeInterval] = [2, 5, 10, 20, 30]
    /// A link that comes up within this long of the app asking for it was
    /// already open: another app on the phone holds the strap, and iOS hands
    /// its link over. In the phone logs behind this, every link iOS handed
    /// over came within 20 ms of the request, and every link the app made
    /// itself took 0.8 s or more.
    static let sharedLinkMaxSec: TimeInterval = 0.25
    /// A connect asked for this soon after the app's own link ended is not
    /// judged: iOS may not have taken that link down yet. In the same logs a
    /// reconnect 0.9 s after the app's own drop already had to build a new
    /// link.
    static let ownLinkSettleSec: TimeInterval = 5
    /// How long a shared link may go without a beat or a ready feature
    /// before the user is told another app is slowing the strap's setup. A
    /// strap the app connects itself shows one of the two within ten seconds.
    static let sharedLinkNoticeSec: TimeInterval = 10

    /// The wait before the connect is asked for again after `drops` earlier
    /// drops before the link; the last delay repeats.
    static func preLinkReconnectDelay(afterDrops drops: Int, delays: [TimeInterval] = preLinkReconnectDelays) -> TimeInterval {
        guard let last = delays.last else { return 0 }
        return drops < delays.count ? delays[max(drops, 0)] : last
    }
}

/// Bluetooth scanning shared by the strap, foot-pod and erg managers.
enum BLEScanConstants {
    /// A scan the user started stops on its own after this long, so one left
    /// running (the sheet closed, the user walked away) does not keep the
    /// radio busy. A sensor in reach advertises well inside it.
    static let scanTimeoutSec: TimeInterval = 20
}

enum LedgerConstants {
    /// At most this many strap rescues are listed, the newest: each strap
    /// start rescues at most what the strap holds, so the list stays short,
    /// and a strap that keeps being rescued cannot grow it.
    static let strapRescueLimit = 60
    /// At most this many readings whose Apple Health export failed are kept,
    /// the newest failures: an export that keeps failing (Health access
    /// turned off) cannot grow the list.
    static let pendingNightExportLimit = 60
}

enum RecoveryConstants {
    /// Minimum beat count required for HRV analysis to succeed. Backups
    /// below this can never become a recovered session (listing them would
    /// loop the user through "Recover All → fails → still shown"), so they
    /// are kept but not listed.
    static let minRecoverableBeatCount = 120
    /// A stored capture date keeps whole seconds; a resume is never within a
    /// second of its parent's start.
    static let parentClockTolerance: TimeInterval = 1
    /// How long a rescue is looked at, from the recording's start: its night
    /// is finished within days, and each look reads the whole backup. An
    /// older rescue that found no night stays in Lost Sessions.
    static let rescueMergeWindow: TimeInterval = 7 * UnitConstants.secondsPerDay
}

enum VitalsBackfillConstants {
    /// How far back the automatic vitals passes look, by the night's end. A
    /// Watch writes a night's vitals within hours, or at its next sync with
    /// the phone; a week also covers a Watch left off the phone for days. An
    /// older night is filled when its Recovery detail screen is opened.
    static let recentSpan: TimeInterval = 7 * UnitConstants.secondsPerDay
    /// The most nights one pass reads, newest first.
    static let maxNightsPerPass = 10
}

enum MigrationConstants {
    /// Passes a one-shot repair runs while some of its nights stay unread or
    /// unanswered (HealthKit locked before first unlock, a timeout, a failed
    /// write). Those nights are left as stored on every pass, so giving up
    /// after this many only stops the retries; nothing is rewritten from an
    /// unanswered query.
    static let maxIncompletePasses = 5
}

enum BaselineSyncConstants {
    /// Below this (ms) two RMSSD values are the same reading stored twice.
    static let rmssdTolerance = 0.001
}
