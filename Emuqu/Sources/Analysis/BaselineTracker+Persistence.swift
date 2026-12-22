// HRVBaseline.json: reading it (a failed read holds saves; an undecodable file is kept
// aside first), the sealed atomic save, and the reload and retry once protected data is
// available again.

import Foundation
import UIKit

extension BaselineTracker {
    /// Reads the stored nights (`readFile()`); a file that cannot be read or
    /// decoded leaves the tracker empty with the hold `readFile` sets.
    func load() {
        guard fileManager.fileExists(atPath: baselineFile.path), let stored = readFile() else { return }
        currentBaseline = stored.baseline
        historicalData = stored.historicalData
    }

    /// The stored baseline and nights, or nil with `saveHold` set for why not.
    /// A failed read is classified as `SettingsManager.load(from:)` does
    /// (`Self.hold(forReadError:)`): a file that may be intact is left in place
    /// and holds saves until it reads; only a file that is gone or can never
    /// give its bytes back lets saves go ahead. Bytes that do not decode are
    /// written aside first (`setAsideUndecodable`), and saves are held only
    /// while that write fails.
    private func readFile() -> StoredData? {
        let data: Data
        do {
            data = try Data(contentsOf: baselineFile)
        } catch let nsError as NSError {
            saveHold = Self.hold(forReadError: nsError)
            if saveHold == nil {
                debugLog("[Baseline] baseline file is gone or can never be read — nothing to keep, starting empty: \(nsError)", level: .warning)
            } else {
                debugLog("[Baseline] baseline file could not be read — saves wait until it reads: \(nsError)", level: .warning)
            }
            return nil
        }
        return decodeOrSetAside(data)
    }

    /// Whether a failed read of the baseline file holds saves; the decision
    /// `readFile()` makes, for tests.
    static func holdsSaves(afterReadError error: NSError) -> Bool {
        hold(forReadError: error) != nil
    }

    /// The save hold a failed read of the baseline file leaves: `.fileNotRead`
    /// while the file may be intact (protection-locked or a read that can
    /// pass), none when it is gone or can never give its bytes back.
    private static func hold(forReadError error: NSError) -> SaveHold? {
        switch FileReadFailure(error) {
        case .locked, .transient: .fileNotRead
        case .gone, .nothingToKeep: nil
        }
    }

    /// The second half of `readFile()`: `data` opened with `seal` (sealed, or
    /// plain JSON from a build that did not seal the file) and decoded. While
    /// the keychain refuses the key, nil with `.fileNotRead`: the file is
    /// left as it is and read again after unlock. Bytes that do not open or
    /// decode for any other reason: nil once they are written aside (no
    /// hold), or with `.unreadableNotSetAside` when that write fails.
    private func decodeOrSetAside(_ data: Data) -> StoredData? {
        do {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            return try seal.openJSON(StoredData.self, from: data, with: decoder)
        } catch let error where JSONFileSeal.isKeyLocked(error) {
            debugLog("[Baseline] baseline file is sealed and the key is locked — saves wait until it opens: \(error)", level: .warning)
            saveHold = .fileNotRead
            return nil
        } catch {
            // A corrupt/undecodable file that fails load() silently AND
            // survives on disk means every launch re-reads the same garbage
            // and save() can later clobber it. Keep its bytes aside first.
            let keptAside = setAsideUndecodable(data)
            debugLog(keptAside
                ? "Failed to load baseline: \(error) — kept a copy aside"
                : "Failed to load baseline: \(error) — its copy could not be written aside, so saves are held", level: .error)
            saveHold = keptAside ? nil : .unreadableNotSetAside
            return nil
        }
    }

    /// Watches for protected data becoming available, the app becoming active
    /// (which a suspended app sees instead) and the app going to the
    /// background once the file could not be read or a save could not be
    /// written, so it is read again and the nights held in memory are saved
    /// without waiting for the next change. Installed once.
    func observeUnlock() {
        guard !observingUnlock else { return }
        observingUnlock = true
        unlockObservers.observeProtectedDataMayBeAvailable(also: [UIApplication.didEnterBackgroundNotification]) { [weak self] in
            self?.retryAfterUnlock()
        }
    }

