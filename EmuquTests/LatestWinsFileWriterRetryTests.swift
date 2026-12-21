@testable import Emuqu
import os
import Security
import UIKit
import XCTest

/// A write of the route library or contact book that the locked phone refused
/// is written again on unlock instead of dropped, and a purge in the meantime
/// is never undone by it. The seal is a test closure that passes bytes through
/// (no keychain) and fails the first `failures` calls.
final class LatestWinsFileWriterRetryTests: XCTestCase {
    private func makeDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("LatestWinsFileWriterRetryTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: dir) }
        return dir
    }

    /// Seal attempts made, shared with the seal `flakySeal` returns.
    private let sealCalls = OSAllocatedUnfairLock(initialState: 0)

    /// Passes bytes through unsealed, throwing `error` on the first `failures` calls.
    private func flakySeal(failures: Int, error: any Error) -> JSONFileSeal {
        let calls = sealCalls
        return JSONFileSeal(
            seal: { data in
                let call = calls.withLock { count -> Int in
                    count += 1
                    return count
                }
                guard call > failures else { throw error }
                return data
            },
            open: { $0 }
        )
    }

    private let keychainLocked = EncryptionManager.EncryptionError.keychainError(errSecInteractionNotAllowed)

    private func postUnlock(on center: NotificationCenter) {
        center.post(name: UIApplication.protectedDataDidBecomeAvailableNotification, object: nil)
    }

    func testAWriteRefusedWhileLockedLandsOnUnlock() throws {
        let url = try makeDirectory().appendingPathComponent("routes.json")
        let center = NotificationCenter()
        let writer = LatestWinsFileWriter<[String]>(
            url: url, options: [.atomic], label: "retryTest", seal: flakySeal(failures: 1, error: keychainLocked), unlockCenter: center
        )

        writer.enqueue(["Loop"])
        writer.waitForQueuedWrites()
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        postUnlock(on: center)
        writer.waitForQueuedWrites()

        XCTAssertEqual(try JSONDecoder().decode([String].self, from: Data(contentsOf: url)), ["Loop"])
    }

    func testADiscardStopsTheUnlockRetryOfARefusedWrite() throws {
        let url = try makeDirectory().appendingPathComponent("routes.json")
        let center = NotificationCenter()
        let writer = LatestWinsFileWriter<[String]>(
            url: url, options: [.atomic], label: "retryTest", seal: flakySeal(failures: 1, error: keychainLocked), unlockCenter: center
        )

        writer.enqueue(["Loop"])
        writer.waitForQueuedWrites()
        writer.discard()
        postUnlock(on: center)
        writer.waitForQueuedWrites()

        XCTAssertEqual(sealCalls.withLock { $0 }, 1, "the discarded write was tried again")
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path), "A purge must not be written back by a retry")
    }

    func testAnOtherFailureWaitsForTheNextChangeNotTheUnlock() throws {
        let url = try makeDirectory().appendingPathComponent("routes.json")
        let center = NotificationCenter()
        let writer = LatestWinsFileWriter<[String]>(
            url: url, options: [.atomic], label: "retryTest",
            seal: flakySeal(failures: 1, error: CocoaError(.fileWriteOutOfSpace)), unlockCenter: center
        )

        writer.enqueue(["Loop"])
        writer.waitForQueuedWrites()
        postUnlock(on: center)
        writer.waitForQueuedWrites()
        XCTAssertEqual(sealCalls.withLock { $0 }, 1, "a non-lock failure was retried on unlock")
        writer.enqueue(["Loop", "Hill"])
        writer.waitForQueuedWrites()

        XCTAssertEqual(try JSONDecoder().decode([String].self, from: Data(contentsOf: url)), ["Loop", "Hill"])
    }
}
