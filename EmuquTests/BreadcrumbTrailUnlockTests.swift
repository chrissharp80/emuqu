import CoreLocation
@testable import Emuqu
import Observation
import os
import Security
import UIKit
import XCTest

/// A Get Me Back trail on disk that cannot be read until the phone is
/// unlocked is not mistaken for no trail: engaging refuses instead of
/// writing an empty trail over it, and the trail comes back on unlock. The
/// seal is a test closure that passes bytes through and throws the locked
/// keychain's error while `isLocked` is set.
@MainActor
final class BreadcrumbTrailUnlockTests: XCTestCase {
    private let isLocked = OSAllocatedUnfairLock(initialState: true)
    private let keychainLocked = EncryptionManager.EncryptionError.keychainError(errSecInteractionNotAllowed)

    private func makeTrailURL() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("BreadcrumbTrailUnlockTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: dir) }
        return dir.appendingPathComponent("Breadcrumbs/active.json")
    }

    /// Opens bytes as they are, throwing the locked keychain's error while locked.
    private var lockableSeal: JSONFileSeal {
        let locked = isLocked
        let error = keychainLocked
        return JSONFileSeal(
            seal: { $0 },
            open: { data in
                guard !locked.withLock({ $0 }) else { throw error }
                return data
            }
        )
    }

    private static let passThrough = JSONFileSeal(seal: { $0 }, open: { $0 })

    /// A trail of five fixes from the last few minutes, written to `url`.
    private func writeFiveFixTrail(to url: URL) {
        let now = Date()
        let fixes = (0 ..< 5).map { index in
            BreadcrumbFix(from: CLLocation(
                coordinate: CLLocationCoordinate2D(latitude: 45 + Double(index) * 0.001, longitude: -122),
                altitude: 0, horizontalAccuracy: 10, verticalAccuracy: -1,
                timestamp: now.addingTimeInterval(Double(index - 5) * 60)
            ))
        }
        let trail = BreadcrumbTrail(startedAt: now.addingTimeInterval(-600), origin: fixes.first, fixes: fixes)
        let writer = BreadcrumbStore(fileURL: url, seal: Self.passThrough)
        writer.save(trail)
        _ = writer.hasActiveTrail()
    }

    private func recorder(over store: BreadcrumbStore, center: NotificationCenter) -> BreadcrumbRecorder {
        let dependencies = AppDependencies()
        dependencies.overrides.breadcrumbStore = store
        return BreadcrumbRecorder(services: BreadcrumbServices(dependencies), unlockCenter: center)
    }

    func testEngageBeforeUnlockLeavesTheTrailOnDisk() throws {
        let url = try makeTrailURL()
        writeFiveFixTrail(to: url)
        let before = try Data(contentsOf: url)
        let store = BreadcrumbStore(fileURL: url, seal: lockableSeal)
        let recorder = recorder(over: store, center: NotificationCenter())

        XCTAssertEqual(recorder.engage(), .trailNotReadableYet)
        store.save(BreadcrumbTrail(startedAt: Date(), fixes: []))
        store.archiveActive()
        _ = store.hasActiveTrail()

        XCTAssertTrue(recorder.isWaitingForTrailUnlock)
        XCTAssertNil(recorder.activeTrail)
        XCTAssertEqual(try Data(contentsOf: url), before, "a trail not readable yet was written over")
    }

    func testTheTrailReloadsOnUnlock() async throws {
        let url = try makeTrailURL()
        writeFiveFixTrail(to: url)
        let center = NotificationCenter()
        let recorder = recorder(over: BreadcrumbStore(fileURL: url, seal: lockableSeal), center: center)
        XCTAssertNil(recorder.activeTrail)

        isLocked.withLock { $0 = false }
        let reloaded = expectation(description: "trail reloaded")
        withObservationTracking { _ = recorder.activeTrail } onChange: { reloaded.fulfill() }
        center.post(name: UIApplication.protectedDataDidBecomeAvailableNotification, object: nil)
        await fulfillment(of: [reloaded], timeout: 5)

        XCTAssertEqual(recorder.activeTrail?.fixes.count, 5)
        XCTAssertFalse(recorder.isWaitingForTrailUnlock)
        let granted = [.authorizedWhenInUse, .authorizedAlways].contains(recorder.authorizationStatus)
        XCTAssertEqual(recorder.isEngaged, granted, "a recent restored trail resumes when location is allowed")
    }

    func testAnUndecodableTrailIsSetAsideBeforeTheNextSave() throws {
        let url = try makeTrailURL()
        let garbage = Data("not a trail".utf8)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try garbage.write(to: url)
        let store = BreadcrumbStore(fileURL: url, seal: Self.passThrough)

        guard case .unreadable = store.readActive() else { return XCTFail("garbage must read as unreadable for good") }
        store.save(BreadcrumbTrail(startedAt: Date(), fixes: []))
        _ = store.hasActiveTrail()

        let aside = url.deletingLastPathComponent().appendingPathComponent("active.undecodable.json")
        XCTAssertEqual(try Data(contentsOf: aside), garbage)
        XCTAssertNotNil(store.readActive().trail, "the new trail is written in its place")
    }
}