    /// Notification entry: `reloadAfterUnlock()` (a no-op once the hold is
    /// gone), then a save of nights a sealed save could not write yet. A
    /// merge the reload committed reaches the callback once the lock is
    /// released.
    private func retryAfterUnlock() {
        defer { notifyIfChanged() }
        lock.lock()
        defer { lock.unlock() }
        reloadAfterUnlock()
        if unsavedChanges { save() }
    }

    /// While the file could not be read at load, reads it again. Once it is
    /// readable, the nights held in memory are merged onto the file's nights
    /// (one per night, with the last sleep schedule an update or rebuild
    /// passed), the hold lifts and the result is committed. Still unreadable:
    /// nothing changes. Gone, or unable ever to give its bytes back: the hold
    /// is what `readFile()` leaves, and the held nights are saved with the
    /// next change. Caller holds `lock`.
    func reloadAfterUnlock() {
        guard saveHold == .fileNotRead else { return }
        guard fileManager.fileExists(atPath: baselineFile.path) else {
            saveHold = nil
            return
        }
        guard var nights = readFile()?.historicalData else { return }
        if let schedule = lastSleepSchedule {
            for point in historicalData {
                Self.mergeIntoNight(point, into: &nights, sleepSchedule: schedule)
            }
        }
        historicalData = nights
        saveHold = nil
        debugLog("[Baseline] baseline file readable again — merged into \(historicalData.count) nights")
        commitChanges()
    }

    /// Writes the bytes of a file that did not decode to `<name>.corrupt`
    /// (atomically, so an earlier copy is replaced only once the new one is
    /// complete). On failure the bytes are kept in `undecodableBytes` for the
    /// next save to try again. True once the copy is on disk.
    private func setAsideUndecodable(_ data: Data) -> Bool {
        do {
            try data.write(to: baselineFile.appendingPathExtension("corrupt"), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            undecodableBytes = nil
            return true
        } catch {
            undecodableBytes = data
            return false
        }
    }

    /// Whether `save()` may write `baselineFile`: always without a hold, and
    /// once the held file is gone (Delete All My Data removed it). The copy of
    /// an undecodable file is written again here; an unread file waits for
    /// `reloadAfterUnlock()`. A save that stays held is not logged again: the
    /// hold was logged when it was set. Caller holds `lock`.
    private func mayWriteFile() -> Bool {
        guard let hold = saveHold else { return true }
        let fileGone = !fileManager.fileExists(atPath: baselineFile.path)
        let setAside = hold == .unreadableNotSetAside && (undecodableBytes.map { setAsideUndecodable($0) } ?? true)
        guard fileGone || setAside else { return false }
        if setAside { debugLog("[Baseline] copy of the undecodable baseline written aside — saves resume") }
        saveHold = nil
        undecodableBytes = nil
        return true
    }

    /// Seals the baseline and nights with `seal` and writes them atomically
    /// under `.completeFileProtectionUntilFirstUserAuthentication`, so a
    /// night archived while the phone is locked (after the first unlock of
    /// the boot) is saved. Nothing is written while `mayWriteFile()` says no.
    /// A save that fails (no key reachable, or the write) writes nothing: the
    /// file keeps the previous save, never the nights in the clear; the
    /// nights stay in memory and are saved by the next change or the unlock
    /// observers. Caller holds `lock`.
    func save() {
        guard mayWriteFile() else { return }
        do {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.prettyPrinted]
            let sealed = try seal.sealJSON(StoredData(baseline: currentBaseline, historicalData: historicalData), with: encoder)
            try sealed.write(to: baselineFile, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            unsavedChanges = false
        } catch {
            debugLog("[Baseline] baseline not saved — the file keeps the previous save and the save is retried: \(error)", level: .error)
            unsavedChanges = true
            observeUnlock()
        }
    }
}
