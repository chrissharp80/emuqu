@testable import Emuqu
import Security
import XCTest

/// The auto-estimated running FTP is a fitness value, so it is sealed with the
/// app's key before it goes into UserDefaults, as the other health caches are.
/// A plain value an earlier build wrote is read until a sealed copy replaces
/// it, and a seal that fails keeps it.
final class FTPAutoEstimatorStorageTests: XCTestCase {
    private let suiteName = "FTPAutoEstimatorStorageTests-\(UUID().uuidString)"
    private lazy var defaults = UserDefaults(suiteName: suiteName) ?? .standard

    /// Seals by reversing the bytes, so the stored data never shows the plain JSON.
    private static let reversingSeal = JSONFileSeal(seal: { Data($0.reversed()) }, open: { Data($0.reversed()) })
    private static let lockedSeal = JSONFileSeal(
        seal: { _ in throw EncryptionManager.EncryptionError.keychainError(errSecInteractionNotAllowed) },
        open: { _ in throw EncryptionManager.EncryptionError.keychainError(errSecInteractionNotAllowed) }
    )
    private static let legacyFTPKey = "FlowRecovery.ftpAutoEstimate.runningFTP"
    private static let legacySessionKey = "FlowRecovery.ftpAutoEstimate.sourceSessionId"

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        super.tearDown()
    }

    func testTheEstimateIsNotStoredInTheClear() {
        let estimate = FTPAutoEstimator.StoredEstimate(runningFTP: 250, sourceSessionId: UUID())

        XCTAssertTrue(FTPAutoEstimator.store(estimate, seal: Self.reversingSeal, defaults: defaults))

        XCTAssertEqual(defaults.integer(forKey: Self.legacyFTPKey), 0)
        XCTAssertNil(defaults.string(forKey: Self.legacySessionKey))
        XCTAssertEqual(FTPAutoEstimator.storedEstimate(seal: Self.reversingSeal, defaults: defaults), estimate)
    }

    func testAPlainEstimateAnEarlierBuildWroteIsReadUntilSealed() {
        let id = writeLegacyEstimate(ftp: 250)

        XCTAssertEqual(
            FTPAutoEstimator.storedEstimate(seal: Self.reversingSeal, defaults: defaults),
            FTPAutoEstimator.StoredEstimate(runningFTP: 250, sourceSessionId: id)
        )
    }

    func testSealingTheEarlierEstimateRemovesThePlainValues() {
        let id = writeLegacyEstimate(ftp: 250)

        FTPAutoEstimator.sealLegacyEstimateIfNeeded(seal: Self.reversingSeal, defaults: defaults)

        XCTAssertEqual(defaults.integer(forKey: Self.legacyFTPKey), 0)
        XCTAssertEqual(
            FTPAutoEstimator.storedEstimate(seal: Self.reversingSeal, defaults: defaults),
            FTPAutoEstimator.StoredEstimate(runningFTP: 250, sourceSessionId: id)
        )
    }

    func testASealThatFailsKeepsThePlainEstimate() {
        let id = writeLegacyEstimate(ftp: 250)

        FTPAutoEstimator.sealLegacyEstimateIfNeeded(seal: Self.lockedSeal, defaults: defaults)

        XCTAssertEqual(defaults.integer(forKey: Self.legacyFTPKey), 250)
        XCTAssertEqual(
            FTPAutoEstimator.storedEstimate(seal: Self.lockedSeal, defaults: defaults),
            FTPAutoEstimator.StoredEstimate(runningFTP: 250, sourceSessionId: id)
        )
    }

    func testClearingRemovesTheSealedAndThePlainCopies() {
        _ = writeLegacyEstimate(ftp: 250)
        FTPAutoEstimator.store(.init(runningFTP: 260, sourceSessionId: UUID()), seal: Self.reversingSeal, defaults: defaults)

        FTPAutoEstimator.clearEstimate(defaults: defaults)

        XCTAssertNil(FTPAutoEstimator.storedEstimate(seal: Self.reversingSeal, defaults: defaults))
    }

    private func writeLegacyEstimate(ftp: Int) -> UUID {
        let id = UUID()
        defaults.set(ftp, forKey: Self.legacyFTPKey)
        defaults.set(id.uuidString, forKey: Self.legacySessionKey)
        return id
    }
}
