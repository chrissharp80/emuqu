import CloudKit
@testable import Emuqu
import Foundation

// The stores take their key and settings at construction; the app's are built
// in the composition root. These test constructions use the app's key and,
// unless a test passes its own, fresh-install settings, so a suite can build
// a store in a directory of its own whose night grouping does not follow the
// sleep schedule or merge choice of the simulator running the tests.

extension SessionArchive {
    convenience init(
        directory: URL? = nil,
        sleepScheduleProvider: @escaping () -> SleepSchedule = { UserSettings().sleepSchedule },
        sessionMergeModeProvider: @escaping () -> SessionMergeMode = { UserSettings().sessionMergeMode },
        mergeGapProvider: @escaping () -> TimeInterval = { UserSettings().effectiveMergeGapSeconds }
    ) {
        self.init(
            directory: directory, encryption: .shared, sleepScheduleProvider: sleepScheduleProvider,
            sessionMergeModeProvider: sessionMergeModeProvider, mergeGapProvider: mergeGapProvider
        )
    }

    static func indexJSON(_ stored: Data) throws -> Data {
        try indexJSON(stored, encryption: .shared)
    }
}

extension RawRRBackup {
    convenience init() {
        self.init(directory: Self.resolveBackupDirectory())
    }

    convenience init(directory: URL) {
        self.init(directory: directory, notificationCenter: .default)
    }

    /// Returns once the reconcile and re-seal `init` queues have run, so
    /// neither writes into the folder while the test does or while its
    /// teardown removes it.
    convenience init(directory: URL, notificationCenter: NotificationCenter) {
        self.init(directory: directory, notificationCenter: notificationCenter, encryption: .shared)
        waitForQueuedWork()
    }

    static func decodeLegacyBackup(at filePath: URL) throws -> BackupEntry {
        try decodeLegacyBackup(at: filePath, encryption: .shared)
    }
}

extension WorkoutTrackBackup {
    convenience init() {
        self.init(directory: Self.appDirectory)
    }

    convenience init(directory: URL) {
        self.init(directory: directory, notificationCenter: .default)
    }

    /// Returns once the re-seal `init` queues has run, so it does not write
    /// into the folder while the test does or while its teardown removes it.
    convenience init(directory: URL, notificationCenter: NotificationCenter) {
        self.init(directory: directory, notificationCenter: notificationCenter, encryption: .shared)
        waitForQueuedWork()
    }
}

extension RawBackupSealer {
    static func writeEntry(_ entry: RawRRBackup.BackupEntry, to url: URL, sessionId: UUID) throws {
        try RawBackupSealer(directory: url.deletingLastPathComponent(), encryption: .shared)
            .writeEntry(entry, to: url, sessionId: sessionId)
    }
}

extension OneShotBackupName {
    static func fullerUnindexedBackup(than entry: RawRRBackup.BackupIndex, in directory: URL) throws -> RawRRBackup.BackupEntry? {
        try fullerUnindexedBackup(than: entry, in: directory, encryption: .shared)
    }
}

extension SealedJSONLines {
    static func availableManager() -> EncryptionManager? {
        availableManager(.shared)
    }
}

extension CloudPayloadCodec {
    static func decode(_ raw: Data) throws -> Data {
        try decode(raw, archiveKey: .shared)
    }
}

extension CloudSettingsRecord {
    static func settingsJSON(from record: CKRecord) throws -> Data {
        try settingsJSON(from: record, archiveKey: .shared)
    }
}

@MainActor
extension CloudKitSyncManager {
    convenience init(
        settingsManager: SettingsManager, archive: SessionArchive, syncStateURL: URL,
        accountConfirmation: @escaping @Sendable () -> Bool
    ) {
        self.init(
            settingsManager: settingsManager, archive: archive,
            settingsSync: AppDependencies.current.storage.cloudKitSettingsSync, syncStateURL: syncStateURL,
            accountConfirmation: accountConfirmation
        )
    }
}
